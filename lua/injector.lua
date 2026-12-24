-- Multi-target CDP injector. For each wanted CEF target (the store web view
-- where LuaTools lives, plus SharedJSContext for logic), it: handshakes the CDP
-- websocket, enables Runtime/Page, adds the __lumenSend binding, and injects the
-- polyfill + frontend assets. It dispatches Runtime.bindingCalled events against
-- the backend registry IN-PROCESS and resolves the page promise via
-- Runtime.evaluate. Re-injects idempotently on context recreation; re-attaches
-- on socket close. Cooperative (fds()/tick()) so it shares the loop with others.
local socket = require("socket")
local json = require("json")
local wsframe = require("wsframe")
local cdp = require("cdp")
local httpresp = require("httpresp")
local polyfill = require("polyfill")
local rpc = require("rpc")
local cefport = require("cefport")
local b64 = require("b64")
local cdpreq = require("cdpreq")
local nonce = require("nonce")
local peerauth = require("peerauth")
local steamoauth = require("steamoauth")
local luatoolslogin = require("luatoolslogin")
local ryuulogin = require("ryuulogin")

local injector = {}

local CEF_HOST = "127.0.0.1"
local BINDING = polyfill.BINDING

-- Build the JS that asks the Steam client to verify a game's local files. It is
-- relayed into SharedJSContext (the only context exposing SteamClient) and
-- drives Steam's own steam://validate handler via SteamClient.URL.ExecuteSteamURL.
-- We deliberately avoid navigating window.location to the steam:// URL: the
-- overlay can live in the main shell window, where a location change would tear
-- down the client. `appid` is coerced to an integer so nothing user-controlled
-- is interpolated into the expression.
function injector.validate_app_expr(appid)
  local id = math.floor(tonumber(appid) or 0)
  return "(function(){try{if(window.SteamClient&&SteamClient.URL&&"
    .. "typeof SteamClient.URL.ExecuteSteamURL==='function'){"
    .. "SteamClient.URL.ExecuteSteamURL('steam://validate/" .. id .. "');return true;}"
    .. "return false;}catch(e){return false;}})()"
end

-- Same relay as validate_app_expr but drives steam://uninstall/<appid> (Steam's
-- own uninstall confirm). Used when a build is pinned for an INSTALLED game: a
-- verify can't switch the installed build (the gid delta is zero), so the game
-- has to be uninstalled and reinstalled to come down at the pinned build.
function injector.uninstall_app_expr(appid)
  local id = math.floor(tonumber(appid) or 0)
  return "(function(){try{if(window.SteamClient&&SteamClient.URL&&"
    .. "typeof SteamClient.URL.ExecuteSteamURL==='function'){"
    .. "SteamClient.URL.ExecuteSteamURL('steam://uninstall/" .. id .. "');return true;}"
    .. "return false;}catch(e){return false;}})()"
end

-- Relay steam://nav/games/details/<appid> into SharedJSContext to open a game's
-- library page (the Game Updates card click target). Same shape as
-- validate_app_expr; appid coerced to an int so nothing user-controlled is
-- interpolated.
function injector.open_library_app_expr(appid)
  local id = math.floor(tonumber(appid) or 0)
  return "(function(){try{if(window.SteamClient&&SteamClient.URL&&"
    .. "typeof SteamClient.URL.ExecuteSteamURL==='function'){"
    .. "SteamClient.URL.ExecuteSteamURL('steam://nav/games/details/" .. id .. "');return true;}"
    .. "return false;}catch(e){return false;}})()"
end

-- Open an external URL in the user's default browser via Steam's OWN handler,
-- relayed into SharedJSContext (the only context with SteamClient). This is the
-- key to the browser actually coming to the foreground: a bare xdg-open from the
-- Lumen sidecar (a background process) has no focus-activation token, so under
-- Wayland the OAuth tab opens behind Steam. Steam is the focused GUI app, so
-- routing the open through it raises the browser like any in-client external
-- link. Tries SteamClient.System.OpenInSystemBrowser (raw URL), then falls back
-- to ExecuteSteamURL('steam://openurl_external/…'). `url` is emitted as a JS
-- string literal (json.encode) so quotes/percent/ampersands can't break out.
function injector.open_external_url_expr(url)
  local lit = json.encode(tostring(url or ""))
  return "(function(){try{var u=" .. lit .. ";if(window.SteamClient){"
    .. "if(SteamClient.System&&typeof SteamClient.System.OpenInSystemBrowser==='function'){"
    .. "SteamClient.System.OpenInSystemBrowser(u);return true;}"
    .. "if(SteamClient.URL&&typeof SteamClient.URL.ExecuteSteamURL==='function'){"
    .. "SteamClient.URL.ExecuteSteamURL('steam://openurl_external/'+u);return true;}}"
    .. "return false;}catch(e){return false;}})()"
end

-- Look up `fn_name` in the dispatch registry and run it (Millennium-style: an
-- args object is mapped to alphabetical positional args by rpc.dispatch).
-- Returns the result as a JSON string, or a {success=false} JSON string for an
-- unknown method / a thrown error. Pure except for the registered fn it calls,
-- so the registry-dispatch path is host-testable (test_inject.lua).
function injector.dispatch_method(registry, fn_name, args)
  local fn = registry and registry[fn_name]
  if type(fn) ~= "function" then
    return '{"success":false,"error":"unknown method: ' .. tostring(fn_name) .. '"}'
  end
  local ok_call, res = rpc.dispatch(fn, args or {})
  if ok_call then
    return (type(res) == "string") and res or json.encode(res)
  end
  return '{"success":false,"error":' .. json.encode(tostring(res)) .. '}'
end

-- CDP domains used by each connection class. Cold-boot theme hooks need to be
-- evaluated in SharedJSContext before Steam creates the first window, but the
-- full Page/binding/probe setup is intentionally deferred: enabling it during
-- early client initialization has historically stalled or blanked Steam.
function injector.connection_plan(early, bypass_csp)
  if early then
    return { runtime=true, inject_immediately=true, reinject_immediately=true }
  end
  return { runtime=true, page=true, binding=true, fetch=true,
    ready_probe=true, visibility_probe=true, bypass_csp=bypass_csp == true }
end

function injector.recreation_plan(early, has_virtual_provider, bypass_csp)
  if early then return { reinject_immediately=true } end
  return { runtime=true, page=true, fetch=has_virtual_provider == true,
    binding=true, ready_probe=true, visibility_probe=true,
    bypass_csp=bypass_csp == true }
end

-- Before Steam's UI exists we deliberately avoid exponential backoff: the
-- SharedJSContext-only interval can be shorter than a second, and missing it
-- means the default UI paints before the theme hook is installed. After boot,
-- normal bounded backoff remains appropriate for a disappeared webhelper.
function injector.discovery_retry_delay(ui_ready, backoff)
  if not ui_ready then return 0.1 end
  return math.max(1, math.min(tonumber(backoff) or 1, 15))
end

local function log(msg)
  io.stderr:write(os.date("!%H:%M:%S ") .. "[lumen] " .. msg .. "\n")
  io.stderr:flush()
end

io.stderr:setvbuf("no")
io.stdout:setvbuf("no")

-- Which TCP port Steam's CEF endpoint is on. slsteam-moon rewrites Steam's
-- hard-coded 8080 to a free loopback port and publishes it to the contract
-- file; we read it from there, falling back to 8080 (vanilla Steam, or
-- slsteam-moon not active). Re-read each call (the file is tiny) so a port
-- rotation on a webhelper restart is picked up; we only log on change.
local g_logged_port = nil
local g_logged_stale = false
local function cef_port()
  local p, from_file, reason = cefport.resolve(cefport.read_contract, cefport.FALLBACK)
  if from_file then
    g_logged_stale = false
    if p ~= g_logged_port then
      log("CEF port (from contract file): " .. p)
      g_logged_port = p
    end
  elseif reason == "stale" then
    -- The contract belongs to a Steam client that is gone: its port is either
    -- dead or, worse, has since been handed to some unrelated process. Wait for
    -- this session's client to publish instead of polling it (and fall back to
    -- 8080 meanwhile, which is right for a vanilla Steam launch).
    if not g_logged_stale then
      g_logged_stale = true
      log("CEF port contract is from a previous Steam session -> ignoring it (using " .. p .. ")")
    end
  end
  return p
end

-- The CEF endpoint is an unauthenticated loopback service, and the port is
-- either published in a contract file or the well-known 8080. Before speaking
-- CDP we make the kernel tell us who owns the listening socket and require it to
-- be the Steam client: otherwise any unprivileged local process could bind the
-- port first, serve a fake target list and a fake WebSocket, and drive the
-- backend registry through forged Runtime.bindingCalled events.
--
-- A "no listener" verdict is the ordinary state while Steam boots, so it is not
-- logged; a listener that is NOT Steam is logged once per change.
local g_peer_cache = peerauth.new_cache()
local g_logged_peer_reason = nil
local function verified_cef_port()
  local port = cef_port()
  local trusted, reason = peerauth.verify_cached(g_peer_cache, port)
  if trusted then
    g_logged_peer_reason = nil
    return port
  end
  if reason ~= g_logged_peer_reason then
    g_logged_peer_reason = reason
    if reason ~= "no listener" then
      log("refusing to attach on port " .. tostring(port)
        .. ": listening socket is not the Steam client (" .. tostring(reason) .. ")")
    end
  end
  return nil
end

-- ── HTTP GET against the CEF endpoint (keep-alive aware) ───────────────────
local function http_get(path)
  local port = verified_cef_port()
  if not port then return nil end
  local c = socket.tcp()
  c:settimeout(5)
  if not c:connect(CEF_HOST, port) then
    c:close()
    peerauth.invalidate(g_peer_cache)
    return nil
  end
  c:send("GET " .. path .. " HTTP/1.1\r\nHost: " .. CEF_HOST .. "\r\nAccept: */*\r\n\r\n")
  local buf, header_block, body = "", nil, nil
  while true do
    local chunk, err, partial = c:receive(256)
    local got = chunk or partial
    if got and #got > 0 then buf = buf .. got end
    header_block, body = httpresp.headers_complete(buf)
    if header_block then break end
    if err and err ~= "timeout" then c:close(); return nil end
    if (not got or #got == 0) and err == "timeout" then c:close(); return nil end
  end
  local clen = httpresp.content_length(header_block)
  if clen then
    while #body < clen do
      local chunk, err, partial = c:receive(clen - #body)
      local got = chunk or partial
      if got and #got > 0 then body = body .. got end
      if err and err ~= "timeout" then break end
      if (not got or #got == 0) and err == "timeout" then break end
    end
  end
  c:close()
  return body
end

local function ws_path(url) return (url:match("^ws://[^/]+(/.*)$")) end

-- Open the CDP WebSocket. The key is random per connection and the response's
-- Sec-WebSocket-Accept must be its RFC 6455 digest: the old code sent a constant
-- key and accepted any response containing the substring "101" anywhere, so a
-- peer could pass by replaying a canned reply it never computed.
local function ws_handshake(c, path, port)
  local key = wsframe.new_key()
  c:send("GET " .. path .. " HTTP/1.1\r\n" ..
         "Host: " .. CEF_HOST .. ":" .. tostring(port) .. "\r\n" ..
         "Upgrade: websocket\r\nConnection: Upgrade\r\n" ..
         "Sec-WebSocket-Key: " .. key .. "\r\n" ..
         "Sec-WebSocket-Version: 13\r\n\r\n")
  local resp = ""
  c:settimeout(5)
  while not resp:find("\r\n\r\n", 1, true) do
    local chunk, err = c:receive(1)
    if not chunk then return false, err end
    resp = resp .. chunk
    if #resp > 8192 then return false, "handshake response too large" end
  end
  if not wsframe.handshake_ok(resp, key) then
    return false, "handshake not accepted"
  end
  return true
end

-- List ALL current CEF targets (decoded /json), or nil + reason.
local function list_all_targets()
  local body = http_get("/json")
  -- Report the peer verdict, not "closed": a refusal (the listener is not Steam)
  -- and an absent listener are different problems and used to look identical.
  if not body then
    local _, reason = peerauth.verify_cached(g_peer_cache, cef_port())
    return nil, "no /json on CEF port " .. cef_port() .. " (" .. tostring(reason) .. ")"
  end
  local ok, targets = pcall(json.decode, body)
  if not ok or type(targets) ~= "table" then return nil, "bad /json" end
  return targets
end

-- Browser/root CDP websocket. Fetch enabled here applies to every current and
-- future renderer, unlike a /devtools/page connection which necessarily starts
-- after that page already exists (and may already have painted).
local function browser_ws_url()
  local body = http_get("/json/version")
  if not body then return nil end
  local ok, version = pcall(json.decode, body)
  if not ok or type(version) ~= "table" then return nil end
  return version.webSocketDebuggerUrl
end

-- Is Steam's main UI up (past login + first paint)? SharedJSContext exists even
-- at the "Sign in" screen, so attaching to ANY target before the main shell is
-- up interferes with the client coming up (stalls boot / blanks render). We
-- treat the UI as ready once the shell menu targets exist — the Supernav /
-- Root Menu / library / store windows only appear after login + first paint.
local READY_MARKERS = {
  "Supernav", "Root Menu", "store.steampowered.com",
  "Steam Big Picture Mode", "QuickAccess_", "MainMenu_",
}
local function is_local_steamui_url(url)
  if url == "" then return true end
  return url:find("^about:") ~= nil
    or url:find("^https?://steamloopback%.host") ~= nil
end

-- Gamepad UI is a Steam-client property, not a distribution property. Match
-- the shell markers used by Steam itself across all client locales so SteamOS,
-- Bazzite, ChimeraOS and ordinary Big Picture sessions all take the same path.
function injector.targets_have_gamepad_ui(targets)
  for _, target in ipairs(targets or {}) do
    local title = tostring(target.title or ""):lower()
    local url = tostring(target.url or ""):lower()
    if title == "steam big picture mode" or
       url:find("in_gamepadui=true", 1, true) or
       url:find("in_gamescope=true", 1, true) or
       title:find("quickaccess_", 1, true) or
       title:find("mainmenu_", 1, true) or
       (is_local_steamui_url(url) and (
         title:find("big picture", 1, true) or
         title:find("big-picture", 1, true) or
         title == "sp bpm")) then
      return true
    end
  end
  return false
end

function injector.targets_ui_ready(targets)
  if injector.targets_have_gamepad_ui(targets) then return true end
  for _, target in ipairs(targets or {}) do
    local hay = (target.title or "") .. " " .. (target.url or "")
    for _, mark in ipairs(READY_MARKERS) do
      if hay:find(mark, 1, true) then return true end
    end
  end
  return false
end

local function ui_is_ready()
  local body = http_get("/json")
  if not body then return false end
  local ok, targets = pcall(json.decode, body)
  if not ok or type(targets) ~= "table" then return false end
  return injector.targets_ui_ready(targets)
end

-- The shell hosting Lumen's menu UI. Only the desktop shell gets the menu
-- bundle (see boot.lua channels), so menu relays must target no other title.
function injector.is_menu_shell_title(title)
  return title == "Steam"
end

function injector.is_menu_shell_target(title, url)
  if injector.is_menu_shell_title(title) then return true end
  if title ~= nil and title ~= "" then return false end
  return tostring(url or ""):find("browserType=4", 1, true) ~= nil
end

local function menu_webview_url(url)
  local host, path = tostring(url or ""):match("^https://([^/%?#]+)([^?#]*)")
  if not host then return false end
  host = host:lower()
  -- Special Offers is an authenticated marketing popup without lumen_menu.js.
  -- Exclude it just like anonymous_web_url so it never blocks overlay relays.
  if host == "store.steampowered.com"
      and (path == "/marketingmessages/list"
        or path:find("/marketingmessages/list/", 1, true) == 1) then
    return false
  end
  return host == "store.steampowered.com" or host == "steamcommunity.com"
end

local MAIN_ROUTE_QUERY_EXPR = "(function(){try{"
  .. "var p='';var u='';"
  .. "var sw=window.SteamUIStore&&SteamUIStore.WindowStore&&SteamUIStore.WindowStore.SteamUIWindows;"
  .. "if(sw&&sw[0]&&typeof sw[0].m_locationPathname==='string')p=sw[0].m_locationPathname;"
  .. "var bm=window.MainWindowBrowserManager;"
  .. "if(!p&&bm&&bm.m_lastLocation&&typeof bm.m_lastLocation.pathname==='string')p=bm.m_lastLocation.pathname;"
  .. "if(bm&&typeof bm.m_URL==='string')u=bm.m_URL;"
  .. "if(!p&&!u)return null;"
  .. "return JSON.stringify({pathname:p,url:u});"
  .. "}catch(e){return null;}})()"

function injector.is_browser_route(pathname)
  if type(pathname) ~= "string" or pathname == "" then return nil end
  local lower = pathname:lower()
  if lower == "/browser" or lower:sub(1, 9) == "/browser/" then return true end
  return false
end

local function normalize_route_url(url)
  if type(url) ~= "string" or url == "" then return nil, nil end
  local clean = url:gsub("#.*$", "")
  local scheme, host, rest = clean:match("^([%a][%w+.-]*)://([^/%?]+)(.*)$")
  if not scheme or not host then return nil, nil end
  scheme, host = scheme:lower(), host:lower()
  local path, query = rest:match("^([^?]*)([?]?.*)$")
  path = path or ""
  if path == "" then path = "/" end
  if #path > 1 and path:sub(-1) == "/" then path = path:sub(1, -2) end
  local origin_path = scheme .. "://" .. host .. path
  local full = (query and query ~= "" and query ~= "?") and (origin_path .. query) or origin_path
  return full, origin_path
end

local function route_url_match_score(target_url, active_url)
  local t_full, t_op = normalize_route_url(target_url)
  local a_full, a_op = normalize_route_url(active_url)
  if not t_full or not a_full then return 0 end
  if t_full == a_full then return 2 end
  if t_op == a_op then return 1 end
  return 0
end

function injector.query_main_window_route(targets, port, evaluate, shared_ws)
  if type(port) ~= "number" or type(evaluate) ~= "function" then return nil end
  local ws = shared_ws
  if not ws then
    local shared = cdp.find_shared_js_context(targets or {})
    ws = shared and shared.webSocketDebuggerUrl or nil
  end
  if not ws then return nil end
  local ok, raw = pcall(evaluate, port, ws, MAIN_ROUTE_QUERY_EXPR, 0.25)
  if not ok or raw == nil then return nil end
  local info
  if type(raw) == "table" then
    info = raw
  elseif type(raw) == "string" and raw ~= "" then
    local dec_ok, decoded = pcall(json.decode, raw)
    if dec_ok and type(decoded) == "table" then info = decoded end
  end
  if type(info) ~= "table" then return nil end
  local pathname = type(info.pathname) == "string" and info.pathname or ""
  local url = type(info.url) == "string" and info.url or ""
  if pathname == "" and url == "" then return nil end
  return {
    pathname = pathname,
    url = url,
    is_browser = injector.is_browser_route(pathname),
  }
end

local function build_visible_webview_expr(expr, opts)
  local first_fn, second_fn = tostring(expr or ""):match(
    "^window%.([%w_]+)&&window%.([%w_]+)%(")
  if not first_fn or first_fn ~= second_fn then
    return nil, "invalid menu expression"
  end
  local extra_check = ""
  if type(opts) == "table" then
    if opts.require_viewport then
      extra_check = extra_check
        .. "if(typeof window.innerWidth==='number'&&(window.innerWidth<=0||window.innerHeight<=0))return'hidden';"
    end
    if opts.require_focus then
      extra_check = extra_check
        .. "if(typeof document.hasFocus==='function'&&!document.hasFocus())return'hidden';"
    end
  end
  return "(function(){"
    .. "if(document.visibilityState!=='visible'||document.hidden===true)return'hidden';"
    .. extra_check
    .. "var f=window[" .. json.encode(first_fn) .. "];"
    .. "if(typeof f!=='function')return'unready';"
    .. "try{" .. expr .. ";return'fired';}catch(e){return'error';}})()"
end

-- A Store/Community target can remain alive while hidden, so its URL alone is
-- not enough to decide where a modal belongs. Probe visibility and execute the
-- requested menu helper in the SAME Runtime.evaluate call: this removes the
-- race where the page changes between a visibility check and the actual open.
--
-- When `route` is supplied from SharedJSContext:
--   * Non-browser React routes (e.g. /library/..., /downloads) skip webviews.
--   * Browser routes (/browser/...) prioritize targets matching route.url and
--     fall back to focused, non-zero-viewport targets when multiple are visible.
-- Returns true when the webview handled the call. A nil reason means every
-- matching webview explicitly reported itself hidden, so the caller may safely
-- fall back to the shell. Any reason is ambiguous and must fail closed instead
-- of drawing a split overlay behind a possibly-visible Store page.
function injector.fire_visible_webview(targets, port, expr, evaluate, route)
  if type(port) ~= "number" then return false, "unverified port" end
  if type(evaluate) ~= "function" then return false, "no evaluator" end
  if type(route) == "table" and route.is_browser == false then
    return false, nil
  end

  local candidates = {}
  for idx, target in ipairs(targets or {}) do
    local ws = target.webSocketDebuggerUrl
    if ws and menu_webview_url(target.url) then
      local score = (type(route) == "table" and route.url and route.url ~= "")
        and route_url_match_score(target.url, route.url) or 0
      candidates[#candidates + 1] = { target = target, ws = ws, score = score, idx = idx }
    end
  end
  if #candidates == 0 then return false, nil end

  local is_browser = type(route) == "table" and route.is_browser == true
  local has_url_match = false
  if is_browser then
    table.sort(candidates, function(a, b)
      if a.score ~= b.score then return a.score > b.score end
      return a.idx < b.idx
    end)
    has_url_match = candidates[1].score > 0
  end

  local wrapped, wrap_err = build_visible_webview_expr(expr,
    is_browser and { require_viewport = true } or nil)
  if not wrapped then return false, wrap_err end

  if is_browser and not has_url_match and #candidates > 1 then
    local focused_expr = build_visible_webview_expr(expr,
      { require_viewport = true, require_focus = true })
    if focused_expr then
      for _, c in ipairs(candidates) do
        local ok, status = pcall(evaluate, port, c.ws, focused_expr, 0.25)
        if ok and status == "fired" then return true end
      end
    end
  end

  local uncertain
  for _, c in ipairs(candidates) do
    local ok, status, err = pcall(evaluate, port, c.ws, wrapped, 0.25)
    if not ok then err, status = status, nil end
    if status == "fired" then return true end
    local gone = err == "closed" or err == "connect failed" or err == "handshake failed"
    if status ~= "hidden" and not gone and not uncertain then
      uncertain = tostring(err or status or "no result")
    end
  end
  return false, uncertain
end

function injector.gamepad_toast_expr(event)
  return "(function(){try{return typeof window.__lumenGamepadToast==='function'" ..
    "&&window.__lumenGamepadToast(" .. json.encode(event or {}) ..
    ");}catch(e){console.warn('[Lumen] gamepad toast failed',e);return false;}})()"
end

local function send_cmd(c, session, method, params, child_session)
  local frame = wsframe.encode_text(
    session:build_command(method, params, child_session))
  -- The socket is normally non-blocking. Use a bounded full-frame write so a
  -- large fulfilled HTML document cannot be truncated silently.
  c:settimeout(5)
  local first = 1
  while first <= #frame do
    local sent, err, last = c:send(frame, first)
    local upto = sent or last
    if not upto or upto < first then
      c:settimeout(0)
      return false, err
    end
    first = upto + 1
    if err and err ~= "timeout" then
      c:settimeout(0)
      return false, err
    end
  end
  c:settimeout(0)
  return true
end

function injector.anonymous_web_url(url)
  local host, path = tostring(url or ""):match("^https://([^/%?#]+)([^?#]*)")
  if not host then return false end
  host = host:lower()
  -- Steam's Special Offers popup is a separate authenticated document. Making
  -- it anonymous reloads a briefly-correct news list into the client's
  -- "There are no news items" error page.
  if host == "store.steampowered.com"
      and (path == "/marketingmessages/list"
        or path:find("/marketingmessages/list/", 1, true) == 1) then
    return false
  end
  return host == "store.steampowered.com" or host == "steamcommunity.com"
end

-- Forward presentation headers only. Cookie, authorization, session and
-- compression headers must never cross into the credential-free request.
function injector.anonymous_request_headers(headers)
  local allowed = {
    ["accept"] = true,
    ["accept-language"] = true,
    ["user-agent"] = true,
  }
  local out, have_user_agent = {}, false
  for name, value in pairs(type(headers) == "table" and headers or {}) do
    local lower = tostring(name):lower()
    if allowed[lower] then
      out[#out + 1] = tostring(name) .. ": " .. tostring(value)
      if lower == "user-agent" then have_user_agent = true end
    end
  end
  if not have_user_agent then
    out[#out + 1] = "User-Agent: Valve Steam Client"
  end
  table.sort(out)
  return out
end

function injector.page_fetch_patterns(assets)
  if not assets or assets.anonymous_web ~= true then return {} end
  return {
    {
      urlPattern = "https://store.steampowered.com/*",
      resourceType = "Document",
      requestStage = "Request",
    },
    {
      urlPattern = "https://steamcommunity.com/*",
      resourceType = "Document",
      requestStage = "Request",
    },
  }
end

local function failed_document_url(url)
  url = tostring(url or "")
  return url:find("data:text/html", 1, true) == 1
    or url:find("http://error/", 1, true) == 1
end

function injector.page_recovery_url(url, entries, current_index)
  if injector.anonymous_web_url(url) then return url end
  local history = type(entries) == "table" and entries or {}
  local index = tonumber(current_index)
  if index and index >= 1 and index % 1 == 0 then
    local current = history[index + 1]
    local previous = history[index]
    if current and failed_document_url(current.url)
        and previous and injector.anonymous_web_url(previous.url) then
      return previous.url
    end
  end
  return nil
end
-- Pick the one active custom-theme gateway from the composed channel set.
-- Normal Lumen channels intentionally do not carry these fields, so disabled
-- themes allocate no browser socket and enable no Fetch domain at all.
function injector.theme_gateway_config(channels, ui_ready)
  local gateway = nil
  for _, channel in ipairs(channels or {}) do
    local assets = channel.assets
    if type(assets) == "table"
        and assets.browser_gateway == true
        and type(assets.virtual_provider) == "function"
        and type(assets.document_bootstrap_source) == "string" then
      gateway = gateway or {}
      gateway.virtual_provider = assets.virtual_provider
      gateway.document_bootstrap_source = assets.document_bootstrap_source
      gateway.shared_bootstrap_source = assets.shared_bootstrap_source
        or assets.document_bootstrap_source
      gateway.bypass_csp = assets.bypass_csp == true
    end
  end
  return gateway
end

function injector.recovery_allows_event(recovery_only, method)
  return recovery_only ~= true or method == "Fetch.requestPaused"
end

function injector.recovery_navigation_needs_reroute(recovery_only, frame)
  if recovery_only ~= true or type(frame) ~= "table" or frame.parentId then
    return false
  end
  local url = tostring(frame.url or "")
  return url ~= "" and not failed_document_url(url)
end

function injector.recovery_fetch_error_needs_retry(recovery_only, recovery_url)
  return recovery_only == true or recovery_url ~= nil
end

function injector.recovery_candidate(target)
  if type(target) ~= "table" or target.type ~= "page"
      or not target.webSocketDebuggerUrl then return false end
  local url, title = tostring(target.url or ""), tostring(target.title or "")
  local failed_url = failed_document_url(url)
  local failed_title = title == "Error"
    or title:find("data:text/html", 1, true) == 1
  return failed_url and failed_title
end

function injector.route_targets_with_recovery(targets, channels)
  local routed = cdp.route_targets(targets, channels, {
    gamepad_ui = injector.targets_have_gamepad_ui(targets),
  })
  local matched, recovery_assets = {}, nil
  for _, route in ipairs(routed) do
    matched[route.target.webSocketDebuggerUrl] = true
  end
  for _, channel in ipairs(channels or {}) do
    if type(channel.assets) == "table"
        and channel.assets.anonymous_web == true then
      recovery_assets = channel.assets
      break
    end
  end
  if recovery_assets then
    for _, target in ipairs(targets or {}) do
      if not matched[target.webSocketDebuggerUrl]
          and injector.recovery_candidate(target) then
        routed[#routed + 1] = {
          target = target, assets = recovery_assets, recovery = true,
        }
      end
    end
  end
  return routed
end

function injector.anonymous_response_plan(response)
  if type(response) ~= "table" or type(response.body) ~= "string" then
    return nil, "invalid response"
  end
  local status = tonumber(response.status)
  if not status or status < 100 or status > 599 then
    return nil, "invalid status"
  end
  status = math.floor(status)
  if status >= 300 and status < 400 then
    if not injector.anonymous_web_url(response.redirect_url) then
      return nil, "unsafe redirect"
    end
    return { action = "redirect", status = status, url = response.redirect_url }
  end
  if status < 200 or status >= 300 then
    return nil, "unexpected HTTP status"
  end
  if response.effective_url
      and not injector.anonymous_web_url(response.effective_url) then
    return nil, "unsafe effective URL"
  end
  local content_type = tostring(response.content_type or "")
  local media_type = content_type:lower():match("^%s*([^;]+)")
  if media_type ~= "text/html" and media_type ~= "application/xhtml+xml" then
    return nil, "non-HTML response"
  end
  return {
    action = "document",
    status = status,
    content_type = content_type,
  }
end
-- A deliberately narrower browser-level observer for the account selector.
-- Unlike the full theme gateway it enables neither Fetch nor CSP bypass and it
-- never pauses a renderer. Its only job is registering the already-inline
-- popup bootstrap before the login document starts executing.
function injector.login_theme_gateway(channels, ui_ready)
  if ui_ready then return nil end
  for _, channel in ipairs(channels or {}) do
    local assets = channel.assets
    if type(assets) == "table"
        and assets.login_browser_gateway == true
        and type(assets.login_guard_source) == "string"
        and type(assets.login_theme_source) == "string" then
      return {
        login_only = true,
        login_guard_source = assets.login_guard_source,
        login_theme_source = assets.login_theme_source,
      }
    end
  end
  return nil
end

function injector.shared_theme_target(info)
  if type(info) ~= "table" or info.type ~= "page" then return false end
  return info.title == "SharedJSContext"
    or tostring(info.url or ""):find("IN_STEAMUI_SHARED_CONTEXT=true", 1, true) ~= nil
end

function injector.browser_uses_auto_attach(gateway)
  return not (gateway and gateway.login_only == true)
end

function injector.browser_fetch_patterns(gateway)
  if not gateway then return {} end
  return {
    { urlPattern="https://lumen-theme.local/*", requestStage="Request" },
  }
end

function injector.browser_auto_attach_params(enabled)
  return {
    autoAttach=enabled == true,
    -- Steam's CEF 126 can leave PopupManager-owned windows permanently
    -- suspended when this is true, even after Runtime.runIfWaitingForDebugger.
    -- Existing/reused targets are prepared ahead of navigation; internal
    -- popups are covered synchronously by the SharedJSContext hook.
    waitForDebuggerOnStart=false,
    flatten=true,
  }
end

function injector.document_bootstrap_params(source, run_immediately)
  local params = {source=source}
  if run_immediately then params.runImmediately = true end
  return params
end

function injector.renderer_startup_plan(waiting_for_debugger)
  return {
    -- Fetch.enable/Page.addScript commands are ordered ahead of Runtime.run on
    -- the same flattened session. Waiting for their replies while the renderer
    -- itself is debugger-paused deadlocks CEF, so fresh targets resume as soon
    -- as setup has been queued. Existing targets can await acknowledgements.
    resume_after_queue=waiting_for_debugger == true,
    wait_for_setup_results=waiting_for_debugger ~= true,
  }
end

function injector.theme_transition_expr()
  return [[(function(){
    if(document.getElementById('lumen-theme-transition'))return;
    var style=document.createElement('style');style.id='lumen-theme-transition-style';
    style.textContent='@keyframes lumenThemeTimeout{to{opacity:0;visibility:hidden;pointer-events:none}}'+
      '#lumen-theme-transition{position:fixed;inset:0;z-index:2147483647;display:flex;'+
      'align-items:center;justify-content:center;background:#101216;color:#b8bcbf;'+
      'font:14px Arial,sans-serif;animation:lumenThemeTimeout .01s 8s forwards}'+
      '#lumen-theme-transition:after{content:"";width:28px;height:28px;border:3px solid #59616d;'+
      'border-top-color:#1a9fff;border-radius:50%;animation:lumenThemeSpin .7s linear infinite}'+
      '@keyframes lumenThemeSpin{to{transform:rotate(360deg)}}';
    var cover=document.createElement('div');cover.id='lumen-theme-transition';
    (document.head||document.documentElement).appendChild(style);
    (document.body||document.documentElement).appendChild(cover);
  })()]]
end

-- ── Per-target connection object ───────────────────────────────────────────
local Conn = {}
Conn.__index = Conn

local function conn_new(target, assets, registry, manager, recovery, browser_target, early)
  return setmetatable({
    title = target.title,
    url = target.url or "",
    ws_url = target.webSocketDebuggerUrl,
    assets = assets,
    registry = registry,
    -- Per-connection binding token. The polyfill carries it; every
    -- Runtime.bindingCalled payload must repeat it or it is dropped. A fresh
    -- value per connection means a token learned once is useless after a
    -- reconnect or a webhelper restart.
    token = nonce.hex(16),
    manager = manager,      -- the State, for control relays (view hide/show)
    recovery_only = recovery == true,
    browser_target = browser_target == true,
    early = early == true,
    sock = nil,
    session = nil,
    buf = "",
    injected = false,       -- has the first injection happened?
    deferred_after_id = nil,-- early hook ack that releases the compiled theme
    deferred_sent = false,
    ready_probe_id = nil,   -- cdp id of the document.readyState probe
    fetch_enable_id = nil,
    fetch_enabled = false,
    anonymous_reloaded = false,
    requests = {},
    history_probe_id = nil,
    recovery_url = nil,
    recovery_failed = false,
    visibility_probe_id = nil,
    doc_script_ids = {},
    pending_doc_script_ids = {},
    stale_doc_script_ids = {},
    webkit_doc_installed = false,
    pending_rpcs = {},
  }, Conn)
end

function Conn:_is_remote_webkit_target()
  if self.browser_target then return true end
  if self.title == "Welcome to Steam" then return true end
  local u = tostring(self.url or "")
  return u:find("^https://") ~= nil and u:find("^https://steamloopback%.host") == nil
end

function Conn:_install_webkit_early()
  local early_js = self.assets and self.assets.webkit_early_js
  if type(early_js) ~= "string" or not self:_is_remote_webkit_target() then return end
  if not self.webkit_doc_installed then
    self.webkit_doc_installed = true
    local id = self.session._id + 1
    if send_cmd(self.sock, self.session, "Page.addScriptToEvaluateOnNewDocument",
        { source = early_js }) then
      self.pending_doc_script_ids[id] = true
    end
  end
  send_cmd(self.sock, self.session, "Runtime.evaluate",
    { expression = early_js, returnByValue = true })
end

-- Ask the page for its readyState; we inject once it reports "complete".
function Conn:_probe_ready()
  self.ready_probe_id = self.session._id + 1
  send_cmd(self.sock, self.session, "Runtime.evaluate",
    { expression = "document.readyState", returnByValue = true })
end

function Conn:_probe_visibility()
  if not self.browser_target then return end
  self.visibility_probe_id = self.session._id + 1
  send_cmd(self.sock, self.session, "Runtime.evaluate",
    { expression = "!document.hidden", returnByValue = true })
end

function Conn:_enable_fetch()
  local patterns = injector.page_fetch_patterns(self.assets)
  -- Theme virtual-provider targets also intercept lumen-theme.local, unless the
  -- root browser gateway already owns virtual requests (don't pause the same
  -- request in two CDP clients).
  if self.assets and self.assets.virtual_provider then
    local root_owns = self.manager and self.manager.browser_conn
      and self.manager.browser_conn.enabled
      and self.manager.browser_conn.gateway
      and type(self.manager.browser_conn.gateway.virtual_provider) == "function"
    if not root_owns then
      patterns[#patterns + 1] =
        { urlPattern = "https://lumen-theme.local/*", requestStage = "Request" }
    end
  end
  if #patterns == 0 then return end
  self.fetch_enable_id = self.session._id + 1
  send_cmd(self.sock, self.session, "Fetch.enable", { patterns = patterns })
end

function Conn:_fail_anonymous(request_id, reason)
  send_cmd(self.sock, self.session, "Fetch.failRequest", {
    requestId = request_id,
    errorReason = reason or "Failed",
  })
end

function Conn:_start_anonymous_request(params)
  local request = params.request or {}
  if request.method ~= "GET" then
    self:_fail_anonymous(params.requestId, "BlockedByClient")
    return
  end
  local ok_http, http = pcall(require, "http")
  if not ok_http or type(http.start) ~= "function"
      or type(http.poll) ~= "function" then
    self:_fail_anonymous(params.requestId, "Failed")
    return
  end
  local ok_start, handle, start_err = pcall(http.start, request.url, {
    headers = injector.anonymous_request_headers(request.headers),
    timeout = 10,
    follow_redirects = false,
    https_only = true,
    max_bytes = 8 * 1024 * 1024,
  })
  if not ok_start or not handle then
    log("public web request failed to start: "
      .. tostring(ok_start and start_err or handle))
    self:_fail_anonymous(params.requestId, "Failed")
    return
  end
  self.requests[params.requestId] = { http = http, handle = handle }
end

function Conn:_fulfill_anonymous(request_id, response, err)
  local plan, plan_err = injector.anonymous_response_plan(response)
  if not plan then
    log("public web request failed: " .. tostring(err or plan_err))
    self:_fail_anonymous(request_id, "Failed")
    return
  end
  if plan.action == "redirect" then
    send_cmd(self.sock, self.session, "Fetch.fulfillRequest", {
      requestId = request_id,
      responseCode = plan.status,
      responseHeaders = {
        { name = "Location", value = plan.url },
        { name = "Cache-Control", value = "no-store" },
      },
      body = "",
    })
    return
  end
  send_cmd(self.sock, self.session, "Fetch.fulfillRequest", {
    requestId = request_id,
    responseCode = plan.status,
    responseHeaders = {
      { name = "Content-Type", value = plan.content_type },
      { name = "Cache-Control", value = "no-store" },
    },
    body = b64.encode(response.body),
  })
end

function Conn:_poll_anonymous()
  for request_id, pending in pairs(self.requests) do
    local ok_poll, done, response, err = pcall(
      pending.http.poll, pending.handle, 0)
    if not ok_poll then
      self.requests[request_id] = nil
      self:_fail_anonymous(request_id, "Failed")
    elseif done then
      self.requests[request_id] = nil
      self:_fulfill_anonymous(request_id, response, err)
    end
  end
end

function Conn:_activate_recovery(url)
  if not url or not self.recovery_only then return end
  self.recovery_only = false
  self.recovery_url = url
  self.url = url
  send_cmd(self.sock, self.session, "Runtime.enable")
  send_cmd(self.sock, self.session, "Runtime.addBinding", { name = BINDING })
  self:_probe_ready()
  if self.fetch_enabled and not self.anonymous_reloaded then
    self.anonymous_reloaded = true
    send_cmd(self.sock, self.session, "Page.navigate", { url = url })
  end
end

function Conn:connect()
  local path = ws_path(self.ws_url)
  if not path then return false end
  local port = verified_cef_port()
  if not port then return false end
  local c = socket.tcp(); c:settimeout(5)
  if not c:connect(CEF_HOST, port) then
    -- The peer we vouched for is gone (or was never reachable). Drop the cached
    -- verdict so the next attempt re-checks who owns the port instead of riding
    -- the remaining TTL.
    peerauth.invalidate(g_peer_cache)
    return false
  end
  if not ws_handshake(c, path, port) then
    peerauth.invalidate(g_peer_cache)
    c:close()
    return false
  end
  c:settimeout(0)
  self.sock = c
  self.session = cdp.new_session()
  self.buf = ""
  self.injected = false
  if self.recovery_only then
    send_cmd(c, self.session, "Page.enable")
    self:_enable_fetch()
    self.history_probe_id = self.session._id + 1
    send_cmd(c, self.session, "Page.getNavigationHistory")
    log("attached recovery probe: " .. self.title)
    return true
  end
  self.deferred_after_id = nil
  self.deferred_sent = false
  local plan = injector.connection_plan(self.early,
    self.assets and self.assets.bypass_csp)
  local want_early_webkit = self.assets and type(self.assets.webkit_early_js) == "string"
    and self:_is_remote_webkit_target()
  if plan.runtime then send_cmd(c, self.session, "Runtime.enable") end
  if plan.page or want_early_webkit then send_cmd(c, self.session, "Page.enable") end
  if plan.bypass_csp then
    send_cmd(c, self.session, "Page.setBypassCSP", { enabled=true })
  end
  -- _enable_fetch is a no-op unless this target needs it (anonymous-web store
  -- pages, or a theme virtual-provider target). Ungated so parental anonymous
  -- reloads still enable Fetch, not only theme targets.
  if plan.fetch or (want_early_webkit and self.assets.virtual_provider) then
    self:_enable_fetch()
  end
  if plan.page or want_early_webkit then self:_install_webkit_early() end
  if plan.binding then
    send_cmd(c, self.session, "Runtime.addBinding", { name = BINDING })
  end
  if plan.inject_immediately then
    self:_inject_once()
    log("attached early: " .. self.title)
    return true
  end
  -- Do NOT inject yet: injecting while the UI is still initializing blanks the
  -- Steam render (Phase 4 finding). Gate the first injection on readiness —
  -- probe document.readyState now (covers the already-loaded case) and also
  -- inject on Page.loadEventFired (covers the still-loading case).
  if plan.ready_probe then self:_probe_ready() end
  if plan.visibility_probe then self:_probe_visibility() end
  log("attached + bound: " .. self.title)
  return true
end

-- Inject once, guarded so readyState + loadEventFired don't double-inject.
function Conn:_inject_once()
  if self.injected then return end
  self.injected = true
  self:inject()
end

function Conn:inject()
  local c, s, a = self.sock, self.session, self.assets
  if not a then return end
  -- Publish the connection token FIRST and unconditionally. Scripts that talk to
  -- the binding directly (the SharedJSContext guards) have no polyfill closure to
  -- read it from, and without it every call they make is dropped.
  send_cmd(c, s, "Runtime.evaluate",
    { expression = polyfill.token_js(self.token), returnByValue = true })
  if a.polyfill then
    -- Built here, not in boot: it embeds THIS connection's binding token.
    send_cmd(c, s, "Runtime.evaluate",
      { expression = polyfill.build(self.token), returnByValue = true })
  end
  for i, css in ipairs(a.css or {}) do
    local id = "lumen-css-" .. i
    local w = "(function(){if(document.getElementById(" .. json.encode(id) ..
      "))return;var s=document.createElement('style');s.id=" .. json.encode(id) ..
      ";s.textContent=" .. json.encode(css) ..
      ";(document.head||document.documentElement).appendChild(s);})()"
    send_cmd(c, s, "Runtime.evaluate", { expression = w, returnByValue = true })
  end
  for _, js in ipairs(a.js or {}) do
    send_cmd(c, s, "Runtime.evaluate", { expression = js, returnByValue = true })
  end
  if self.manager and not self.manager:is_gamepad_ui()
      and injector.is_menu_shell_target(self.title, self.url) then
    local vis = self.manager:has_visible_webview() and "true" or "false"
    send_cmd(c, s, "Runtime.evaluate",
      { expression = "window.__lumenWebviewVisible=" .. vis, returnByValue = true })
  end
  -- At cold boot the first tiny script installs a synchronous PopupManager
  -- prepaint guard.  Do not put the multi-megabyte compiled theme in that same
  -- evaluate: wait until Chromium acknowledges the guard, then send the heavy
  -- hook as a second command.  This preserves command ordering without using
  -- Target.setAutoAttach (which stalls Steam's login renderer).
  if self.early and not self.deferred_sent and #(a.deferred_js or {}) > 0 then
    self.deferred_after_id = s._id
  end
end

function Conn:_inject_deferred()
  if self.deferred_sent then return end
  self.deferred_sent = true
  self.deferred_after_id = nil
  for _, js in ipairs((self.assets and self.assets.deferred_js) or {}) do
    send_cmd(self.sock, self.session, "Runtime.evaluate",
      { expression = js, returnByValue = true })
  end
end

-- Handle a Runtime.bindingCalled: run the backend fn and resolve the page promise.
-- The payload must carry this connection's binding token. Runtime.addBinding
-- publishes window.__lumenSend to every execution context of the target,
-- subframes included, while the polyfill (and therefore the token) is evaluated
-- only in the page's own default context. Anything that calls the binding
-- without the token did not come from the code we injected: drop it silently.
-- Lightweight UI control relays must never wait behind a backlog of heavy
-- backend RPCs (e.g. GetGameUpdates or GetAboutVersions) queued in the same
-- drain batch. Prioritizing them and coalescing superseded open/close bursts
-- keeps the menubar button responsive even under heavy preload load.
local CONTROL_BINDINGS = {
  __lumenOpen = true,
  __lumenClose = true,
  __lumenViewVisibility = true,
  __lumenSlsWarn = true,
  __lumenChangelog = true,
}

function injector.is_control_binding(fn)
  return CONTROL_BINDINGS[fn] == true
end

function Conn:_resolve_binding(id, result)
  local expr = polyfill.resolve_js(json.encode(tostring(id)), json.encode(result))
  if self.sock then send_cmd(self.sock, self.session, "Runtime.evaluate", { expression = expr }) end
end

function Conn:_dispatch_binding_req(req)
  local id = req.id
  local result
  -- Control commands: open/close the Lumen overlay in EVERY injected context
  -- (main window + store/community web views). Only the currently-visible view's
  -- overlay is seen; the others are harmless no-ops behind hidden views. This
  -- renders the overlay natively in whichever view is on top, so input works and
  -- it survives minimize/restore — unlike hiding the embedded browser view.
  if req.fn == "__lumenOpen" or req.fn == "__lumenClose" then
    if self.manager then
      local opts = (req.fn == "__lumenOpen" and type(req.args) == "table"
        and req.args.optimistic == true) and { optimistic_shell = true } or nil
      self.manager:broadcast_overlay(req.fn == "__lumenOpen", opts)
    end
    result = '{"ok":true}'
  elseif req.fn == "__lumenViewVisibility" then
    if self.manager then
      self.manager:set_view_visibility(self.ws_url,
        req.args and req.args.visible == true, true)
    end
    result = '{"ok":true}'
  elseif req.fn == "__lumenSlsWarn" then
    -- Show the "slsteam-moon not loaded" warning in the on-top context (store
    -- web view when it's composited above the shell). Triggered from the shell
    -- after the loaded-check; broadcasting picks the visible view.
    if self.manager then self.manager:broadcast_sls_warn() end
    result = '{"ok":true}'
  elseif req.fn == "__lumenChangelog" then
    -- Show the post-update changelog modal in the on-top context (store/community
    -- web view when composited above the shell, otherwise the main Steam shell).
    local ok, reason = false, "no_manager"
    if self.manager then ok, reason = self.manager:broadcast_changelog() end
    result = json.encode({ ok = ok == true, target = reason })
  elseif req.fn == "__lumenSetLaunchOptions" then
    -- Relay: set a game's launch options. SteamClient lives only in
    -- SharedJSContext, not the store web view where the online-fix flow runs.
    local a = req.args or {}
    local appid = tonumber(a.appid)
    local options = a.options
    if appid and type(options) == "string" and self.manager
        and self.manager:set_launch_options(appid, options) then
      result = '{"ok":true}'
    else
      result = '{"ok":false}'
    end
  elseif req.fn == "__lumenValidateApp" then
    -- Relay: ask the Steam client to verify a game's files via its own
    -- steam://validate handler. SteamClient lives only in SharedJSContext, not
    -- the shell/web-view contexts the menu overlay runs in.
    local a = req.args or {}
    local appid = tonumber(a.appid)
    if appid and self.manager and self.manager:validate_app(appid) then
      result = '{"ok":true}'
    else
      result = '{"ok":false}'
    end
  elseif req.fn == "__lumenUninstallApp" then
    -- Relay: open Steam's own steam://uninstall/<appid> flow (its confirm
    -- dialog). For an installed pinned game, a verify won't switch the build,
    -- so the user uninstalls here, then reinstalls fresh at the pinned build.
    local a = req.args or {}
    local appid = tonumber(a.appid)
    if appid and self.manager and self.manager:uninstall_app(appid) then
      result = '{"ok":true}'
    else
      result = '{"ok":false}'
    end
  elseif req.fn == "__lumenOpenLibraryApp" then
    -- Open a game's library page (Game Updates card click). SteamClient lives
    -- only in SharedJSContext. Fire-and-forget.
    local a = req.args or {}
    local appid = tonumber(a.appid)
    if appid and self.manager and self.manager:open_library_app(appid) then
      result = '{"ok":true}'
    else
      result = '{"ok":false}'
    end
  elseif req.fn == "__lumenLuaToolsLoginOpen" then
    local a = req.args or {}
    local ok_open, reason = false, "no_shell"
    if self.manager then
      ok_open, reason = self.manager:lua_tools_login_open(tostring(a.url or ""))
    end
    result = ok_open and '{"ok":true}'
      or ('{"ok":false,"reason":' .. json.encode(tostring(reason or "invalid_url")) .. '}')
  elseif req.fn == "__lumenLuaToolsLoginClose" then
    local closed = 0
    if self.manager then closed = self.manager:lua_tools_login_close() or 0 end
    result = '{"ok":true,"closed":' .. tostring(closed) .. '}'
  elseif req.fn == "__lumenRyuuLoginOpen" then
    local ok_open, reason = false, "no_shell"
    if self.manager then
      ok_open, reason = self.manager:ryuu_login_open()
    end
    result = ok_open and '{"ok":true}'
      or ('{"ok":false,"reason":' .. json.encode(tostring(reason or "invalid_url")) .. '}')
  elseif req.fn == "__lumenRyuuLoginPoll" then
    local poll_res = { ok = false, status = "error", error = "no_shell" }
    if self.manager then
      poll_res = self.manager:ryuu_login_poll(self.registry)
    end
    result = json.encode(poll_res)
  elseif req.fn == "__lumenRyuuLoginClose" then
    local closed = 0
    if self.manager then closed = self.manager:ryuu_login_close() or 0 end
    result = '{"ok":true,"closed":' .. tostring(closed) .. '}'
  elseif req.fn == "__lumenClearDiscordSession" then
    local cookies, origins = 0, 0
    if self.manager then cookies, origins = self.manager:clear_discord_session() end
    result = '{"ok":true,"cookies":' .. tostring(cookies or 0)
      .. ',"origins":' .. tostring(origins or 0) .. '}'
  elseif req.fn == "__lumenOpenExternalUrl" then
    -- Open an external URL (the Cloud Saves OAuth page) in the default browser
    -- via Steam's own handler so it comes to the foreground. SteamClient lives
    -- only in SharedJSContext. ok:false when no such conn exists -> the caller
    -- falls back to a backend xdg-open.
    local a = req.args or {}
    if a.url and self.manager and self.manager:open_external_url(tostring(a.url)) then
      result = '{"ok":true}'
    else
      result = '{"ok":false}'
    end
  elseif req.fn == "__lumenRestartJSContext" then
    local prepared = self.manager and self.manager:commit_pending_channels()
    if prepared and self.manager:restart_js_context() then
      result = '{"ok":true}'
    else
      result = '{"ok":false}'
    end
  else
    result = injector.dispatch_method(self.registry, req.fn, req.args)
    if req.fn == "ApplySettingsChanges" and self.manager
        and type(self.manager.invalidate_luatools_settings_cache) == "function" then
      local ok_dec, decoded = pcall(json.decode, result)
      if ok_dec and type(decoded) == "table" and decoded.success == true then
        self.manager:invalidate_luatools_settings_cache(self)
      end
    end
  end
  -- Resolve the page-side promise. id + result passed as JS string literals.
  self:_resolve_binding(id, result)
end

-- Handle a Runtime.bindingCalled: parse, verify token, and dispatch.
function Conn:_on_binding(payload_str)
  local req, why = polyfill.parse_request(payload_str, self.token)
  if not req then
    log("binding call rejected (" .. tostring(why) .. "): " .. tostring(self.title))
    return
  end
  self:_dispatch_binding_req(req)
end

-- Drain available frames; handle bindingCalled + re-inject on recreation.
-- Returns false if the socket closed (caller drops the conn).
function Conn:drain()
  local c = self.sock
  local data, err, partial = c:receive("*a")
  local got = data or partial
  if got and #got > 0 then self.buf = self.buf .. got end
  if err == "closed" then return false end
  local control_queue = {}
  while true do
    local frame, opcode, rest, complete = wsframe.decode_frame(self.buf)
    if not complete then break end
    self.buf = rest
    if opcode == 0x8 then return false
    elseif opcode == 0x1 then
      local m = cdp.parse_message(frame)
      if (m.kind == "result" or m.kind == "error")
          and self.history_probe_id and m.id == self.history_probe_id then
        self.history_probe_id = nil
        if m.kind == "error" then
          self.recovery_failed = true
        else
          self:_activate_recovery(injector.page_recovery_url(self.url,
            m.result and m.result.entries,
            m.result and m.result.currentIndex))
        end
      elseif (m.kind == "result" or m.kind == "error")
          and self.fetch_enable_id and m.id == self.fetch_enable_id then
        self.fetch_enable_id = nil
        self.fetch_enabled = m.kind == "result"
        if m.kind == "error" and injector.recovery_fetch_error_needs_retry(
            self.recovery_only, self.recovery_url) then
          self.recovery_failed = true
        end
        local recovery_url = self.recovery_url
          or injector.page_recovery_url(self.url)
        if self.fetch_enabled and not self.anonymous_reloaded
            and recovery_url then
          self.anonymous_reloaded = true
          send_cmd(c, self.session, "Page.navigate", { url = recovery_url })
        end
      elseif (m.kind == "result" or m.kind == "error")
          and self.stale_doc_script_ids and self.stale_doc_script_ids[m.id] then
        self.stale_doc_script_ids[m.id] = nil
        local ident = m.kind == "result" and m.result and m.result.identifier
        if type(ident) == "string" and ident ~= "" and self.sock and self.session then
          pcall(send_cmd, self.sock, self.session,
            "Page.removeScriptToEvaluateOnNewDocument", { identifier = ident })
        end
      elseif (m.kind == "result" or m.kind == "error")
          and self.pending_doc_script_ids and self.pending_doc_script_ids[m.id] then
        self.pending_doc_script_ids[m.id] = nil
        local ident = m.kind == "result" and m.result and m.result.identifier
        if type(ident) == "string" and ident ~= "" then
          self.doc_script_ids[#self.doc_script_ids + 1] = ident
        end
      elseif (m.kind == "result" or m.kind == "error")
          and self.deferred_after_id and m.id == self.deferred_after_id then
        self:_inject_deferred()
      elseif m.kind == "result" and self.ready_probe_id and m.id == self.ready_probe_id then
        -- Reply to our document.readyState probe.
        self.ready_probe_id = nil
        local val = m.result and m.result.result and m.result.result.value
        if val == "complete" or val == "interactive" then
          self:_inject_once()
        end
        -- If "loading", wait for Page.domContentEventFired / Page.loadEventFired below.
      elseif m.kind == "result" and self.visibility_probe_id and m.id == self.visibility_probe_id then
        self.visibility_probe_id = nil
        local visible = m.result and m.result.result and m.result.result.value == true
        if self.manager and self.ws_url then
          self.manager:set_view_visibility(self.ws_url, visible, true)
        end
      elseif m.kind == "event" then
        if m.method == "Page.frameNavigated"
            and injector.recovery_navigation_needs_reroute(
              self.recovery_only, m.params and m.params.frame) then
          -- Steam may reuse the failed data: target for the real Store page.
          -- Close this probe so discovery can route the final URL to the right
          -- assets (ordinary Store, Special Offers, or no channel at all).
          self.recovery_failed = true
        elseif not injector.recovery_allows_event(self.recovery_only, m.method) then
          -- A failed document remains inert until its immediate history entry
          -- proves it came from Store/Community.
        elseif m.method == "Fetch.requestPaused" then
          local params = m.params or {}
          local url = params.request and params.request.url or ""
          if self.assets and self.assets.virtual_provider
              and url:find("^https://lumen%-theme%.local/") then
            -- Theme virtual asset (lumen-theme.local): fulfill from the provider.
            local ok_asset, bytes, mime = pcall(self.assets.virtual_provider, url)
            if ok_asset and bytes then
              send_cmd(c, self.session, "Fetch.fulfillRequest", {
                requestId=params.requestId, responseCode=200,
                responseHeaders={
                  {name="Content-Type",value=mime or "application/octet-stream"},
                  {name="Cache-Control",value="public, max-age=31536000, immutable"},
                  {name="Access-Control-Allow-Origin",value="*"},
                },
                body=b64.encode(bytes),
              })
            else
              send_cmd(c, self.session, "Fetch.fulfillRequest", {
                requestId=params.requestId, responseCode=404,
                responseHeaders={{name="Content-Type",value="text/plain"}},
                body=b64.encode("theme asset not found"),
              })
            end
          elseif self.assets and self.assets.anonymous_web == true
              and injector.anonymous_web_url(url) then
            self:_start_anonymous_request(params)
          else
            send_cmd(c, self.session, "Fetch.continueRequest", {
              requestId = params.requestId,
            })
          end
        elseif m.method == "Runtime.bindingCalled" and m.params and m.params.name == BINDING then
          local req, why = polyfill.parse_request(m.params.payload, self.token)
          if not req then
            log("binding call rejected (" .. tostring(why) .. "): " .. tostring(self.title))
          elseif CONTROL_BINDINGS[req.fn] then
            control_queue[#control_queue + 1] = req
          else
            self.pending_rpcs = self.pending_rpcs or {}
            self.pending_rpcs[#self.pending_rpcs + 1] = req
          end
        elseif m.method == "Page.loadEventFired" or m.method == "Page.domContentEventFired" then
          -- Page finished loading: safe to inject now.
          self:_inject_once()
        elseif m.method == "Runtime.executionContextsCleared" and not self.early then
          -- Context is being torn down; mark uninjected and clear stale
          -- visibility, but wait for Page.frameNavigated / executionContextCreated
          -- to restore domains and probe once (avoids a 4x recreation storm on
          -- Steam's data:text/html library tracking stub).
          self.injected = false
          if self.browser_target and self.manager and self.ws_url then
            self.manager:set_view_visibility(self.ws_url, false, true)
          end
          self.deferred_after_id = nil
          self.deferred_sent = false
        elseif m.method == "Runtime.executionContextCreated" or
               m.method == "Page.frameNavigated" or
               m.method == "Runtime.executionContextsCleared" then
          if m.method == "Runtime.executionContextCreated" and
             self.title == "SharedJSContext" and self.manager then
            if self.manager.theme_reload_pending then
              self.manager.theme_reload_cleared = true
              self.manager.next_attempt = 0
            end
            self.manager.theme_reload_pending = false
            self.manager.theme_reload_deadline = nil
          end
          self.injected = false
          if self.browser_target and self.manager and self.ws_url then
            self.manager:set_view_visibility(self.ws_url, false, true)
          end
          self.deferred_after_id = nil
          self.deferred_sent = false
          if injector.connection_plan(self.early).reinject_immediately then
            -- The early SharedJSContext connection owns only the lightweight
            -- popup hook. Keep it alive across context replacement without
            -- enabling Page, bindings or readiness probes during Steam boot.
            log("recreation early (" .. self.title .. "): " .. m.method .. " -> re-inject")
            if self.assets and type(self.assets.webkit_early_js) == "string"
                and self:_is_remote_webkit_target() then
              self:_install_webkit_early()
            end
            self:_inject_once()
          else
            -- Steam can replace the renderer behind a still-open target. CDP
            -- domains are target-session state, so restore all domains before
            -- probing readiness or creating virtual theme links. In particular
            -- Fetch.enable must precede reinjection; otherwise lumen-theme.local
            -- requests fail and remain empty until Lumen is restarted.
            local plan = injector.recreation_plan(false,
              self.assets and self.assets.virtual_provider ~= nil,
              self.assets and self.assets.bypass_csp)
            log("recreation (" .. self.title .. "): " .. m.method .. " -> restore domains + re-inject (gated)")
            if plan.runtime then send_cmd(c, self.session, "Runtime.enable") end
            if plan.page then send_cmd(c, self.session, "Page.enable") end
            if plan.bypass_csp then
              send_cmd(c, self.session, "Page.setBypassCSP", { enabled=true })
            end
            if plan.fetch then self:_enable_fetch() end
            if plan.page then self:_install_webkit_early() end
            if plan.binding then
              send_cmd(c, self.session, "Runtime.addBinding", { name = BINDING })
            end
            if plan.ready_probe then self:_probe_ready() end
            if plan.visibility_probe then self:_probe_visibility() end
          end
        end
      end
    end
  end
  -- Process all control bindings first, coalescing superseded open/close bursts
  -- so a stale __lumenClose queued behind a slow RPC never closes a freshly
  -- reopened overlay when [__lumenClose, __lumenOpen] arrive together.
  if #control_queue > 0 then
    local last_overlay_idx
    for i, req in ipairs(control_queue) do
      if req.fn == "__lumenOpen" or req.fn == "__lumenClose" then
        last_overlay_idx = i
      end
    end
    for i, req in ipairs(control_queue) do
      if (req.fn == "__lumenOpen" or req.fn == "__lumenClose")
          and i < last_overlay_idx then
        self:_resolve_binding(req.id, '{"ok":true}')
      else
        self:_dispatch_binding_req(req)
      end
    end
  end
  -- Run at most one normal RPC per drain tick so the event loop can read fresh
  -- socket frames (e.g. a new __lumenOpen / __lumenClose) before starting the
  -- next queued heavy RPC (GetGameUpdates / GetAboutVersions).
  if self.pending_rpcs and #self.pending_rpcs > 0 then
    local next_req = table.remove(self.pending_rpcs, 1)
    self:_dispatch_binding_req(next_req)
  end
  if self.recovery_failed then return false end
  self:_poll_anonymous()
  return true
end

function Conn:close()
  if self.manager and self.ws_url then
    self.manager:set_view_visibility(self.ws_url, false, true)
  end
  if self.sock and self.session and self.doc_script_ids then
    for _, ident in ipairs(self.doc_script_ids) do
      pcall(send_cmd, self.sock, self.session,
        "Page.removeScriptToEvaluateOnNewDocument", { identifier = ident })
    end
  end
  self.doc_script_ids = {}
  self.pending_doc_script_ids = {}
  self.stale_doc_script_ids = {}
  self.webkit_doc_installed = false
  if self.sock then pcall(function() self.sock:close() end) end
  self.sock = nil
end

-- ── discovery cadence ──────────────────────────────────────────────────────
-- Before the first successful attach, a failed /json is the NORMAL state: Steam
-- has not opened its CEF endpoint yet (or the contract still names the previous
-- session's port). Backing off on those expected failures used to blind the
-- sidecar for up to 8 s at a time (measured: 1 -> 2 -> 4 -> 8 s while Steam was
-- already painting), so pre-attach discovery runs at a fixed cadence instead.
-- The doubling backoff is kept for POST-injection reconnects, where repeated
-- failures really do mean "nothing to talk to".
injector.DISCOVER_INTERVAL = 0.3
injector.RECONNECT_BACKOFF_MAX = 15

-- next_retry_delay(attached_once, backoff) -> seconds to wait after a failed or
-- not-yet-ready probe. Pure.
function injector.next_retry_delay(attached_once, backoff)
  if not attached_once then return injector.DISCOVER_INTERVAL end
  return math.max(injector.DISCOVER_INTERVAL, tonumber(backoff) or 1)
end

-- grow_backoff(attached_once, backoff) -> the backoff to use for the NEXT
-- failure. Pure; stays at 1 until the first attach has happened.
function injector.grow_backoff(attached_once, backoff)
  if not attached_once then return 1 end
  return math.min((tonumber(backoff) or 1) * 2, injector.RECONNECT_BACKOFF_MAX)
end
-- ── Browser/root theme gateway ─────────────────────────────────────────────
-- Millennium owns Chromium's remote-debugging pipe, where Fetch is global.
-- Lumen deliberately stays a sidecar and only has the public debugging port,
-- so it must use the port's flattened Target sessions instead: new renderers
-- are paused, their tiny virtual-file provider is enabled, SharedJSContext gets
-- the PopupManager hook as an evaluate-on-new-document script, and only then is
-- the renderer resumed. No theme/default flash can occur in that ordering.
local BrowserConn = {}
BrowserConn.__index = BrowserConn

local function browser_conn_new(ws_url, gateway)
  return setmetatable({
    ws_url=ws_url,
    gateway=gateway,
    sock=nil,
    session=nil,
    buf="",
    sessions={},
    setup_pending={},
    setup_counts={},
    manual_pending={},
    auto_attach_id=nil,
    get_targets_id=nil,
    attaching_targets={},
    enabled=false,
    enable_failed=false,
    send_failed=false,
    setup_failed=false,
  }, BrowserConn)
end

local function shared_target(info)
  return injector.shared_theme_target(info)
end

-- Decide which browser-level setup a newly attached target needs.  Theme
-- documents can navigate inside an already-created target (Change Account is
-- the important example), so every page receives an evaluate-on-new-document
-- hook.  Workers and other non-document targets only need to be resumed.
function injector.browser_target_setup_plan(info, waiting, bypass_csp)
  local page = type(info) == "table" and info.type == "page"
  return {
    fetch = page,
    bootstrap = page,
    bypass_csp = page and bypass_csp == true,
    run_immediately = page and waiting ~= true,
  }
end

function BrowserConn:_send_child(session_id, method, params, pending)
  local id = self.session._id + 1
  if not send_cmd(self.sock, self.session, method, params, session_id) then
    self.send_failed = true
    return nil
  end
  if pending then self.setup_pending[id] = pending end
  return id
end

function BrowserConn:_resume(session_id)
  self:_send_child(session_id, "Runtime.runIfWaitingForDebugger", {})
end

function BrowserConn:_queue_setup(session_id, kind, method, params, extra)
  local pending = extra or {}
  pending.session_id = session_id
  pending.kind = kind
  local id = self:_send_child(session_id, method, params, pending)
  if id then
    self.setup_counts[session_id] = (self.setup_counts[session_id] or 0) + 1
  end
  return id
end

-- The login observer mirrors Millennium's safe discovery model: discover the
-- SharedJSContext and attach to that one target explicitly.  It never pauses
-- renderer creation and never calls Target.setAutoAttach, which CEF 126 can
-- turn into a blank or permanently loading account selector.
function BrowserConn:_consider_manual_target(info)
  if not self.gateway.login_only or not shared_target(info) then return end
  local target_id = info.targetId
  if not target_id or self.attaching_targets[target_id] then return end
  for _, state in pairs(self.sessions) do
    if state.info and state.info.targetId == target_id then return end
  end
  local id = self.session._id + 1
  if self:_send_child(nil, "Target.attachToTarget",
      {targetId=target_id, flatten=true}) then
    self.attaching_targets[target_id] = true
    self.manual_pending[id] = {kind="attach", info=info, target_id=target_id}
  end
end

function BrowserConn:_install_bootstrap(session_id, run_immediately)
  local state = self.sessions[session_id]
  if not state or state.info.type ~= "page" then return true end
  if state.script_id then
    self:_send_child(session_id, "Page.removeScriptToEvaluateOnNewDocument",
      {identifier=state.script_id})
    state.script_id = nil
  end
  state.bootstrap_source = nil
  local source = state.shared and self.gateway.shared_bootstrap_source
    or self.gateway.document_bootstrap_source
  if type(source) ~= "string" then return true end
  return self:_queue_setup(session_id, "bootstrap",
    "Page.addScriptToEvaluateOnNewDocument",
    injector.document_bootstrap_params(source, run_immediately),
    {source=source}) ~= nil
end

function BrowserConn:_setup_target(session_id, info, waiting)
  if self.sessions[session_id] then return end
  local state = {
    info=info or {},
    waiting=waiting == true,
    shared=shared_target(info),
    bypass_csp=false,
  }
  self.sessions[session_id] = state
  if state.info.type ~= "page" then
    if state.waiting then self:_resume(session_id) end
    return
  end
  if self.gateway.login_only then
    if state.shared then
      self:_send_child(session_id, "Runtime.enable", {})
      local id = self.session._id + 1
      if self:_send_child(session_id, "Runtime.evaluate", {
          expression=self.gateway.login_guard_source, returnByValue=true }) then
        self.manual_pending[id] = {kind="guard", session_id=session_id}
      end
    end
    return
  end
  local setup = injector.browser_target_setup_plan(
    state.info, state.waiting, self.gateway.bypass_csp)
  if setup.bypass_csp then
    self:_queue_setup(session_id, "csp", "Page.setBypassCSP", {enabled=true})
    state.bypass_csp = true
  end
  if setup.fetch then
    self:_queue_setup(session_id, "fetch", "Fetch.enable",
      {patterns=injector.browser_fetch_patterns(self.gateway)})
  end
  -- Existing targets need recovery now; future targets are paused before their
  -- first document and run the hook only as part of that new document.
  if setup.bootstrap then
    self:_install_bootstrap(session_id, setup.run_immediately)
  end
  local startup = injector.renderer_startup_plan(state.waiting)
  if startup.resume_after_queue then
    self:_resume(session_id)
    state.waiting = false
  end
end

function BrowserConn:_fulfill_virtual(params, session_id)
  local url = params.request and params.request.url
  local ok_asset, bytes, content_type = pcall(
    self.gateway.virtual_provider, url)
  if ok_asset and bytes then
    self:_send_child(session_id, "Fetch.fulfillRequest", {
      requestId=params.requestId,
      responseCode=200,
      responseHeaders={
        {name="Content-Type",value=content_type or "application/octet-stream"},
        {name="Cache-Control",value="public, max-age=31536000, immutable"},
        {name="Access-Control-Allow-Origin",value="*"},
      },
      body=b64.encode(bytes),
    })
  else
    self:_send_child(session_id, "Fetch.fulfillRequest", {
      requestId=params.requestId,
      responseCode=404,
      responseHeaders={{name="Content-Type",value="text/plain"}},
      body=b64.encode("theme asset not found"),
    })
  end
end

function BrowserConn:_handle_paused_request(params, session_id)
  if type(self.gateway.virtual_provider) == "function" then
    self:_fulfill_virtual(params, session_id)
  else
    self:_send_child(session_id, "Fetch.continueRequest", {
      requestId=params.requestId,
    })
  end
end

function BrowserConn:_finish_setup(message)
  local pending = self.setup_pending[message.id]
  if not pending then return false end
  self.setup_pending[message.id] = nil
  local session_id = pending.session_id
  local state = self.sessions[session_id]
  if message.kind ~= "result" then
    self.setup_failed = true
  elseif state and pending.kind == "bootstrap" then
    state.script_id = message.result and message.result.identifier
    state.bootstrap_source = pending.source
  elseif state and pending.kind == "fetch" then
    state.fetch_enabled = true
  end
  local left = math.max(0, (self.setup_counts[session_id] or 1) - 1)
  self.setup_counts[session_id] = left > 0 and left or nil
  return true
end

function BrowserConn:_handle_result(message)
  local manual = self.manual_pending[message.id]
  if manual then
    self.manual_pending[message.id] = nil
    if manual.kind == "attach" then
      self.attaching_targets[manual.target_id] = nil
      local session_id = message.result and message.result.sessionId
      if session_id then self:_setup_target(session_id, manual.info, false) end
    elseif manual.kind == "guard" then
      local state = self.sessions[manual.session_id]
      if state and state.shared then
        state.theme_sent = true
        self:_send_child(manual.session_id, "Runtime.evaluate", {
          expression=self.gateway.login_theme_source, returnByValue=true })
      end
    end
    return
  end
  if self.get_targets_id and message.id == self.get_targets_id then
    self.get_targets_id = nil
    for _, info in ipairs((message.result and message.result.targetInfos) or {}) do
      self:_consider_manual_target(info)
    end
    return
  end
  if self.auto_attach_id and message.id == self.auto_attach_id then
    self.enabled = message.kind == "result"
    self.enable_failed = not self.enabled
    return
  end
  self:_finish_setup(message)
end

function BrowserConn:_handle_event(message)
  local params = message.params or {}
  if (message.method == "Target.targetCreated"
      or message.method == "Target.targetInfoChanged") and params.targetInfo then
    self:_consider_manual_target(params.targetInfo)
  elseif message.method == "Target.attachedToTarget" then
    self:_setup_target(params.sessionId, params.targetInfo,
      params.waitingForDebugger)
  elseif message.method == "Target.detachedFromTarget" then
    self.sessions[params.sessionId] = nil
    self.setup_counts[params.sessionId] = nil
  elseif message.method == "Fetch.requestPaused" and message.session_id then
    self:_handle_paused_request(params, message.session_id)
  elseif self.gateway.login_only
      and message.method == "Runtime.executionContextsCleared"
      and message.session_id and self.sessions[message.session_id] then
    local state = self.sessions[message.session_id]
    state.theme_sent = false
    self:_send_child(message.session_id, "Runtime.evaluate", {
      expression=self.gateway.login_guard_source, returnByValue=true })
    local id = self.session._id
    self.manual_pending[id] = {kind="guard", session_id=message.session_id}
  end
end

function BrowserConn:_consume(bytes)
  if bytes and #bytes > 0 then self.buf = self.buf .. bytes end
  while true do
    local frame, opcode, rest, complete = wsframe.decode_frame(self.buf)
    if not complete then break end
    self.buf = rest
    if opcode == 0x8 then return false end
    if opcode == 0x1 then
      local ok, message = pcall(cdp.parse_message, frame)
      if ok and message then
        if message.kind == "event" then self:_handle_event(message)
        else self:_handle_result(message) end
      end
    end
  end
  return true
end

function BrowserConn:_pump(timeout)
  if self.send_failed or self.setup_failed then return false end
  self.sock:settimeout(timeout or 0)
  local chunk, err, partial = self.sock:receive(8192)
  self.sock:settimeout(0)
  local got = chunk or partial
  if got and #got > 0 and not self:_consume(got) then return false end
  return err ~= "closed" and not self.send_failed and not self.setup_failed
end

function BrowserConn:_wait_until(predicate, seconds)
  local deadline = socket.gettime() + (seconds or 2)
  while socket.gettime() < deadline do
    if predicate() then return true end
    if not self:_pump(math.min(0.05, deadline - socket.gettime())) then return false end
  end
  return predicate()
end

function BrowserConn:connect()
  local path = ws_path(self.ws_url)
  if not path then return false end
  local port = verified_cef_port()
  if not port then return false end
  local c = socket.tcp(); c:settimeout(5)
  if not c:connect(CEF_HOST, port) then
    peerauth.invalidate(g_peer_cache)
    return false
  end
  if not ws_handshake(c, path, port) then
    peerauth.invalidate(g_peer_cache)
    c:close()
    return false
  end
  c:settimeout(0)
  self.sock = c
  self.session = cdp.new_session()
  self.buf = ""
  if not send_cmd(c, self.session, "Target.setDiscoverTargets", {discover=true}) then
    self:close(false)
    return false
  end
  if not injector.browser_uses_auto_attach(self.gateway) then
    self.get_targets_id = self.session._id + 1
    if not send_cmd(c, self.session, "Target.getTargets", {}) then
      self:close(false)
      return false
    end
    self.enabled = true
    log("manual SharedJSContext theme observer attached")
    return true
  end
  self.auto_attach_id = self.session._id + 1
  if not send_cmd(c, self.session, "Target.setAutoAttach",
      injector.browser_auto_attach_params(true)) then
    self:close(false)
    return false
  end
  local ready = self:_wait_until(function()
    return self.send_failed or self.setup_failed
      or ((self.enabled or self.enable_failed)
          and next(self.setup_pending) == nil)
  end, 3)
  if not ready or not self.enabled or self.send_failed or self.setup_failed then
    self:close(false)
    return false
  end
  log("browser theme gateway attached; renderer startup gate active")
  return true
end

function BrowserConn:update_gateway(gateway)
  local old_source = self.gateway.document_bootstrap_source
  local old_shared_source = self.gateway.shared_bootstrap_source
  local old_login_guard = self.gateway.login_guard_source
  local old_login_theme = self.gateway.login_theme_source
  local old_login_only = self.gateway.login_only
  local old_bypass_csp = self.gateway.bypass_csp
  self.setup_failed = false
  self.gateway = gateway
  if old_source == gateway.document_bootstrap_source
      and old_shared_source == gateway.shared_bootstrap_source
      and old_login_guard == gateway.login_guard_source
      and old_login_theme == gateway.login_theme_source
      and old_login_only == gateway.login_only
      and old_bypass_csp == gateway.bypass_csp then return true end
  if gateway.login_only then
    for session_id, state in pairs(self.sessions) do
      if state.shared then
        local id = self.session._id + 1
        if self:_send_child(session_id, "Runtime.evaluate", {
            expression=gateway.login_guard_source, returnByValue=true }) then
          self.manual_pending[id] = {kind="guard", session_id=session_id}
        end
      end
    end
    return true
  end
  for session_id, state in pairs(self.sessions) do
    -- Prepare only. Applying in the current context would recreate the exact
    -- live-theme race this gateway exists to remove; RestartJSContext follows
    -- after registration is acknowledged.
    if state.info and state.info.type == "page" and not gateway.login_only then
      if state.bypass_csp ~= (gateway.bypass_csp == true) then
        self:_queue_setup(session_id, "csp", "Page.setBypassCSP",
          {enabled=gateway.bypass_csp == true})
        state.bypass_csp = gateway.bypass_csp == true
      end
      self:_install_bootstrap(session_id, false)
    end
  end
  local ready = self:_wait_until(function()
    if self.send_failed or self.setup_failed then return true end
    for _, state in pairs(self.sessions) do
      if state.info and state.info.type == "page" then
        local desired = state.shared and gateway.shared_bootstrap_source
          or gateway.document_bootstrap_source
        if state.bootstrap_source ~= desired
            or (state.bypass_csp == true) ~= (gateway.bypass_csp == true) then
          return false
        end
      end
    end
    return true
  end, 3)
  return ready and not self.send_failed and not self.setup_failed
end

function BrowserConn:drain()
  if self.send_failed or self.setup_failed then return false end
  local data, err, partial = self.sock:receive("*a")
  local got = data or partial
  if got and #got > 0 and not self:_consume(got) then return false end
  return err ~= "closed" and not self.send_failed and not self.setup_failed
end

function BrowserConn:close(disable)
  if disable ~= false and self.sock and self.session and self.enabled then
    for session_id, state in pairs(self.sessions) do
      if state.waiting then self:_resume(session_id) end
      if not self.gateway.login_only and state.info and state.info.type == "page" then
        self:_send_child(session_id, "Fetch.disable", {})
      end
      if state.bypass_csp then
        self:_send_child(session_id, "Page.setBypassCSP", {enabled=false})
      end
      if state.script_id then
        self:_send_child(session_id, "Page.removeScriptToEvaluateOnNewDocument",
          {identifier=state.script_id})
      end
    end
    if injector.browser_uses_auto_attach(self.gateway) then
      local disable_id = self.session._id + 1
      send_cmd(self.sock, self.session, "Target.setAutoAttach",
        injector.browser_auto_attach_params(false))
      self:_wait_until(function()
        -- The command id is consumed even though no special result state is kept.
        return self.session._id >= disable_id and next(self.setup_pending) == nil
      end, 0.25)
    end
  end
  if self.sock then pcall(function() self.sock:close() end) end
  self.sock = nil
  self.enabled = false
  self.sessions = {}
  self.setup_pending = {}
  self.setup_counts = {}
  self.manual_pending = {}
  self.attaching_targets = {}
end

-- ── Multi-target manager (cooperative new/fds/tick) ────────────────────────
local State = {}
State.__index = State

-- new{ channels={ {titles=, origins=, assets=, remote=}, ... }, registry=, ... }
-- Back-compat: a single { targets=, target_origins=, assets= } is accepted and
-- folded into one channel.
function injector.new(opts)
  opts = opts or {}
  local channels = opts.channels
  if not channels then
    local titles = {}
    if opts.targets then
      for _, t in ipairs(opts.targets) do titles[t] = true end
    else
      titles["SharedJSContext"] = true
    end
    channels = { { titles = titles, origins = opts.target_origins,
                   assets = opts.assets } }
  end
  return setmetatable({
    channels = channels,
    registry = opts.registry,
    conns = {},          -- ws_url -> Conn
    backoff = 1,
    next_attempt = 0,
    ui_ready = false,    -- latched once Steam's main UI is up (post-login/paint)
    attached_once = false, -- has any target ever been attached? (gates backoff)
    last_port = nil,     -- CEF port the current backoff was armed against
    shared_ws_url = nil,
    gamepad_ui = false,  -- refreshed from Steam's current CEF target markers
    on_ui_ready = opts.on_ui_ready,
    visible_views = {},  -- browser ws_url -> true, reported by visibilitychange
    theme_generation = 0,
    pending_theme_generation = nil,
    active_theme_generation = 0,
  }, State)
end

function State:_mark_ui_ready()
  if self.ui_ready then return false end
  self.ui_ready = true
  if type(self.on_ui_ready) == "function" then
    local ok, err = pcall(self.on_ui_ready)
    if not ok then log("UI ready callback failed: " .. tostring(err)) end
  end
  return true
end

-- Track the steamwebhelper generation through SharedJSContext's websocket
-- identity. Steam restarts (and Change Account) replace the entire webhelper
-- generation while Lumen stays alive inside its grace window. If ui_ready stays
-- latched from the dead generation, the new SharedJSContext gets the full
-- readiness-gated connection and its login window paints before the theme popup
-- hook is installed. Resetting readiness here makes the cold-boot path attach
-- the lightweight hook immediately, before Steam creates that window, and keeps
-- CDP domains from being enabled prematurely. No work is added while the
-- websocket identity remains stable.
function State:observe_shared_generation(targets)
  local current
  for _, target in ipairs(targets or {}) do
    if target.title == "SharedJSContext" and target.webSocketDebuggerUrl then
      current = target.webSocketDebuggerUrl
      break
    end
  end
  if not current then return false end
  if not self.shared_ws_url then
    self.shared_ws_url = current
    return false
  end
  if self.shared_ws_url == current then return false end
  for _, conn in pairs(self.conns) do
    if conn.close then conn:close() end
  end
  self.conns = {}
  self.visible_views = {}
  self.shared_ws_url = current
  self.ui_ready = false
  self.early_grace_deadline = nil
  self.theme_reload_pending = nil
  self.theme_reload_cleared = nil
  self.theme_reload_deadline = nil
  self.backoff = 1
  self.next_attempt = 0
  self.gamepad_ui = false
  return true
end

function State:idle_delay()
  return self.ui_ready and 1 or injector.discovery_retry_delay(false, self.backoff)
end

-- Keep one global provider only while a custom theme is active. Switching
-- between themes updates its provider atomically without a Fetch gap; disabling
-- themes explicitly disables Fetch and closes the root socket before reload.
function State:_sync_browser_gateway()
  local desired = injector.theme_gateway_config(self.channels, self.ui_ready)
    or injector.login_theme_gateway(self.channels, self.ui_ready)
  if not desired then
    if self.browser_conn then
      self.browser_conn:close(true)
      self.browser_conn = nil
      log("browser theme gateway disabled")
    end
    return true
  end
  if self.browser_conn and self.browser_conn.sock and self.browser_conn.enabled then
    local updated = self.browser_conn:update_gateway(desired)
    if not updated then
      self.browser_conn:close(false)
      self.browser_conn = nil
    end
    return updated
  end
  if self.browser_conn then self.browser_conn:close(false); self.browser_conn = nil end
  local ws_url = browser_ws_url()
  if not ws_url then return false end
  local conn = browser_conn_new(ws_url, desired)
  if not conn:connect() then return false end
  self.browser_conn = conn
  return true
end

-- fds() -> array of currently-open CDP sockets for select().
function State:fds()
  local out = {}
  if self.browser_conn and self.browser_conn.sock then
    out[#out + 1] = self.browser_conn.sock
  end
  for _, conn in pairs(self.conns) do
    if conn.sock then out[#out + 1] = conn.sock end
  end
  return out
end

-- libcurl's multi interface needs frequent cooperative polling while a public
-- document is in flight. Keep the ordinary one-second idle cadence everywhere
-- else; this becomes true only for the short lifetime of an intercepted load.
function State:needs_fast_tick()
  for _, conn in pairs(self.conns) do
    if conn.requests and next(conn.requests) ~= nil then return true end
    if conn.pending_rpcs and #conn.pending_rpcs > 0 then return true end
  end
  return false
end
-- How long the loop may block before calling tick() again. A pending browser
-- request needs the fast cadence; before the first attach we want the discovery
-- cadence (otherwise a one-second sleep, not the discovery interval, is what
-- decides how quickly the moon button appears); afterwards the idle second is
-- enough because attached sockets wake select() themselves.
function State:poll_timeout()
  if self:needs_fast_tick() then return 0.01 end
  if not self.attached_once then return injector.DISCOVER_INTERVAL end
  if self.theme_reload_pending then return 0.05 end
  return 1
end
-- Sync the routed target set for `channels` into live connections. Existing
-- connections whose composed assets (or browser/early role) changed are closed
-- and rebuilt so a live theme switch re-injects cleanly; recovery targets are
-- added by route_targets_with_recovery for the anonymous-web store path.
function State:_sync_targets(targets, channels, early)
  local routed = injector.route_targets_with_recovery(targets, channels)
  for _, r in ipairs(routed) do
    local t = r.target
    local existing = self.conns[t.webSocketDebuggerUrl]
    if existing then
      local old, new = existing.assets or {}, r.assets or {}
      local changed = #(old.js or {}) ~= #(new.js or {})
        or #(old.css or {}) ~= #(new.css or {})
        or #(old.deferred_js or {}) ~= #(new.deferred_js or {})
        or (old.polyfill ~= nil) ~= (new.polyfill ~= nil)
        or (old.virtual_provider ~= nil) ~= (new.virtual_provider ~= nil)
        or old.virtual_provider ~= new.virtual_provider
        or old.webkit_early_js ~= new.webkit_early_js
        or existing.browser_target ~= (r.browser == true)
        or existing.early ~= (early == true)
      if changed then
        log("routing changed: " .. tostring(existing.title) .. " -> " .. tostring(t.title))
        existing:close(); self.conns[t.webSocketDebuggerUrl] = nil; existing = nil
      end
    end
    if not existing then
      local conn = conn_new(t, r.assets, self.registry, self, r.recovery, r.browser, early)
      if conn:connect() then
        self.conns[t.webSocketDebuggerUrl] = conn
        -- First attach reached: from here on, repeated failures are genuine
        -- reconnect failures and may back off.
        self.attached_once = true
      end
    end
  end
end
-- Discover wanted targets and connect to any not yet connected (backoff-gated).
function State:_discover()
  -- Sub-second clock: os.time() has one-second granularity, which cannot express
  -- the pre-attach discovery cadence.
  local now = socket.gettime()
  -- A live theme apply parks discovery until Steam replaces SharedJSContext (or
  -- the deadline lapses), so the reload isn't raced by a stale route.
  if self.theme_reload_pending then
    if now < (self.theme_reload_deadline or 0) then return end
    self.theme_reload_pending = false
    self.theme_reload_deadline = nil
  end
  -- Read the contract every tick (it is a few bytes) so this session's port is
  -- picked up the moment the client publishes it. A backoff armed against the
  -- OLD endpoint must not delay the first attempt against the new one.
  local port = cef_port()
  if port ~= self.last_port then
    if self.last_port ~= nil then
      log("CEF port changed " .. tostring(self.last_port) .. " -> " .. tostring(port)
        .. " -> retrying discovery immediately")
    end
    self.last_port = port
    self.backoff = 1
    self.next_attempt = 0
  end
  if now < self.next_attempt then return end
  local targets, err = list_all_targets()
  if not targets then
    self.next_attempt = now + injector.next_retry_delay(self.attached_once, self.backoff)
    self.backoff = injector.grow_backoff(self.attached_once, self.backoff)
    return
  end
  self.backoff = 1
  self.next_attempt = now + self:idle_delay()
  self.gamepad_ui = injector.targets_have_gamepad_ui(targets)
  if self:observe_shared_generation(targets) then
    log("new SharedJSContext generation -> returning to early bootstrap")
  end
  -- Hold off the FULL channel set until Steam's main UI is up (attaching to
  -- SharedJSContext during login/init stalls boot). But install the early
  -- SharedJSContext popup hook first, so the theme is armed before the login
  -- window paints (no theme flash), then a short grace tick lets its
  -- Runtime.evaluate reach CEF before full routing promotes the socket.
  if not self.ui_ready then
    local early = {}
    for _, ch in ipairs(self.channels) do if ch.early then early[#early + 1] = ch end end
    if #early > 0 then self:_sync_targets(targets, early, true) end
    if not injector.targets_ui_ready(targets) then
      -- Readiness is polled, never backed off: the gate itself is unchanged (it
      -- is what prevents the black-screen boot), only how often we look.
      self.next_attempt = now + injector.DISCOVER_INTERVAL
      return
    end
    local have_early = false
    for _, conn in pairs(self.conns) do if conn.early then have_early = true; break end end
    if have_early and not self.early_grace_deadline then
      self.early_grace_deadline = now + injector.DISCOVER_INTERVAL
      self.next_attempt = self.early_grace_deadline
      return
    end
    self.early_grace_deadline = nil
    self:_mark_ui_ready()
    log("Steam UI ready -> attaching full channel set")
  end
  -- Route each target to its channel's assets (store web views -> luatools.js;
  -- SharedJSContext -> lumen-menu bundle). First matching channel wins.
  self:_sync_targets(targets, self.channels)
end
-- Replace routing after a live theme setting change. Closing the CDP sockets is
-- intentional: rediscovery rebuilds each connection with the new composed
-- asset set, and RestartJSContext then starts from a clean theme JS context.
function State:set_channels(channels, preserve_control)
  for url, conn in pairs(self.conns) do
    if preserve_control and conn.title == "SharedJSContext" then
      -- Keep only the transport needed to call RestartJSContext. If the old
      -- assets remain here, its executionContextCreated handler re-injects the
      -- previous theme into the brand-new context before rediscovery replaces
      -- the route, producing a visible old/default/new sequence.
      conn.assets = nil
    else
      conn:close(); self.conns[url] = nil
    end
  end
  self.channels = channels or {}
  self.next_attempt = 0
  return self:_sync_browser_gateway()
end
function State:queue_channels(channels)
  self.theme_generation = (self.theme_generation or 0) + 1
  self.pending_channels = channels
  self.pending_theme_generation = self.theme_generation
  return self.theme_generation
end
function State:commit_pending_channels()
  if not self.pending_channels then return false end
  local pending = self.pending_channels
  local gen = self.pending_theme_generation or (self.theme_generation or 0)
  self.pending_channels = nil
  self.pending_theme_generation = nil
  self.active_theme_generation = gen
  local transition = injector.theme_transition_expr()
  for _, conn in pairs(self.conns) do
    if conn.sock and conn.title ~= "SharedJSContext" then
      send_cmd(conn.sock, conn.session, "Runtime.evaluate", {expression=transition})
    end
  end
  if not self:set_channels(pending, true) then
    log("theme reload postponed: browser gateway was not ready")
    return false
  end
  -- Arm the preserved SharedJSContext connection with document-start theme
  -- hooks before RestartJSContext() runs so Steam's main window is themed on
  -- its very first paint even when native file preloading is not active.
  local reload_guard, reload_theme
  for _, ch in ipairs(pending or {}) do
    local a = ch.assets
    if type(a) == "table" then
      if type(a.shared_reload_guard_js) == "string" then reload_guard = a.shared_reload_guard_js end
      if type(a.shared_reload_theme_js) == "string" then reload_theme = a.shared_reload_theme_js end
    end
  end
  for _, conn in pairs(self.conns) do
    if conn.sock and conn.session and conn.title == "SharedJSContext" then
      if conn.doc_script_ids then
        for _, ident in ipairs(conn.doc_script_ids) do
          pcall(send_cmd, conn.sock, conn.session,
            "Page.removeScriptToEvaluateOnNewDocument", { identifier = ident })
        end
        conn.doc_script_ids = {}
      end
      -- Any still-in-flight Page.addScriptToEvaluateOnNewDocument replies from
      -- an earlier theme switch must be revoked as soon as their identifier
      -- arrives so stale theme scripts never linger across consecutive switches.
      conn.stale_doc_script_ids = conn.stale_doc_script_ids or {}
      if conn.pending_doc_script_ids then
        for cmd_id in pairs(conn.pending_doc_script_ids) do
          conn.stale_doc_script_ids[cmd_id] = true
        end
        conn.pending_doc_script_ids = {}
      else
        conn.pending_doc_script_ids = {}
      end
      if reload_guard then
        local id = conn.session._id + 1
        if send_cmd(conn.sock, conn.session, "Page.addScriptToEvaluateOnNewDocument",
            { source = reload_guard }) then
          conn.pending_doc_script_ids[id] = true
        end
      end
      if reload_theme then
        local id = conn.session._id + 1
        if send_cmd(conn.sock, conn.session, "Page.addScriptToEvaluateOnNewDocument",
            { source = reload_theme }) then
          conn.pending_doc_script_ids[id] = true
        end
      end
    end
  end
  self.theme_reload_pending = true
  self.theme_reload_cleared = nil
  self.theme_reload_deadline = socket.gettime() + 5
  return true
end
function State:is_gamepad_ui()
  return self.gamepad_ui == true
end

-- Relay a validated queue event to the SharedJSContext toast bridge. The
-- caller checks is_gamepad_ui() first; Desktop Mode continues to use
-- notify-send and never receives a duplicate Steam toast.
function State:show_gamepad_toast(event)
  if not self:is_gamepad_ui() then return false end
  local expr = injector.gamepad_toast_expr(event)
  for _, conn in pairs(self.conns) do
    if conn.sock and conn.title == "SharedJSContext" then
      send_cmd(conn.sock, conn.session, "Runtime.evaluate",
        { expression = expr, returnByValue = true })
      return true
    end
  end
  return false
end

-- Open/close the Lumen overlay in every connected context that has it. The menu
-- exposes window.__lumenOpenOverlay/__lumenCloseOverlay; contexts without it
-- (none currently) no-op via the && guard. Broadcasting avoids having to detect
-- which view is active — only the visible view's overlay is seen.
-- Relay a SteamClient.Apps.SetAppLaunchOptions call into SharedJSContext (the
-- only context with SteamClient). Fire-and-forget: returns true if we have a
-- SharedJSContext control conn to run it on. `options` is JSON-encoded into a JS
-- string literal so quotes/percent signs survive.
function State:set_launch_options(appid, options)
  -- Set the (already-merged) launch options. The merge with the user's existing
  -- options is done in the plugin backend (it reads the reliable source,
  -- localconfig.vdf, and uses fix_overlays.merge_launch_options); here we just
  -- write. SteamClient lives only in SharedJSContext. Fire-and-forget.
  local expr = "(function(){try{if(window.SteamClient&&SteamClient.Apps&&"
    .. "typeof SteamClient.Apps.SetAppLaunchOptions==='function'){"
    .. "SteamClient.Apps.SetAppLaunchOptions(" .. tostring(tonumber(appid) or 0)
    .. "," .. json.encode(options) .. ");return true;}return false;}catch(e){return false;}})()"
  for _, conn in pairs(self.conns) do
    if conn.sock and conn.title == "SharedJSContext" then
      send_cmd(conn.sock, conn.session, "Runtime.evaluate",
        { expression = expr, returnByValue = true })
      return true
    end
  end
  return false
end

-- A queued automatic fix must not race Steam's post-install action or a Play
-- click. This query runs only while a ready job exists and is bounded tightly;
-- the normal no-job loop never opens an extra CDP connection.
function State:is_app_busy(appid)
  appid = tonumber(appid)
  if not appid or appid <= 0 then return false end
  local shared = self:_shared_ws()
  if not shared then return false end
  local expr = "(async function(){try{if(!window.SteamClient||!SteamClient.Apps||"
    .. "typeof SteamClient.Apps.GetActiveGameActions!=='function')return false;"
    .. "var actions=await SteamClient.Apps.GetActiveGameActions();"
    .. "if(!Array.isArray(actions))return false;var want='" .. tostring(math.floor(appid)) .. "';"
    .. "return actions.some(function(a){if(!a)return false;var raw=a.gameid!=null?a.gameid:"
    .. "(a.gameID!=null?a.gameID:a.appid);var text=String(raw==null?'':raw);"
    .. "if(text===want)return true;try{return String(BigInt(text)&0xffffffn)===want;}"
    .. "catch(_){return false;}});}catch(_){return false;}})()"
  local port = verified_cef_port()
  if not port then return false end
  return cdpreq.evaluate(port, shared, expr, 0.75) == true
end

-- Keep the SharedJS RunGame guard synchronized with only the AppIDs whose
-- automatic work may need cancellation. SteamClient.Apps.RunGame exists in
-- SharedJSContext (not the visible shell). Pre-write work never delays Play;
-- live writes replay the exact call after rollback, with a short fail-open
-- deadline so a broken worker cannot hold Steam's launch path.
function State:update_auto_fix_guard(jobs)
  jobs = type(jobs) == "table" and jobs or {}
  local expr = "window.__lumenUpdateAutoFixGuard&&window.__lumenUpdateAutoFixGuard("
    .. json.encode(jobs) .. ")"
  for _, conn in pairs(self.conns) do
    if conn.sock and conn.title == "SharedJSContext" then
      send_cmd(conn.sock, conn.session, "Runtime.evaluate",
        { expression = expr, returnByValue = true })
      return true
    end
  end
  return false
end

-- The compact progress UI lives in the Lumen menu bundle (desktop shell plus
-- Store/Community overlay copies). SharedJS owns the launch guard but has no
-- visible UI, so avoid sending it the once-per-second progress repaint.
function State:update_auto_fix_ui(jobs)
  jobs = type(jobs) == "table" and jobs or {}
  local expr = "window.__lumenUpdateAutoFixUI&&window.__lumenUpdateAutoFixUI({jobs:"
    .. json.encode(jobs) .. "})"
  local sent = false
  for _, conn in pairs(self.conns) do
    local url = tostring(conn.url or "")
    local menu_context = injector.is_menu_shell_title(conn.title)
      or url:find("store.steampowered.com", 1, true)
      or url:find("steamcommunity.com", 1, true)
    if conn.sock and menu_context then
      send_cmd(conn.sock, conn.session, "Runtime.evaluate",
        { expression = expr, returnByValue = true })
      sent = true
    end
  end
  return sent
end

-- Relay a steam://validate/<appid> into SharedJSContext (the only context with
-- SteamClient) to verify a game's local files. Fire-and-forget: returns true if
-- we have a SharedJSContext control conn to run it on.
function State:validate_app(appid)
  local expr = injector.validate_app_expr(appid)
  for _, conn in pairs(self.conns) do
    if conn.sock and conn.title == "SharedJSContext" then
      send_cmd(conn.sock, conn.session, "Runtime.evaluate",
        { expression = expr, returnByValue = true })
      return true
    end
  end
  return false
end

-- Relay a steam://uninstall/<appid> into SharedJSContext to open Steam's own
-- uninstall flow. Fire-and-forget: returns true if we have a SharedJSContext
-- control conn to run it on.
function State:uninstall_app(appid)
  local expr = injector.uninstall_app_expr(appid)
  for _, conn in pairs(self.conns) do
    if conn.sock and conn.title == "SharedJSContext" then
      send_cmd(conn.sock, conn.session, "Runtime.evaluate",
        { expression = expr, returnByValue = true })
      return true
    end
  end
  return false
end
-- Relay steam://nav/games/details/<appid> into SharedJSContext to open a game's
-- library page. Fire-and-forget: returns true if a SharedJSContext conn exists.
function State:open_library_app(appid)
  local expr = injector.open_library_app_expr(appid)
  for _, conn in pairs(self.conns) do
    if conn.sock and conn.title == "SharedJSContext" then
      send_cmd(conn.sock, conn.session, "Runtime.evaluate",
        { expression = expr, returnByValue = true })
      return true
    end
  end
  return false
end
-- ── in-client (Discord) sign-in ────────────────────────────────────────────
-- See steamoauth.lua for why a web view has to be borrowed and why the cookie
-- can be read from any target. These run bounded blocking CDP requests (cdpreq)
-- because they need command RESULTS, which the fire-and-forget connections above
-- cannot deliver.

function State:_shared_ws()
  for _, conn in pairs(self.conns) do
    if conn.sock and conn.title == "SharedJSContext" then return conn.ws_url end
  end
  local targets = list_all_targets()
  local shared = targets and cdp.find_shared_js_context(targets)
  return shared and shared.webSocketDebuggerUrl or nil
end

-- Open an OAuth URL in Steam's own browser window. Returns true, or false plus a
-- machine-readable reason the panel turns into copy.
function State:_open_internal_oauth(url, label)
  local port = verified_cef_port()
  if not port then return false, "no_shell" end
  local targets = list_all_targets()
  -- Whether this client can host the sign-in at all is decided BEFORE clicking,
  -- so Big Picture never flips to a blank external-browser view.
  local supported, reason = steamoauth.supported(targets,
    injector.targets_have_gamepad_ui(targets))
  if not supported then return false, reason end
  local shared = self:_shared_ws()
  if not shared then return false, "no_shell" end

  local launcher = steamoauth.pick_launcher(targets)
  local restore_url = nil

  if not launcher then
    -- No live store/community view: borrow one in the background. Big Picture
    -- shells have no MainWindowBrowserManager, and there this cannot work.
    if cdpreq.evaluate(port, shared, steamoauth.available_expr()) ~= true then
      return false, "unsupported"
    end
    restore_url = cdpreq.evaluate(port, shared, steamoauth.read_browser_url_expr())
    if type(restore_url) ~= "string" or restore_url == "" then restore_url = nil end
    if cdpreq.evaluate(port, shared,
        steamoauth.load_background_expr(steamoauth.LAUNCHER_URL)) ~= true then
      return false, "unsupported"
    end
    for _ = 1, 25 do
      socket.sleep(0.2)
      launcher = steamoauth.pick_launcher(list_all_targets())
      if launcher then break end
    end
    if not launcher then return false, "no_launcher" end
    -- The view is loading; the anchor needs a document body to click in.
    socket.sleep(0.4)
  end

  -- userGesture: CEF's popup blocker drops a gesture-less target=_blank click
  -- WITHOUT reporting failure, so the flag is what makes the window appear.
  local clicked = cdpreq.evaluate(port, launcher.webSocketDebuggerUrl,
    steamoauth.open_link_expr(url), nil, true)

  -- Put the borrowed view back on its previous page either way, so the user's
  -- Store tab is where they left it.
  if restore_url then
    cdpreq.evaluate(port, shared, steamoauth.load_background_expr(restore_url))
  end
  if clicked ~= true then return false, "click_failed" end
  log(tostring(label or "oauth") .. ": sign-in window opened")
  return true
end

function State:lua_tools_login_open(url)
  url = luatoolslogin.safe_auth_url(url)
  if not url then return false, "invalid_url" end
  return self:_open_internal_oauth(url, "lua.tools")
end

function State:lua_tools_login_close()
  local port = verified_cef_port()
  if not port then return 0 end
  local closed = 0
  for _, target in ipairs(luatoolslogin.login_windows(list_all_targets())) do
    if cdpreq.request(port, target.webSocketDebuggerUrl, "Page.close", {}) then
      closed = closed + 1
    end
  end
  return closed
end

function State:clear_ryuu_browser_session()
  local shared = self:_shared_ws()
  if not shared then return 0, 0 end
  local port = verified_cef_port()
  if not port then return 0, 0 end
  local cookie_result = cdpreq.request(port, shared, "Network.getCookies",
    { urls = ryuulogin.COOKIE_URLS })
  local deleted = 0
  for _, params in ipairs(ryuulogin.cookie_deletions(cookie_result)) do
    if cdpreq.request(port, shared, "Network.deleteCookies", params) then
      deleted = deleted + 1
    end
  end
  local cleared = 0
  for _, origin in ipairs(ryuulogin.storage_origins()) do
    if cdpreq.request(port, shared, "Storage.clearDataForOrigin", {
        origin = origin, storageTypes = "all",
      }) then
      cleared = cleared + 1
    end
  end
  return deleted, cleared
end

function State:ryuu_login_open()
  local url = ryuulogin.safe_auth_url(ryuulogin.LOGIN_URL)
  if not url then return false, "invalid_url" end
  self:clear_ryuu_browser_session()
  self._ryuu_last_checked_cookie = nil
  return self:_open_internal_oauth(url, "ryuu")
end

function State:ryuu_login_close()
  self._ryuu_last_checked_cookie = nil
  local port = verified_cef_port()
  local closed = 0
  if port then
    for _, target in ipairs(ryuulogin.login_windows(list_all_targets())) do
      if cdpreq.request(port, target.webSocketDebuggerUrl, "Page.close", {}) then
        closed = closed + 1
      end
    end
  end
  self:clear_ryuu_browser_session()
  return closed
end

function State:ryuu_login_poll(registry)
  local shared = self:_shared_ws()
  if not shared then return { ok = false, status = "error", error = "no_shell" } end
  local port = verified_cef_port()
  if not port then return { ok = false, status = "error", error = "no_shell" } end
  local cookie_result = cdpreq.request(port, shared, "Network.getCookies",
    { urls = ryuulogin.COOKIE_URLS })
  local session_cookie = ryuulogin.extract_session_cookie(cookie_result)
  if not session_cookie then
    return { ok = true, status = "waiting" }
  end
  local landed = ryuulogin.has_landed_on_home(list_all_targets())
  if session_cookie == self._ryuu_last_checked_cookie and not landed then
    return { ok = true, status = "waiting" }
  end
  -- Hand the HttpOnly session cookie straight to the plugin backend in Lua so
  -- the raw cookie never enters Steam's UI JavaScript heap.
  local raw = injector.dispatch_method(registry, "AdoptRyuuSession", { session = session_cookie })
  local ok_dec, decoded = pcall(json.decode, raw)
  if ok_dec and type(decoded) == "table" and decoded.success == true and decoded.configured == true then
    self:ryuu_login_close()
    return {
      ok = true,
      status = "done",
      configured = true,
      account = decoded.account,
      quota = decoded.quota,
    }
  end
  self._ryuu_last_checked_cookie = session_cookie
  return { ok = true, status = "waiting" }
end

-- Remove Discord state from Steam's CEF only. Cookies are enumerated first and
-- deleted one by one for exact Discord domains; origin storage is cleared from
-- a fixed allowlist. Steam, lua.tools and unrelated browser state are
-- never part of either request.
function State:clear_discord_session()
  local shared = self:_shared_ws()
  if not shared then return 0, 0 end
  local port = verified_cef_port()
  if not port then return 0, 0 end
  local origins = luatoolslogin.discord_storage_origins()
  local urls = {}
  for _, origin in ipairs(origins) do urls[#urls + 1] = origin .. "/" end
  local cookie_result = cdpreq.request(port, shared, "Network.getCookies", { urls = urls })
  local deleted = 0
  for _, params in ipairs(luatoolslogin.discord_cookie_deletions(cookie_result)) do
    if cdpreq.request(port, shared, "Network.deleteCookies", params) then
      deleted = deleted + 1
    end
  end
  local cleared = 0
  for _, origin in ipairs(origins) do
    if cdpreq.request(port, shared, "Storage.clearDataForOrigin", {
        origin = origin, storageTypes = "all",
      }) then
      cleared = cleared + 1
    end
  end
  return deleted, cleared
end

-- Relay an external-URL open into SharedJSContext so Steam raises the browser
-- (see open_external_url_expr). Fire-and-forget: true if a SharedJSContext conn
-- exists to run it on.
function State:open_external_url(url)
  local expr = injector.open_external_url_expr(url)
  for _, conn in pairs(self.conns) do
    if conn.sock and conn.title == "SharedJSContext" then
      send_cmd(conn.sock, conn.session, "Runtime.evaluate",
        { expression = expr, returnByValue = true })
      return true
    end
  end
  return false
end

-- Reload only Steam's JavaScript/UI contexts. Theme changes use this instead
-- of restarting the Steam client, so downloads and running games are untouched.
function State:restart_js_context()
  local expr = "(function(){try{if(window.SteamClient&&SteamClient.Browser&&" ..
    "typeof SteamClient.Browser.RestartJSContext==='function'){" ..
    "SteamClient.Browser.RestartJSContext();return true;}return false;}catch(e){return false;}})()"
  for _, conn in pairs(self.conns) do
    if conn.sock and conn.title == "SharedJSContext" then
      send_cmd(conn.sock, conn.session, "Runtime.evaluate",
        { expression=expr, returnByValue=true })
      return true
    end
  end
  return false
end
-- Evaluate `expr` on the surface actually composited on top. A fresh target
-- list finds Store/Community candidates, then fire_visible_webview verifies
-- document visibility and performs the call atomically. Hidden stale targets
-- are ignored; only when all candidates are hidden do we use the shell.
-- Shared by every menu modal so sibling relays cannot regress independently.
function State:_fire_on_top(expr, deps)
  deps = deps or {}
  local get_targets = deps.list_targets or list_all_targets
  local get_port = deps.get_port or verified_cef_port
  local evaluate = deps.evaluate or cdpreq.evaluate
  local function fire(conn)
    if conn and conn.sock then
      send_cmd(conn.sock, conn.session, "Runtime.evaluate",
        { expression = expr, returnByValue = true })
      return true
    end
    return false
  end

  local targets, target_err = get_targets()
  if not targets then
    log("top-surface lookup failed: " .. tostring(target_err))
    return false, "lookup_failed"
  end

  local port = get_port()
  if not port then return false, "no_port" end

  -- Authoritatively check the main window's active route via SharedJSContext.
  -- Background Store/Community webviews in Steam CEF often keep reporting
  -- visibilityState === 'visible' even while the user is on a React route
  -- (e.g. /library/..., /downloads, /console, /media).
  local shared_ws
  for _, conn in pairs(self.conns) do
    if conn.sock and conn.title == "SharedJSContext" then
      shared_ws = conn.ws_url
      break
    end
  end
  local route = deps.route
  if route == nil then
    route = injector.query_main_window_route(targets, port, evaluate, shared_ws)
  end

  local function fire_shell()
    if self:is_gamepad_ui() then return false, nil end
    local shell_fired = false
    for _, conn in pairs(self.conns) do
      if conn.sock and injector.is_menu_shell_target(conn.title, conn.url) then
        shell_fired = fire(conn) or shell_fired
      end
    end
    return shell_fired, shell_fired and "shell" or nil
  end

  if type(route) == "table" and route.is_browser == false then
    self:_sync_shell_webview_flag(false)
    return fire_shell()
  end

  local fired, uncertain = injector.fire_visible_webview(
    targets, port, expr, evaluate, route)
  if fired then return true, "webview" end
  if uncertain then
    log("top-surface relay deferred: " .. uncertain)
    return false, "uncertain"
  end

  -- Also verify any connected browser_target not covered by menu_webview_url
  -- (e.g. Steam's data:text/html browser tracking view). Live atomic probing
  -- prevents stale visible_views from hijacking clicks onto a hidden view.
  local wrapped = build_visible_webview_expr(expr)
  if wrapped then
    for ws_url, conn in pairs(self.conns) do
      if conn.sock and conn.browser_target and not menu_webview_url(conn.url) then
        local ok, status = pcall(evaluate, port, conn.ws_url or ws_url, wrapped, 0.25)
        if ok and status == "fired" then
          self:set_view_visibility(conn.ws_url or ws_url, true)
          return true, "webview"
        elseif ok and status == "hidden" then
          self:set_view_visibility(conn.ws_url or ws_url, false)
        end
      end
    end
  end

  -- Every Store/Community/browser target reported hidden (or on /browser/...
  -- no matching webview accepted the overlay): fall back to the Steam shell.
  return fire_shell()
end

function State:has_visible_webview()
  return next(self.visible_views) ~= nil
end

function State:_sync_shell_webview_flag(force_value)
  if self:is_gamepad_ui() then return end
  local visible = force_value
  if visible == nil then visible = self:has_visible_webview() end
  local expr = "window.__lumenWebviewVisible=" .. (visible and "true" or "false")
  for _, conn in pairs(self.conns) do
    if conn.sock and injector.is_menu_shell_target(conn.title, conn.url) then
      send_cmd(conn.sock, conn.session, "Runtime.evaluate",
        { expression = expr, returnByValue = true })
    end
  end
end

function State:_close_shell_overlay()
  if self:is_gamepad_ui() then return end
  local expr = "window.__lumenCloseOverlay&&window.__lumenCloseOverlay()"
  for _, conn in pairs(self.conns) do
    if conn.sock and injector.is_menu_shell_target(conn.title, conn.url) then
      send_cmd(conn.sock, conn.session, "Runtime.evaluate",
        { expression = expr, returnByValue = true })
    end
  end
end

function State:invalidate_luatools_settings_cache(exclude_conn)
  local expr = "try{if(window.__LuaToolsSettings){window.__LuaToolsSettings.schema=null;"
    .. "if(window.__LuaToolsSettings.values&&window.__LuaToolsSettings.values.general){"
    .. "delete window.__LuaToolsSettings.values.general.hubcapApiKey;}}}catch(e){}"
  for _, conn in pairs(self.conns) do
    if conn and conn ~= exclude_conn and conn.sock then
      send_cmd(conn.sock, conn.session, "Runtime.evaluate",
        { expression = expr, returnByValue = true })
    end
  end
end

function State:broadcast_overlay(open, opts)
  local expr = open
    and "window.__lumenOpenOverlay&&window.__lumenOpenOverlay()"
    or "window.__lumenCloseOverlay&&window.__lumenCloseOverlay()"
  if not open then
    -- Close goes to EVERY context so nothing is left open behind a hidden view.
    for _, conn in pairs(self.conns) do
      if conn and conn.sock then
        send_cmd(conn.sock, conn.session, "Runtime.evaluate",
          { expression = expr, returnByValue = true })
      end
    end
    return
  end
  local fired, reason = self:_fire_on_top(expr)
  if fired then
    if reason == "webview" and opts and opts.optimistic_shell then
      -- Shell opened optimistically while a webview visibility update was in
      -- flight: close the shell copy and mark webview visible so the next click
      -- waits for the webview directly.
      self:_close_shell_overlay()
      self:_sync_shell_webview_flag(true)
    end
    return
  end
  if reason == "uncertain" then return end
  -- Fallback when live target lookup is temporarily unavailable: only trust
  -- browser targets that have actually injected the menu bundle.
  local opened = false
  for ws_url, visible in pairs(self.visible_views) do
    local conn = visible and self.conns[ws_url] or nil
    if conn and conn.sock and conn.browser_target and conn.injected then
      send_cmd(conn.sock, conn.session, "Runtime.evaluate",
        { expression = expr, returnByValue = true })
      opened = true
    end
  end
  if opened and opts and opts.optimistic_shell then
    self:_close_shell_overlay()
  end
  if not opened then self:_open_shell_overlay() end
end

function State:set_view_visibility(ws_url, visible, sync_shell)
  local had = next(self.visible_views) ~= nil
  if visible then self.visible_views[ws_url] = true
  else self.visible_views[ws_url] = nil end
  local has = next(self.visible_views) ~= nil
  if sync_shell and had ~= has then
    self:_sync_shell_webview_flag(has)
  end
end

function State:_open_shell_overlay()
  if self:is_gamepad_ui() then return end
  local expr = "window.__lumenOpenOverlay&&window.__lumenOpenOverlay()"
  for _, conn in pairs(self.conns) do
    if conn.sock and injector.is_menu_shell_target(conn.title, conn.url) then
      send_cmd(conn.sock, conn.session, "Runtime.evaluate",
        {expression=expr,returnByValue=true})
      return
    end
  end
end

-- Show the "slsteam-moon not loaded" warning in whichever view is on top, so it
-- renders in front of the store/community web view when one is composited above
-- the shell (otherwise it would be hidden behind it — the store-in-front bug).
function State:broadcast_sls_warn()
  self:_fire_on_top("window.__lumenShowSlsWarn&&window.__lumenShowSlsWarn()")
end

-- Show the post-update changelog modal in whichever view is on top, mirroring
-- broadcast_sls_warn so it renders above Store/Community web views too.
function State:broadcast_changelog()
  return self:_fire_on_top("window.__lumenShowChangelog&&window.__lumenShowChangelog()")
end

-- tick(): connect to new targets, drain existing ones, drop closed ones.
function State:tick()
  self:_sync_browser_gateway()
  if self.browser_conn and self.browser_conn.sock then
    if not self.browser_conn:drain() then
      log("browser theme gateway closed (will re-attach)")
      self.browser_conn:close(false)
      self.browser_conn = nil
    end
  end
  self:_discover()
  for url, conn in pairs(self.conns) do
    if conn.sock then
      local alive = conn:drain()
      if not alive then
        log("closed: " .. conn.title .. " (will re-attach)")
        conn:close()
        self.conns[url] = nil
      end
    end
  end
  if self.theme_reload_cleared then
    self.theme_reload_cleared = nil
    self.next_attempt = 0
    self:_discover()
  end
end

injector._new_conn = conn_new

return injector
