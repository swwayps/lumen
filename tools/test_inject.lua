-- Run: lua5.4 tools/test_inject.lua
-- Regression: the LuaTools webkit frontend must be injected ONLY into web-view
-- targets (store/community), NEVER into SharedJSContext (the main Steam client
-- shell). Injecting the webkit script into SharedJSContext breaks the native
-- top menubar (Steam/View/Friends/Games/Help), because that script monkey-
-- patches history.pushState, attaches a document.body MutationObserver, and
-- runs periodic DOM scans that the React shell never expects. Millennium only
-- ever loaded luatools.js into WebKit (web view) contexts via add_browser_js.
package.path = "lua/?.lua;" .. package.path
local cdp = require("cdp")
local injector = require("injector")

local function assert_true(c, m) if not c then error("FAIL: " .. (m or "")) end end

do
  local f = assert(io.open("lua/boot.lua", "r"))
  local source = f:read("*a")
  f:close()
  assert_true(source:find("refresh_parental_unlock", 1, true),
    "boot can refresh the parental gateway state in memory")
  assert_true(source:find("on_steam_returned", 1, true),
    "parental state is refreshed once when Steam returns")
  assert_true(source:find('require("themeengine")', 1, true),
    "boot wires in the theme engine")
  assert_true(source:find('require("themepreload")', 1, true),
    "boot wires in the theme preloader")
  local offers_pos = source:find(
    'path_prefix = "/marketingmessages/list"', 1, true)
  local store_pos = source:find(
    '{ host = "store.steampowered.com" },', 1, true)
  assert_true(offers_pos and store_pos and offers_pos < store_pos
      and source:find("__lumenOffersUnlock", 1, true)
      and source:find('data-featuretarget="store-menu-v7"', 1, true),
    "authenticated offers use an isolated channel before the LuaTools webview channel")
  -- The dispatch registry must be exactly the allowlist. A "safety net" that
  -- also exposed every PascalCase global turned each new backend helper into a
  -- callable endpoint by accident; it must stay removed.
  assert_true(not source:find('k:match("^%u")', 1, true),
    "no PascalCase auto-export of backend globals")
  assert_true(not source:find("extra endpoint exposed", 1, true),
    "no out-of-allowlist endpoint exposure path")
  -- Channels that host network-fetched documents are marked, so the injector can
  -- treat them as a lower trust level than the client's own contexts.
  assert_true(source:find("remote = true", 1, true),
    "web-view channels are marked as remote content")
  -- Gamepad UI keeps only the store webview (origin-matched). The title-matched
  -- shell channel stays desktop-only: the menu has no menubar to anchor to.
  assert_true(source:find('titles = { ["Steam"] = true }, empty_title_urls = { "browserType=4" }', 1, true)
      and source:find("desktop_only = true", 1, true)
      and source:find("build_menu_assets(true, theme_key)", 1, true),
    "the menu bundle channel matches only the desktop shell (Steam title / empty-title browserType=4)")
  assert_true(not source:find('["Steam Big Picture Mode"] = true', 1, true),
    "no channel routes the Big Picture surface to an asset bundle")
end

do
  local f = assert(io.open("lua/injector.lua", "r"))
  local source = f:read("*a")
  f:close()
  local connect_failure = source:match(
    "if not c:connect%(CEF_HOST, port%) then([%s%S]-)return nil end")
  assert_true(connect_failure
      and connect_failure:find("peerauth.invalidate(g_peer_cache)", 1, true),
    "a failed CEF HTTP connection invalidates the peer verdict immediately")
end

-- The injected polyfill is built per connection (it carries that connection's
-- binding token), so boot must not pre-render it into the asset bundles.
do
  local f = assert(io.open("lua/boot.lua", "r"))
  local source = f:read("*a")
  f:close()
  assert_true(not source:find("polyfill.build(", 1, true),
    "boot does not pre-render the polyfill")
  assert_true(source:find("polyfill = true", 1, true),
    "boot asks the injector to emit the polyfill")
end

-- Every path that opens a socket to the CEF endpoint must go through the peer
-- check first, and the binding dispatch must go through the token check. These
-- are the two gates that keep a local port squatter and a foreign execution
-- context out of the backend registry.
do
  local f = assert(io.open("lua/injector.lua", "r"))
  local source = f:read("*a")
  f:close()
  assert_true(source:find('require("peerauth")', 1, true),
    "injector uses the peer authenticator")
  assert_true(source:find("verified_cef_port()", 1, true),
    "injector resolves a verified port")
  -- No socket connect may take a raw, unverified port.
  assert_true(not source:find("connect(CEF_HOST, cef_port())", 1, true),
    "no connect on an unverified port")
  assert_true(source:find("polyfill.parse_request(payload_str, self.token)", 1, true),
    "binding payloads are validated against the connection token")
  assert_true(not source:find("Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==", 1, true),
    "no fixed WebSocket key")
  assert_true(source:find("wsframe.handshake_ok(resp, key)", 1, true),
    "handshake response is verified against the key we sent")
  assert_true(not source:find('resp:find("101", 1, true)', 1, true),
    "no substring match for the 101 status")
end

do
  local f = assert(io.open("lua/loop.lua", "r"))
  local source = f:read("*a")
  f:close()
  assert_true(source:find("steam_returned", 1, true)
      and source:find("opts.on_steam_returned", 1, true),
    "loop forwards the one-shot Steam return event")
  local lifecycle_pos =
    source:find("local should_exit, steam_returned", 1, true)
  local injector_pos = source:find("inj:tick()", 1, true)
  assert_true(lifecycle_pos and injector_pos and lifecycle_pos < injector_pos,
    "Steam return refresh runs before injector gateway synchronization")
  assert_true(source:find("inj:poll_timeout()", 1, true),
    "loop takes its blocking timeout from the injector's cadence")
end
do
  local file = assert(io.open("lua/boot.lua", "r"))
  local source = file:read("*a"); file:close()
  assert_true(source:find("delete window.__lumenThemePaletteSeed", 1, true),
    "disabling themes clears the cross-context palette seed")
  assert_true(source:find('os.getenv("LUMEN_THEME_PRELOAD_ONLY") == "1"', 1, true)
      and source:find('early_preload.stage(early_runtime)', 1, true)
      and source:find('early_preload.sync(nil)', 1, true)
      and source:find("os.exit(early_runtime and 10 or 0)", 1, true),
    "preflight cleans the verified index and stages helpers outside SteamUI")
  assert_true(source:find('os.getenv("LUMEN_THEME_PRELOAD_ACTIVE") == "1"', 1, true),
    "CDP is skipped only when the launcher also enabled Steam's loose-file override")
  assert_true(source:find('local themepreload = require("themepreload")', 1, true)
      and source:find("themepreload.stage(runtime)", 1, true)
      and source:find("if preload_ok and clean_previous then", 1, true),
    "boot stages initial helpers and commits only during an in-session reload")
  assert_true(source:find("if not preloaded then", 1, true)
      and source:find("js={runtime.popup_guard_hook},", 1, true)
      and source:find("deferred_js={runtime.popup_hook}", 1, true),
    "CDP retains an ordered fallback only when the file preloader is unavailable")
  assert_true(source:find("login_browser_gateway=true", 1, true)
      and source:find("login_guard_source=runtime.popup_guard_hook", 1, true)
      and source:find("login_theme_source=runtime.popup_hook", 1, true),
    "cold boot exposes both ordered hooks to the manual browser observer")
  assert_true(source:find("js={runtime.popup_hook}", 1, true),
    "normal SharedJSContext routing installs the complete popup theme hook")
end

-- A cold-boot theme hook must reach SharedJSContext before Steam creates its
-- first popup, without enabling the heavier Page/binding/ready-probe machinery
-- that previously stalled or blanked startup. Once the shell is ready the
-- connection is replaced by the normal full channel.
do
  assert_true(type(injector.connection_plan) == "function",
    "injector exposes the connection plan used by CDP connections")
  local early = injector.connection_plan(true)
  assert_true(early.runtime == true and early.inject_immediately == true
      and early.reinject_immediately == true,
    "early connection evaluates its hook immediately, including after recreation")
  assert_true(not early.page and not early.binding and not early.ready_probe
      and not early.visibility_probe and not early.fetch,
    "early connection does not activate heavyweight boot-time CDP domains")
  local full = injector.connection_plan(false)
  assert_true(full.runtime and full.page and full.binding and full.ready_probe,
    "normal connection retains the complete injector setup")
  local themed_full = injector.connection_plan(false, true)
  assert_true(themed_full.bypass_csp == true,
    "a themed connection enables CSP bypass before loading theme JavaScript")
  assert_true(not injector.connection_plan(false, false).bypass_csp,
    "an ordinary connection does not weaken CSP")
  assert_true(type(injector.discovery_retry_delay) == "function"
      and injector.discovery_retry_delay(false, 15) <= 0.25,
    "cold boot polls fast enough to observe SharedJSContext before first paint")
end

-- Changing account restarts steamwebhelper: the SharedJSContext websocket gets
-- a new identity, then the login popup is created roughly one second later.
-- A manager that stays latched in full/UI-ready mode misses that pre-paint
-- window and applies the theme several seconds after the default UI is shown.
-- A new SharedJSContext generation must therefore return discovery to the
-- lightweight early-hook phase and discard connections from the dead helper.
do
  local state = injector.new({channels={}, registry={}})
  local stale_closed = false
  state.ui_ready = true
  state.shared_ws_url = "ws://localhost:8080/devtools/page/OLD"
  state.early_grace_deadline = 99
  state.theme_reload_pending = true
  state.theme_reload_deadline = 99
  state.conns[state.shared_ws_url] = { close=function() stale_closed=true end }
  assert_true(type(state.observe_shared_generation) == "function",
    "injector state exposes SharedJSContext generation tracking")
  local changed = state:observe_shared_generation({{
    title="SharedJSContext",
    webSocketDebuggerUrl="ws://localhost:9090/devtools/page/NEW",
  }})
  assert_true(changed == true, "a replaced SharedJSContext is a new bootstrap generation")
  assert_true(state.ui_ready == false,
    "new SharedJSContext returns discovery to the early-hook phase")
  assert_true(stale_closed and next(state.conns) == nil,
    "connections owned by the dead webhelper generation are discarded")
  assert_true(state.early_grace_deadline == nil and state.theme_reload_pending == nil,
    "old generation timing gates cannot delay the new early hook")
end

-- Recovery overrides must be consumed only after Steam's main shell is ready.
-- The injector owns that readiness signal, so it invokes the callback once
-- when the state transitions from cold boot to the full channel set.
do
  local calls = 0
  local state = injector.new({channels={}, on_ui_ready=function() calls = calls + 1 end})
  assert_true(state:_mark_ui_ready() == true and calls == 1,
    "UI-ready transition invokes its callback")
  assert_true(state:_mark_ui_ready() == false and calls == 1,
    "UI-ready callback is not repeated within one generation")
end

-- Steam replaces the renderer context of pre-created popup targets during
-- boot. Every target-scoped CDP domain required by theme delivery must be
-- restored before links are injected into that new context; otherwise the
-- virtual stylesheet requests fail until Lumen itself is restarted.
do
  assert_true(type(injector.recreation_plan) == "function",
    "injector exposes its renderer-recreation plan")
  local themed = injector.recreation_plan(false, true, true)
  assert_true(themed.page and themed.fetch and themed.binding and themed.ready_probe
      and themed.bypass_csp,
    "themed renderer recreation restores CSP/Fetch before reinjection")
  local ordinary = injector.recreation_plan(false, false)
  assert_true(ordinary.page and not ordinary.fetch and ordinary.binding,
    "ordinary renderer recreation avoids an unnecessary Fetch domain")
  local early = injector.recreation_plan(true, true)
  assert_true(early.reinject_immediately and not early.fetch and not early.binding,
    "early popup hook remains lightweight during recreation")
end

do
  local expr = injector.theme_transition_expr()
  assert_true(expr:find("lumen%-theme%-transition") ~= nil,
    "theme reload transition has a stable cleanup id")
  assert_true(expr:find("8s", 1, true) ~= nil and expr:find("@keyframes", 1, true) ~= nil,
    "theme reload transition has a fail-safe timeout")
end

-- Theme delivery must be installed on the browser-level CDP endpoint before
-- Steam creates any renderer target. This is what makes virtual font/image
-- requests available to login popups and lets the SharedJSContext hook enter
-- the document before the first themed window can paint. With no active theme
-- there is no gateway config (and therefore no browser Fetch overhead).
do
  local provider = function() return "asset", "font/woff2" end
  local themed = {{all=true, compose=true, assets={
    browser_gateway=true,
    virtual_provider=provider,
    document_bootstrap_url="https://lumen-theme.local/T/V/__lumen_bootstrap.js",
    document_bootstrap_source="/* popup hook */",
  }}}
  assert_true(type(injector.theme_gateway_config) == "function",
    "injector exposes browser theme-gateway selection")
  local gateway = injector.theme_gateway_config(themed)
  assert_true(gateway and gateway.virtual_provider == provider,
    "active theme exposes its virtual provider to the browser gateway")
  assert_true(gateway.bypass_csp == false,
    "theme JavaScript CSP bypass is opt-in in the channel assets")
  assert_true(type(gateway.document_bootstrap_source) == "string"
      and gateway.document_bootstrap_source:find("popup hook", 1, true),
    "active theme exposes its pre-document bootstrap source")
  assert_true(injector.theme_gateway_config({{assets={js={"ordinary"}}}}) == nil,
    "ordinary Lumen channels do not activate browser Fetch")
  assert_true(injector.theme_gateway_config({{assets={
      virtual_provider=provider,
      document_bootstrap_source="hook",
    }}}) == nil,
    "theme assets do not activate experimental browser auto-attach without opt-in")

  local login_channels = {{assets={
    login_browser_gateway=true,
    login_guard_source="/* tiny guard */",
    login_theme_source="/* compiled popup theme */",
  }}}
  local login_gateway = injector.login_theme_gateway(login_channels, false)
  assert_true(login_gateway and login_gateway.login_only == true
      and login_gateway.login_guard_source:find("tiny guard", 1, true)
      and login_gateway.login_theme_source:find("compiled popup theme", 1, true),
    "pre-login observer exposes an ordered guard and compiled theme")
  assert_true(injector.login_theme_gateway(login_channels, true) == nil,
    "pre-login observer is removed after Steam's main UI is ready")
  assert_true(injector.login_theme_gateway({{assets={js={"ordinary"}}}}, false) == nil,
    "ordinary Lumen channels never allocate the pre-login observer")

  assert_true(type(injector.browser_fetch_patterns) == "function",
    "injector exposes browser Fetch patterns")
  local patterns = injector.browser_fetch_patterns(gateway)
  assert_true(#patterns == 1, "each renderer installs only the virtual-file Fetch pattern")
  assert_true(patterns[1].urlPattern == "https://lumen-theme.local/*"
      and patterns[1].requestStage == "Request",
    "virtual theme files are fulfilled before network access")
  assert_true(type(injector.browser_auto_attach_params) == "function",
    "injector exposes the renderer startup gate")
  local attach = injector.browser_auto_attach_params(true)
  assert_true(attach.autoAttach == true and attach.flatten == true
      and attach.waitForDebuggerOnStart == false,
    "Steam CEF targets are observed without its unreliable debugger startup pause")
  local detach = injector.browser_auto_attach_params(false)
  assert_true(detach.autoAttach == false and detach.waitForDebuggerOnStart == false,
    "disabling themes removes the renderer startup gate")
  assert_true(type(injector.document_bootstrap_params) == "function",
    "injector exposes pre-document hook registration")
  local prepared = injector.document_bootstrap_params("new-theme", false)
  assert_true(prepared.source == "new-theme" and prepared.runImmediately == nil,
    "a theme switch registers the new hook without applying it to the old context")
  local recovery = injector.document_bootstrap_params("active-theme", true)
  assert_true(recovery.runImmediately == true,
    "attaching to an already-running Steam context can recover its active theme")
  assert_true(type(injector.renderer_startup_plan) == "function",
    "injector exposes paused-renderer command ordering")
  local fresh = injector.renderer_startup_plan(true)
  assert_true(fresh.resume_after_queue == true and fresh.wait_for_setup_results == false,
    "a debugger-paused renderer resumes after setup is queued, without deadlocking on replies")
  local existing = injector.renderer_startup_plan(false)
  assert_true(existing.resume_after_queue == false and existing.wait_for_setup_results == true,
    "an already-running renderer may wait for setup acknowledgements")

  -- Change Account reuses the already-created "Welcome to Steam" target and
  -- navigates it to a fresh document.  Registering the bootstrap only in
  -- SharedJSContext cannot cover that navigation: the target paints Valve's
  -- default document and receives the theme later from the ready-state path.
  -- Every page session owned by the browser gateway therefore needs its own
  -- evaluate-on-new-document registration; non-page targets must stay untouched.
  assert_true(type(injector.browser_target_setup_plan) == "function",
    "injector exposes per-renderer browser setup planning")
  local welcome = injector.browser_target_setup_plan(
    {type="page", title="Welcome to Steam"}, false)
  assert_true(welcome.bootstrap == true and welcome.run_immediately == true,
    "an existing account target installs and immediately recovers its document bootstrap")
  local future = injector.browser_target_setup_plan(
    {type="page", title="Account Menu"}, false, true)
  assert_true(future.bootstrap == true and future.run_immediately == true
      and future.bypass_csp == true,
    "a future popup is recovered immediately and receives the opted-in CSP bypass")
  local worker = injector.browser_target_setup_plan({type="worker"}, true)
  assert_true(worker.bootstrap == false,
    "non-document targets do not receive theme document scripts")
  assert_true(type(injector.shared_theme_target) == "function"
      and injector.shared_theme_target({type="page", title="SharedJSContext"})
      and injector.shared_theme_target({type="page",
        url="https://steamloopback.host/?IN_STEAMUI_SHARED_CONTEXT=true"}),
    "manual observer identifies SharedJSContext as soon as discovery reports it")
  assert_true(not injector.shared_theme_target({type="page", title="Sign in to Steam"})
      and not injector.shared_theme_target({type="worker", title="SharedJSContext"}),
    "manual observer never attaches to visible or non-page targets")
  assert_true(injector.browser_uses_auto_attach(login_gateway) == false
      and injector.browser_uses_auto_attach(gateway) == true,
    "the login observer uses manual SharedJSContext attachment, never Target.setAutoAttach")
end

local SAMPLE = {
  { title = "Steam",           url = "about:blank",                          webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/A" },
  { title = "SharedJSContext", url = "https://steamloopback.host/index.html", webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/B" },
  { title = "Welcome to Steam",url = "https://store.steampowered.com/",      webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/C" },
  { title = "Community",       url = "https://steamcommunity.com/app/440",   webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/D" },
  { title = "Friends",         url = "https://steamcommunity.com/chat",      webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/E" },
}

-- Opening a menu/modal must follow the surface that is actually composited on
-- top. A Store/Community target may stay alive after navigation, so its URL is
-- not proof that it is visible. The probe and the call are one CDP evaluation
-- to avoid a hide/show race between two commands.
do
  assert_true(type(injector.fire_visible_webview) == "function",
    "injector exposes the visible-webview relay for testing")

  local seen = {}
  local fired, uncertain = injector.fire_visible_webview(
    SAMPLE, 8080, "window.__lumenOpenOverlay&&window.__lumenOpenOverlay()",
    function(port, ws, expr, timeout)
      seen[#seen + 1] = { port = port, ws = ws, expr = expr, timeout = timeout }
      if ws:sub(-1) == "C" then return "hidden" end
      if ws:sub(-1) == "D" then return "fired" end
      return "hidden"
    end)
  assert_true(fired and uncertain == nil,
    "a hidden Store target is skipped and the visible Community target is used")
  assert_true(#seen == 2
      and seen[1].ws:sub(-1) == "C"
      and seen[2].ws:sub(-1) == "D",
    "only Store/Community targets are probed, in target-list order")
  assert_true(seen[1].port == 8080 and seen[1].timeout <= 0.5
      and seen[1].expr:find("document.visibilityState", 1, true)
      and seen[1].expr:find("document.hidden", 1, true)
      and seen[1].expr:find("__lumenOpenOverlay", 1, true),
    "the bounded atomic expression checks visibility and calls the requested helper")

  local hidden_fired, hidden_uncertain = injector.fire_visible_webview({ SAMPLE[3] },
    8080, "window.__lumenOpenOverlay&&window.__lumenOpenOverlay()",
    function() return "hidden" end)
  assert_true(not hidden_fired and hidden_uncertain == nil,
    "an explicitly hidden webview allows the caller to fall back to the shell")

  local failed_fired, failed_reason = injector.fire_visible_webview({ SAMPLE[3] },
    8080, "window.__lumenOpenOverlay&&window.__lumenOpenOverlay()",
    function() return nil, "timeout" end)
  assert_true(not failed_fired and failed_reason == "timeout",
    "a failed visibility probe is distinguishable from a hidden webview")

  local unready_fired, unready_reason = injector.fire_visible_webview({ SAMPLE[3] },
    8080, "window.__lumenOpenOverlay&&window.__lumenOpenOverlay()",
    function() return "unready" end)
  assert_true(not unready_fired and unready_reason == "unready",
    "a visible webview without the menu bundle does not fall through behind it")

  local spoof_probed = false
  local spoof_fired, spoof_reason = injector.fire_visible_webview({{
      url = "https://store.steampowered.com.evil.test/",
      webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/spoof",
    }}, 8080, "window.__lumenOpenOverlay&&window.__lumenOpenOverlay()", function()
      spoof_probed = true
      return "fired"
    end)
  assert_true(not spoof_probed and not spoof_fired and spoof_reason == nil,
    "lookalike Store hosts are not treated as Steam webviews")
end

-- Theme routing is staged and must not replace live channels until the reload
-- transaction commits it. The SharedJSContext control socket survives long
-- enough to issue RestartJSContext; themed UI sockets are closed beforehand.
do
  local old_channels, new_channels = {{id="old"}}, {{id="new"}}
  local state = injector.new({channels=old_channels, registry={}})
  local shell_closed, shared_closed = false, false
  state.conns = {
    shell = {title="Steam", close=function() shell_closed=true end},
    shared = {title="SharedJSContext", assets={js={"old-theme"}},
      close=function() shared_closed=true end},
  }
  state:queue_channels(new_channels)
  assert_true(state.channels == old_channels, "staging does not alter live theme channels")
  assert_true(state.pending_channels == new_channels, "new theme channels are staged")
  assert_true(state:commit_pending_channels(), "staged channels commit for reload")
  assert_true(state.channels == new_channels, "reload sees the new channels")
  assert_true(state.theme_reload_pending == true,
    "UI discovery is gated until the new JavaScript context exists")
  assert_true(shell_closed, "old themed UI connection closes before reload")
  assert_true(not shared_closed and state.conns.shared ~= nil,
    "SharedJSContext control survives to issue reload")
  assert_true(state.conns.shared.assets == nil,
    "preserved control socket cannot re-inject the old theme into the new context")
end

-- Regression: boot.lua must NOT inject THEME_CLEANUP_JS when switching between
-- two custom themes (which would strip the new theme's synchronous popup_hook
-- styles and cause a flash to default / half-applied state), and must clear
-- duplicate CDP reload hooks when native preloading is active.
do
  local file = assert(io.open("lua/boot.lua", "r"))
  local source = file:read("*a"); file:close()
  assert_true(source:find("if clean_previous and not runtime then", 1, true),
    "unconditional THEME_CLEANUP_JS runs only when disabling themes, not during A -> B switches")
  assert_true(source:find("if preloaded and runtime.assets then", 1, true)
      and source:find("runtime.assets.shared_reload_guard_js = nil", 1, true)
      and source:find("runtime.assets.shared_reload_theme_js = nil", 1, true),
    "native preload suppresses duplicate CDP SharedJSContext reload hooks")
end

-- Regression: rapid A -> B -> C consecutive switches increment theme_generation,
-- coalesce superseded pending channels, remove existing doc_script_ids, and
-- immediately revoke any late-arriving Page.addScriptToEvaluateOnNewDocument
-- identifier from a superseded switch.
do
  local json = require("json")
  local wsframe = require("wsframe")
  local ch_a = {{ all=true, compose=true, assets={ shared_reload_guard_js="/* guard A */", shared_reload_theme_js="/* theme A */" } }}
  local ch_b = {{ all=true, compose=true, assets={ shared_reload_guard_js="/* guard B */", shared_reload_theme_js="/* theme B */" } }}
  local ch_c = {{ all=true, compose=true, assets={ shared_reload_guard_js="/* guard C */", shared_reload_theme_js="/* theme C */" } }}
  local state = injector.new({ channels=ch_a, registry={} })

  local sent_cmds = {}
  local incoming_frames = {}
  local fake_sock = {
    settimeout = function() end,
    send = function(_, frame)
      local text = wsframe.decode_frame(frame)
      if text then sent_cmds[#sent_cmds + 1] = json.decode(text) end
      return #frame
    end,
    receive = function()
      if #incoming_frames == 0 then return nil, "timeout" end
      return table.remove(incoming_frames, 1)
    end,
    close = function() end,
  }
  local shared_conn = injector._new_conn(
    { title="SharedJSContext", url="https://steamloopback.host/index.html", webSocketDebuggerUrl="ws://shared" },
    { js={"old"} }, {}, state, false, false, false)
  shared_conn.sock = fake_sock
  shared_conn.session = cdp.new_session()
  shared_conn.doc_script_ids = { "ident-A" }
  state.conns["ws://shared"] = shared_conn

  -- Switch 1 (A -> B): commits generation 1, removes ident-A, queues guard B + theme B
  local g1 = state:queue_channels(ch_b)
  assert_true(g1 == 1, "first queued switch gets generation 1")
  assert_true(state:commit_pending_channels(), "A -> B commits")
  assert_true(state.active_theme_generation == 1, "active generation advances to 1")
  local pending_b_ids = {}
  for cmd_id in pairs(shared_conn.pending_doc_script_ids) do
    pending_b_ids[#pending_b_ids + 1] = cmd_id
  end
  assert_true(#pending_b_ids == 2, "guard B and theme B script registrations are in flight")

  -- Switch 2 (B -> C) arrives BEFORE B's addScriptToEvaluateOnNewDocument replies return!
  local g2 = state:queue_channels(ch_c)
  assert_true(g2 == 2, "second queued switch gets generation 2")
  assert_true(state:commit_pending_channels(), "B -> C commits")
  assert_true(state.active_theme_generation == 2, "active generation advances to 2")
  for _, cmd_id in ipairs(pending_b_ids) do
    assert_true(shared_conn.stale_doc_script_ids[cmd_id] == true,
      "in-flight script registration from B is marked stale when C commits")
  end

  -- Now simulate the late CDP reply for B's first script arriving during C!
  local stale_cmd_id = pending_b_ids[1]
  incoming_frames[#incoming_frames + 1] = wsframe.encode_text(json.encode({
    id = stale_cmd_id,
    result = { identifier = "late-ident-B" },
  }), false)
  assert_true(shared_conn:drain(), "drain processes late reply cleanly")

  local revoked_late_b = false
  for _, cmd in ipairs(sent_cmds) do
    if cmd.method == "Page.removeScriptToEvaluateOnNewDocument"
        and cmd.params and cmd.params.identifier == "late-ident-B" then
      revoked_late_b = true
    end
  end
  assert_true(revoked_late_b,
    "late-arriving script identifier from superseded theme B is immediately revoked")
  for _, ident in ipairs(shared_conn.doc_script_ids) do
    assert_true(ident ~= "late-ident-B",
      "superseded theme B identifier is never retained in doc_script_ids")
  end
end

-- select_targets(targetsList, wantedTitles, wantedOrigins, wantedUrlFragments)
-- is the pure matcher the injector uses to decide which CEF targets receive
-- the assets.
assert_true(type(cdp.select_targets) == "function",
  "cdp exposes select_targets for testing")

-- 1. With the production config (no title targets, URL-matched web views), the
--    matcher must pick the store/community web views and EXCLUDE SharedJSContext.
do
  local picked = cdp.select_targets(SAMPLE, {},
    { { host = "store.steampowered.com" }, { host = "steamcommunity.com" } })
  local byurl = {}
  for _, t in ipairs(picked) do byurl[t.webSocketDebuggerUrl] = true end
  assert_true(byurl["ws://localhost:8080/devtools/page/C"], "store web view selected")
  assert_true(byurl["ws://localhost:8080/devtools/page/D"], "community app view selected")
  for _, t in ipairs(picked) do
    assert_true(t.title ~= "SharedJSContext",
      "SharedJSContext must NOT be selected for frontend injection")
  end
end

-- 2. A target without a webSocketDebuggerUrl is never selectable.
do
  local list = {
    { title = "store", url = "https://store.steampowered.com/", },  -- no ws url
  }
  local picked = cdp.select_targets(list, {}, { { host = "store.steampowered.com" } })
  assert_true(#picked == 0, "targets without a ws url are skipped")
end

-- 3. Title matching still works for explicit title targets (kept for generality).
do
  local picked = cdp.select_targets(SAMPLE, { ["Friends"] = true }, nil)
  assert_true(#picked == 1 and picked[1].title == "Friends", "explicit title match works")
end

-- 4. route_targets(): assigns each matched target the assets of the FIRST
--    channel it matches, so the store web views get luatools.js while
--    SharedJSContext gets a DIFFERENT (lumen-menu) bundle — and never the
--    reverse. This is what lets the menu live in the shell without ever
--    putting the invasive webkit script there.
do
  assert_true(type(cdp.route_targets) == "function", "cdp exposes route_targets")
  local LUATOOLS = { js = { "luatools" } }
  local MENU = { js = { "lumenmenu" } }
  local channels = {
    { origins = { { host = "store.steampowered.com" },
                  { host = "steamcommunity.com" } }, assets = LUATOOLS },
    { titles = { ["SharedJSContext"] = true }, assets = MENU },
  }
  local routed = cdp.route_targets(SAMPLE, channels)
  local by = {}
  for _, r in ipairs(routed) do by[r.target.webSocketDebuggerUrl] = r.assets end
  -- store + community web views -> luatools bundle
  assert_true(by["ws://localhost:8080/devtools/page/C"] == LUATOOLS, "store gets luatools assets")
  assert_true(by["ws://localhost:8080/devtools/page/D"] == LUATOOLS, "community gets luatools assets")
  -- SharedJSContext -> menu bundle, NEVER luatools
  assert_true(by["ws://localhost:8080/devtools/page/B"] == MENU, "SharedJSContext gets menu assets")
  -- the bare "Steam" (about:blank) target matches nothing -> not routed
  assert_true(by["ws://localhost:8080/devtools/page/A"] == nil, "unmatched target not routed")
end

-- 5. route_targets(): a target matching two channels takes the FIRST channel's
--    assets (deterministic precedence), and is routed only once.
do
  local A = { id = "a" }
  local B = { id = "b" }
  local channels = {
    { titles = { ["SharedJSContext"] = true }, assets = A },
    { titles = { ["SharedJSContext"] = true }, assets = B },
  }
  local routed = cdp.route_targets(SAMPLE, channels)
  local count, picked = 0, nil
  for _, r in ipairs(routed) do
    if r.target.title == "SharedJSContext" then count = count + 1; picked = r.assets end
  end
  assert_true(count == 1, "matched target routed exactly once")
  assert_true(picked == A, "first channel wins")
end

-- 6. route_targets passes through a channel's `control` flag so the manager can
--    tell which connection is the SharedJSContext control link (no assets).
do
  local channels = {
    { titles = { ["SharedJSContext"] = true }, control = true },
    { origins = { { host = "store.steampowered.com" } }, assets = { js = { "x" } } },
  }
  local routed = cdp.route_targets(SAMPLE, channels)
  local ctrl
  for _, r in ipairs(routed) do
    if r.target.title == "SharedJSContext" then ctrl = r end
  end
  assert_true(ctrl ~= nil and ctrl.control == true, "control flag passed through")
end

-- 7. validate_app_expr(): builds the JS that asks the Steam client to verify a
--    game's files. It must be relayed into SharedJSContext (the only context
--    with SteamClient), so we drive Steam's own steam://validate handler via
--    SteamClient.URL.ExecuteSteamURL rather than navigating window.location
--    (which would blow away the shell when the overlay is in the main window).
do
  assert_true(type(injector.validate_app_expr) == "function",
    "injector exposes validate_app_expr for testing")
  local expr = injector.validate_app_expr(250900)
  assert_true(expr:find("steam://validate/250900", 1, true) ~= nil,
    "expr targets steam://validate/<appid>")
  assert_true(expr:find("ExecuteSteamURL", 1, true) ~= nil,
    "expr drives the Steam URL handler via SteamClient")
  assert_true(expr:find("try", 1, true) ~= nil and expr:find("catch", 1, true) ~= nil,
    "expr is wrapped in try/catch so a missing API can't throw")
  -- appid is coerced to an integer: nothing user-controlled is interpolated.
  -- A malformed value can't parse as a number, so it falls back to 0 (safe) and
  -- the injected JS never makes it into the expression.
  local inj = injector.validate_app_expr("250900'); alert(1); //")
  assert_true(inj:find("alert", 1, true) == nil, "injected JS is not interpolated")
  assert_true(inj:find("steam://validate/0", 1, true) ~= nil,
    "a malformed appid coerces to 0, not the attacker tail")
  local zero = injector.validate_app_expr("not a number")
  assert_true(zero:find("steam://validate/0", 1, true) ~= nil,
    "a non-numeric appid coerces to 0")
end

-- 7b. uninstall_app_expr(): same relay shape as validate, but drives
--     steam://uninstall/<appid> (Steam's own uninstall flow). Used when a build
--     is pinned for an INSTALLED game: a verify can't switch the installed
--     build (zero chunk delta), so the game must be uninstalled + reinstalled.
do
  assert_true(type(injector.uninstall_app_expr) == "function",
    "injector exposes uninstall_app_expr for testing")
  local expr = injector.uninstall_app_expr(250900)
  assert_true(expr:find("steam://uninstall/250900", 1, true) ~= nil,
    "expr targets steam://uninstall/<appid>")
  assert_true(expr:find("ExecuteSteamURL", 1, true) ~= nil,
    "expr drives the Steam URL handler via SteamClient")
  assert_true(expr:find("try", 1, true) ~= nil and expr:find("catch", 1, true) ~= nil,
    "expr is wrapped in try/catch so a missing API can't throw")
  local inj = injector.uninstall_app_expr("250900'); alert(1); //")
  assert_true(inj:find("alert", 1, true) == nil, "injected JS is not interpolated")
  assert_true(inj:find("steam://uninstall/0", 1, true) ~= nil,
    "a malformed appid coerces to 0, not the attacker tail")
end

-- 7d. open_library_app_expr(): opens a game's library page (Game Updates card
--     click), relayed via SharedJSContext's SteamClient. Same shape/safety as
--     validate; appid coerced to an int.
do
  assert_true(type(injector.open_library_app_expr) == "function",
    "injector exposes open_library_app_expr for testing")
  local expr = injector.open_library_app_expr(1054490)
  assert_true(expr:find("steam://nav/games/details/1054490", 1, true) ~= nil,
    "expr targets steam://nav/games/details/<appid>")
  assert_true(expr:find("ExecuteSteamURL", 1, true) ~= nil,
    "expr drives the Steam URL handler via SteamClient")
  local inj = injector.open_library_app_expr("1054490'); alert(1); //")
  assert_true(inj:find("alert", 1, true) == nil, "injected JS is not interpolated")
  assert_true(inj:find("steam://nav/games/details/0", 1, true) ~= nil,
    "a malformed appid coerces to 0")
end

-- 7e. open_external_url_expr(): opens an external URL (the Cloud Saves OAuth
--     page) in the default browser via Steam's OWN handler, relayed through
--     SharedJSContext's SteamClient — so the browser comes to the foreground
--     (a bare sidecar xdg-open can't raise a window under Wayland). Tries
--     OpenInSystemBrowser, falls back to steam://openurl_external. The URL is a
--     JS string literal so it can't break out of the expression.
do
  assert_true(type(injector.open_external_url_expr) == "function",
    "injector exposes open_external_url_expr for testing")
  local expr = injector.open_external_url_expr("https://accounts.google.com/o/oauth2/v2/auth?x=1&y=2")
  assert_true(expr:find("OpenInSystemBrowser", 1, true) ~= nil,
    "prefers SteamClient.System.OpenInSystemBrowser")
  assert_true(expr:find("steam://openurl_external/", 1, true) ~= nil,
    "falls back to steam://openurl_external")
  assert_true(expr:find("accounts.google.com", 1, true) ~= nil, "carries the URL")
  assert_true(expr:find("try", 1, true) ~= nil and expr:find("catch", 1, true) ~= nil,
    "wrapped in try/catch so a missing API can't throw")
  -- The URL is emitted as a JS string literal; a quote in it must be escaped,
  -- not able to break out and inject code.
  local inj = injector.open_external_url_expr("https://x/\"); alert(1); //")
  assert_true(inj:find("alert(1)", 1, true) == nil or inj:find('\\"', 1, true) ~= nil,
    "a quote in the URL is escaped, not interpolated raw")
end

-- 8. dispatch_method(): the binding handler's registry lookup. A regression
--    here (dropping the registry lookup) makes EVERY backend RPC come back as
--    "unknown method", which is exactly what broke the menu once.
do
  assert_true(type(injector.dispatch_method) == "function",
    "injector exposes dispatch_method for testing")
  local registry = {
    GetSlsConfig = function() return '{"success":true,"values":{}}' end,
    Echo = function(a) return { got = a } end,
  }
  local r = injector.dispatch_method(registry, "GetSlsConfig", {})
  assert_true(r:find('"success":true', 1, true) ~= nil,
    "a registered method is dispatched and its result returned")
  local u = injector.dispatch_method(registry, "GetGameUpdates", {})
  assert_true(u:find("unknown method: GetGameUpdates", 1, true) ~= nil,
    "an unregistered method returns a clear unknown-method error")
  local n = injector.dispatch_method(nil, "Anything", {})
  assert_true(n:find("unknown method", 1, true) ~= nil,
    "a nil registry doesn't throw, just reports unknown")
end

-- 9. Public Store/Community fallback is post-login, accepts only the exact
--    HTTPS hosts, runs on each page connection (never browser-wide), strips
--    credentials, and rejects unsafe/non-HTML responses.
do
  assert_true(type(injector.page_fetch_patterns) == "function",
    "injector exposes page-scoped Fetch routing")
  local patterns = injector.page_fetch_patterns({ anonymous_web = true })
  assert_true(#patterns == 2
      and patterns[1].resourceType == "Document"
      and patterns[2].resourceType == "Document",
    "page connection intercepts only Store and Community documents")
  assert_true(injector.page_recovery_url(
      "https://store.steampowered.com/?snr=client")
      == "https://store.steampowered.com/?snr=client"
      and injector.page_recovery_url("data:text/html,error", {
        { url = "https://store.steampowered.com/app/440" },
        { url = "data:text/html,error" },
      }, 1) == "https://store.steampowered.com/app/440"
      and injector.page_recovery_url("data:text/html,error", {
        { url = "https://example.com/" },
        { url = "data:text/html,error" },
      }, 1) == nil
      and injector.page_recovery_url("https://example.com/") == nil,
    "page recovery uses only an allowlisted original or history document")

  local recovery_assets = { anonymous_web = true }
  local recovery_routes = injector.route_targets_with_recovery({
    { title = "Error", type = "page", url = "data:text/html,error",
      webSocketDebuggerUrl = "ws://localhost/devtools/page/recovery" },
    { title = "Unrelated", type = "page", url = "data:text/html,other",
      webSocketDebuggerUrl = "ws://localhost/devtools/page/unrelated" },
  }, {{ origins = { { host = "store.steampowered.com" } }, assets = recovery_assets }})
  assert_true(#recovery_routes == 1
      and recovery_routes[1].recovery == true
      and recovery_routes[1].assets == recovery_assets,
    "only a recognizable failed webview receives history-based recovery")
  assert_true(injector.recovery_allows_event(true, "Fetch.requestPaused")
      and not injector.recovery_allows_event(true, "Page.loadEventFired")
      and not injector.recovery_allows_event(true, "Page.frameNavigated")
      and not injector.recovery_allows_event(true, "Runtime.bindingCalled")
      and injector.recovery_allows_event(false, "Page.frameNavigated"),
    "recovery-only connections cannot bind or inject before history approval")
  assert_true(injector.recovery_navigation_needs_reroute(true, {
        url = "https://store.steampowered.com/",
      })
      and injector.recovery_navigation_needs_reroute(true, {
        url = "https://store.steampowered.com/marketingmessages/list/",
      })
      and not injector.recovery_navigation_needs_reroute(true, {
        url = "data:text/html,<body></body>",
      })
      and not injector.recovery_navigation_needs_reroute(true, {
        url = "https://store.steampowered.com/", parentId = "child",
      })
      and not injector.recovery_navigation_needs_reroute(false, {
        url = "https://store.steampowered.com/",
      }),
    "a reused recovery target is rediscovered under its final page channel")
  assert_true(injector.recovery_fetch_error_needs_retry(true, nil)
      and injector.recovery_fetch_error_needs_retry(false,
        "https://store.steampowered.com/")
      and not injector.recovery_fetch_error_needs_retry(false, nil),
    "Fetch failure retries both before and after history approval")

  local f = assert(io.open("lua/injector.lua", "r"))
  local source = f:read("*a")
  f:close()
  -- The anonymous/parental page fallback is owned by the page connection via
  -- Fetch.requestPaused. (Browser-wide Target.setAutoAttach now also exists, but
  -- only for the opt-in custom-theme browser gateway; the login observer and the
  -- parental path never use it -- see the gateway tests above.)
  assert_true(source:find("function Conn:_start_anonymous_request", 1, true)
      and source:find('m.method == "Fetch.requestPaused"', 1, true),
    "page connection owns the asynchronous public document fallback")

  local state = injector.new({ channels = {} })
  assert_true(state:needs_fast_tick() == false,
    "injector stays on the idle cadence without pending browser requests")
  state.conns.example = { requests = { document = {} } }
  assert_true(state:needs_fast_tick() == true,
    "injector requests a fast cadence only during a pending browser request")

  -- Discovery cadence: pre-attach failures are expected (Steam has not opened
  -- the endpoint yet), so they must not arm a doubling backoff that blinds the
  -- sidecar for seconds while Steam is already painting. The backoff survives
  -- only for post-injection reconnects.
  assert_true(injector.DISCOVER_INTERVAL >= 0.25
      and injector.DISCOVER_INTERVAL <= 0.5,
    "pre-attach discovery polls between 250 and 500 ms")
  assert_true(injector.next_retry_delay(false, 8) == injector.DISCOVER_INTERVAL,
    "pre-attach retry ignores any armed backoff")
  assert_true(injector.grow_backoff(false, 1) == 1
      and injector.grow_backoff(false, 8) == 1,
    "pre-attach failures never grow the backoff")
  assert_true(injector.grow_backoff(true, 1) == 2
      and injector.grow_backoff(true, 2) == 4
      and injector.grow_backoff(true, 8) == 15
      and injector.grow_backoff(true, 15) == injector.RECONNECT_BACKOFF_MAX,
    "post-attach reconnects keep the doubling backoff and its cap")
  assert_true(injector.next_retry_delay(true, 4) == 4,
    "post-attach retry honours the backoff")

  local cadence = injector.new({ channels = {} })
  assert_true(cadence:poll_timeout() == injector.DISCOVER_INTERVAL,
    "the loop wakes at the discovery cadence until the first attach")
  cadence.attached_once = true
  assert_true(cadence:poll_timeout() == 1,
    "once attached the loop returns to the idle second")
  cadence.conns.example = { requests = { document = {} } }
  assert_true(cadence:poll_timeout() == 0.01,
    "a pending browser request still wins the fast cadence")

  local old_closed = false
  state.ui_ready = true
  state.shared_ws_url = "ws://localhost/devtools/page/old-shared"
  state.conns.example = { close = function() old_closed = true end }
  assert_true(state:observe_shared_generation({{
      title = "SharedJSContext", type = "page",
      webSocketDebuggerUrl = "ws://localhost/devtools/page/new-shared",
    }}) == true and old_closed and state.ui_ready == false
      and next(state.conns) == nil,
    "new webhelper generation resets readiness before attaching after restart")

  assert_true(injector.anonymous_web_url("https://store.steampowered.com/app/440")
      and injector.anonymous_web_url("https://steamcommunity.com/app/440")
      and not injector.anonymous_web_url(
        "https://store.steampowered.com/marketingmessages/list/?include_seen=1")
      and not injector.anonymous_web_url("https://store.steampowered.com.evil.test/")
      and not injector.anonymous_web_url("http://store.steampowered.com/")
      and not injector.anonymous_web_url("https://help.steampowered.com/"),
    "public gateway accepts the two exact HTTPS hosts except authenticated offers")

  local public_headers = injector.anonymous_request_headers({
    ["User-Agent"] = "Valve Steam Client",
    Cookie = "secret",
    Authorization = "token",
    ["Accept-Language"] = "en-US",
    ["Accept-Encoding"] = "gzip",
    ["X-Steam-SessionID"] = "session",
  })
  local joined = table.concat(public_headers, "\n"):lower()
  assert_true(joined:find("user%-agent: valve steam client")
      and joined:find("accept%-language: en%-us")
      and not joined:find("cookie", 1, true)
      and not joined:find("authorization", 1, true)
      and not joined:find("session", 1, true)
      and not joined:find("accept%-encoding"),
    "public request preserves presentation headers without credentials")

  local html_plan = injector.anonymous_response_plan({
    status = 200,
    body = "<html></html>",
    content_type = "text/html; charset=UTF-8",
  })
  assert_true(html_plan and html_plan.action == "document",
    "public HTML is accepted")
  local redirect_plan = injector.anonymous_response_plan({
    status = 302,
    body = "",
    redirect_url = "https://steamcommunity.com/",
  })
  assert_true(redirect_plan and redirect_plan.action == "redirect",
    "safe redirect is returned to CEF for another validated interception")
  assert_true(injector.anonymous_response_plan({
      status = 302, body = "", redirect_url = "https://example.com/",
    }) == nil,
    "cross-host redirects are rejected")
  assert_true(injector.anonymous_response_plan({
      status = 302, body = "", redirect_url = "http://store.steampowered.com/",
    }) == nil,
    "redirect downgrades are rejected")
  assert_true(injector.anonymous_response_plan({
      status = 200, body = "binary", content_type = "application/octet-stream",
    }) == nil,
    "non-HTML documents are rejected")

  local injector_src = assert(io.open("lua/injector.lua", "r")):read("*a")
  assert_true(injector_src:find('if self.assets and self.assets.virtual_provider%s+and url:find%("%^https://lumen%%%-theme%%.local/"%)'),
    "virtual_provider only intercepts lumen-theme.local URLs so anonymous_web requests are never hijacked with 404")

  -- Regression: clicking the Lumen menubar button must never be swallowed by
  -- (a) the Special Offers popup (/marketingmessages/list, which has no menu
  -- bundle) or (b) a stale visible_views entry on a hidden data:text/html
  -- tracking target.
  local boot_src = assert(io.open("lua/boot.lua", "r")):read("*a")
  local offers_block = boot_src:match('path_prefix = "/marketingmessages/list"[^}]*}[^}]*}')
  assert_true(offers_block and not offers_block:find("browser = true", 1, true),
    "Special Offers channel is not marked browser=true so it cannot hijack overlay opens")
  assert_true(boot_src:find('build_menu_assets(false, theme_key, true)', 1, true),
    "data:text/html browser tracking channel enables __lumenBrowserTarget visibility reporting")

  local offers_probed = false
  local offers_fired, offers_reason = injector.fire_visible_webview({
    {
      title = "Special Offers",
      url = "https://store.steampowered.com/marketingmessages/list/?include_seen=1",
      webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/offers",
    },
  }, 8080, "window.__lumenOpenOverlay&&window.__lumenOpenOverlay()", function()
    offers_probed = true
    return "unready"
  end)
  assert_true(not offers_probed and not offers_fired and offers_reason == nil,
    "Special Offers popup is excluded from visible-webview probing and does not fail closed")

  local function fake_sock()
    local sent = {}
    return {
      sent = sent,
      settimeout = function() end,
      send = function(_, data) sent[#sent + 1] = data; return #data end,
    }
  end

  -- Stale visible_views on a hidden data:text/html target must be healed by
  -- live probing in _fire_on_top and fall back to the Steam shell (including
  -- browserType=4 before React assigns the "Steam" title).
  do
    local s = injector.new({ channels = {}, registry = {} })
    local data_ws = "ws://localhost:8080/devtools/page/data-track"
    local shell_ws = "ws://localhost:8080/devtools/page/shell"
    local data_sock, shell_sock = fake_sock(), fake_sock()
    s.conns[data_ws] = {
      ws_url = data_ws, title = "data:text/html,<body></body>",
      url = "data:text/html,%3Cbody%3E%3C%2Fbody%3E",
      browser_target = true, injected = true,
      sock = data_sock, session = cdp.new_session(),
    }
    s.conns[shell_ws] = {
      ws_url = shell_ws, title = "",
      url = "about:blank?browserType=4",
      browser_target = false, injected = true,
      sock = shell_sock, session = cdp.new_session(),
    }
    s:set_view_visibility(data_ws, true)
    local ok = s:_fire_on_top("window.__lumenOpenOverlay&&window.__lumenOpenOverlay()", {
      list_targets = function() return {} end,
      get_port = function() return 8080 end,
      evaluate = function(_, ws)
        if ws == data_ws then return "hidden" end
        return "hidden"
      end,
    })
    assert_true(ok == true and s.visible_views[data_ws] == nil
        and #shell_sock.sent == 1 and #data_sock.sent == 0,
      "hidden data:text/html with stale visible_views heals to hidden and opens on browserType=4 shell")
  end

  -- When data:text/html is genuinely visible and ready, _fire_on_top opens
  -- there and does not open a duplicate behind it on the shell.
  do
    local s = injector.new({ channels = {}, registry = {} })
    local data_ws = "ws://localhost:8080/devtools/page/data-vis"
    local shell_ws = "ws://localhost:8080/devtools/page/shell2"
    local data_sock, shell_sock = fake_sock(), fake_sock()
    s.conns[data_ws] = {
      ws_url = data_ws, title = "data:text/html,<body></body>",
      url = "data:text/html,%3Cbody%3E%3C%2Fbody%3E",
      browser_target = true, injected = true,
      sock = data_sock, session = cdp.new_session(),
    }
    s.conns[shell_ws] = {
      ws_url = shell_ws, title = "Steam", url = "about:blank?browserType=4",
      browser_target = false, injected = true,
      sock = shell_sock, session = cdp.new_session(),
    }
    local ok = s:_fire_on_top("window.__lumenOpenOverlay&&window.__lumenOpenOverlay()", {
      list_targets = function() return {} end,
      get_port = function() return 8080 end,
      evaluate = function(_, ws)
        if ws == data_ws then return "fired" end
        return "hidden"
      end,
    })
    assert_true(ok == true and s.visible_views[data_ws] == true and #shell_sock.sent == 0,
      "visible ready data:text/html handles overlay open without falling through to shell")
  end

  -- Fallback path in broadcast_overlay(true) when _fire_on_top cannot reach
  -- /json: uninjected browser targets must not swallow the open and block the
  -- shell fallback.
  do
    local s = injector.new({ channels = {}, registry = {} })
    local unready_ws = "ws://localhost:8080/devtools/page/unready"
    local shell_ws = "ws://localhost:8080/devtools/page/shell3"
    local unready_sock, shell_sock = fake_sock(), fake_sock()
    s.conns[unready_ws] = {
      ws_url = unready_ws, title = "Welcome to Steam",
      url = "https://store.steampowered.com/",
      browser_target = true, injected = false,
      sock = unready_sock, session = cdp.new_session(),
    }
    s.conns[shell_ws] = {
      ws_url = shell_ws, title = "Steam", url = "about:blank?browserType=4",
      browser_target = false, injected = true,
      sock = shell_sock, session = cdp.new_session(),
    }
    s:set_view_visibility(unready_ws, true)
    s._fire_on_top = function() return false, "lookup_failed" end
    s:broadcast_overlay(true)
    assert_true(#unready_sock.sent == 0 and #shell_sock.sent == 1,
      "uninjected browser conn in visible_views does not swallow overlay open")
  end

  -- A dead/closed Store target must not fail closed as uncertain.
  do
    local dead_fired, dead_reason = injector.fire_visible_webview({ SAMPLE[3] },
      8080, "window.__lumenOpenOverlay&&window.__lumenOpenOverlay()",
      function() return nil, "closed" end)
    assert_true(not dead_fired and dead_reason == nil,
      "a closed/vanished webview target does not block falling through to shell")
  end

  -- Optimistic shell open reconciled when a webview actually handles the open:
  -- closes the shell copy and updates window.__lumenWebviewVisible=true.
  do
    local s = injector.new({ channels = {}, registry = {} })
    local shell_ws = "ws://localhost:8080/devtools/page/shell-opt"
    local shell_sock = fake_sock()
    s.conns[shell_ws] = {
      ws_url = shell_ws, title = "Steam", url = "about:blank?browserType=4",
      browser_target = false, injected = true,
      sock = shell_sock, session = cdp.new_session(),
    }
    s._fire_on_top = function() return true, "webview" end
    s:broadcast_overlay(true, { optimistic_shell = true })
    assert_true(#shell_sock.sent == 2,
      "optimistic shell open closes shell copy and syncs __lumenWebviewVisible when webview wins")
  end

  -- Conn:drain() prioritizes control relays (__lumenOpen/__lumenClose) ahead
  -- of heavy RPCs, coalesces superseded open/close bursts, and runs at most
  -- one normal RPC per drain tick so fresh clicks are never starved.
  do
    local wsframe = require("wsframe")
    local json = require("json")
    local polyfill = require("polyfill")
    local order = {}
    local broadcasts = {}
    local registry = {
      SlowOne = function() order[#order + 1] = "SlowOne"; return '{"ok":1}' end,
      SlowTwo = function() order[#order + 1] = "SlowTwo"; return '{"ok":2}' end,
    }
    local s = injector.new({ channels = {}, registry = registry })
    s.broadcast_overlay = function(_, open)
      broadcasts[#broadcasts + 1] = open and "open" or "close"
      order[#order + 1] = open and "__lumenOpen" or "__lumenClose"
    end
    local conn = injector._new_conn({
      title = "Steam", url = "about:blank?browserType=4",
      webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/prio",
    }, {}, registry, s, false, false, false)
    local function binding_frame(id, fn)
      local payload = json.encode({ id = id, fn = fn, args = {}, [polyfill.TOKEN_FIELD] = conn.token })
      return wsframe.encode_text(json.encode({
        method = "Runtime.bindingCalled",
        params = { name = "__lumenSend", payload = payload },
      }))
    end
    local incoming = binding_frame(1, "SlowOne")
      .. binding_frame(2, "SlowTwo")
      .. binding_frame(3, "__lumenClose")
      .. binding_frame(4, "__lumenOpen")
    local sent = {}
    conn.sock = {
      settimeout = function() end,
      send = function(_, data) sent[#sent + 1] = data; return #data end,
      receive = function()
        local out = incoming
        incoming = ""
        if out == "" then return nil, "timeout", "" end
        return nil, "timeout", out
      end,
    }
    conn.session = cdp.new_session()
    s.conns[conn.ws_url] = conn

    assert_true(conn:drain() == true, "first drain succeeds")
    assert_true(#broadcasts == 1 and broadcasts[1] == "open",
      "superseded __lumenClose before __lumenOpen in same batch is coalesced")
    assert_true(#order == 2 and order[1] == "__lumenOpen" and order[2] == "SlowOne",
      "control relay runs before queued RPCs, and only one RPC runs per tick")
    assert_true(s:needs_fast_tick() == true,
      "remaining queued RPCs request fast tick so loop immediately polls fresh input")

    -- A new __lumenOpen arriving before the second tick preempts SlowTwo.
    incoming = binding_frame(5, "__lumenOpen")
    assert_true(conn:drain() == true, "second drain succeeds")
    assert_true(#order == 4 and order[3] == "__lumenOpen" and order[4] == "SlowTwo",
      "fresh __lumenOpen preempts previously queued SlowTwo")
    assert_true(s:needs_fast_tick() == false,
      "fast tick clears once pending_rpcs drains")
  end

  -- Runtime.executionContextsCleared on a non-early browser target clears
  -- injected/visibility state without sending redundant domain-restore commands.
  do
    local wsframe = require("wsframe")
    local json = require("json")
    local s = injector.new({ channels = {}, registry = {} })
    local conn = injector._new_conn({
      title = "data:text/html,<body></body>",
      url = "data:text/html,%3Cbody%3E%3C%2Fbody%3E",
      webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/cleared",
    }, {}, {}, s, false, true, false)
    conn.injected = true
    s:set_view_visibility(conn.ws_url, true)
    local sent = {}
    local incoming = wsframe.encode_text(json.encode({
      method = "Runtime.executionContextsCleared", params = {},
    }))
    conn.sock = {
      settimeout = function() end,
      send = function(_, data) sent[#sent + 1] = data; return #data end,
      receive = function()
        local out = incoming; incoming = ""
        if out == "" then return nil, "timeout", "" end
        return nil, "timeout", out
      end,
    }
    conn.session = cdp.new_session()
    assert_true(conn:drain() == true, "drain handles executionContextsCleared")
    assert_true(conn.injected == false and s.visible_views[conn.ws_url] == nil
        and #sent == 0,
      "executionContextsCleared marks uninjected and clears visibility without redundant domain resets")
  end

  -- __lumenChangelog is a prioritized control binding and State:broadcast_changelog
  -- relays window.__lumenShowChangelog through _fire_on_top.
  do
    assert_true(injector.is_control_binding("__lumenChangelog") == true,
      "__lumenChangelog is registered as a control binding")
    local s = injector.new({ channels = {}, registry = {} })
    local fired_expr = nil
    s._fire_on_top = function(_, expr)
      fired_expr = expr
      return true, "webview"
    end
    s:broadcast_changelog()
    assert_true(fired_expr == "window.__lumenShowChangelog&&window.__lumenShowChangelog()",
      "broadcast_changelog routes __lumenShowChangelog through _fire_on_top")

    local wsframe = require("wsframe")
    local json = require("json")
    local polyfill = require("polyfill")
    local called = 0
    s.broadcast_changelog = function()
      called = called + 1
      return true, "webview"
    end
    local conn = injector._new_conn({
      title = "Steam", url = "about:blank?browserType=4",
      webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/cl",
    }, {}, {}, s, false, false, false)
    local payload = json.encode({ id = 9, fn = "__lumenChangelog", args = {}, [polyfill.TOKEN_FIELD] = conn.token })
    local incoming = wsframe.encode_text(json.encode({
      method = "Runtime.bindingCalled",
      params = { name = "__lumenSend", payload = payload },
    }))
    conn.sock = {
      settimeout = function() end,
      send = function(_, data) return #data end,
      receive = function()
        local out = incoming; incoming = ""
        if out == "" then return nil, "timeout", "" end
        return nil, "timeout", out
      end,
    }
    conn.session = cdp.new_session()
    assert_true(conn:drain() == true and called == 1,
      "__lumenChangelog control binding invokes manager:broadcast_changelog")
  end

  -- Early Store/Community webkit_early_js routing and target recognition.
  do
    local targets = {
      { title = "Welcome to Steam", url = "https://store.steampowered.com/",
        type = "page", webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/store1" },
      { title = "Steam Community", url = "https://steamcommunity.com/home",
        type = "page", webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/comm1" },
      { title = "SharedJSContext", url = "https://steamloopback.host/index.html",
        type = "page", webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/shared1" },
    }
    local early_channels = {
      {
        titles = { ["Welcome to Steam"] = true },
        origins = { { host = "store.steampowered.com" },
                    { host = "steamcommunity.com" } },
        compose = true, early = true, browser = true,
        assets = { polyfill = nil, css = {}, js = {}, webkit_early_js = "/*early*/" },
      },
    }
    local routed = cdp.route_targets(targets, early_channels)
    assert_true(#routed == 2,
      "early compose channel with origins matches Store and Community targets only")
    assert_true(routed[1].assets.webkit_early_js == "/*early*/"
        and routed[2].assets.webkit_early_js == "/*early*/",
      "early Store/Community routes carry webkit_early_js")

    local s = injector.new({ channels = {}, registry = {} })
    local welcome_conn = injector._new_conn({
      title = "Welcome to Steam", url = "about:blank",
      webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/welcome",
    }, { webkit_early_js = "/*early*/" }, {}, s, false, false, true)
    local shared_conn = injector._new_conn({
      title = "SharedJSContext", url = "https://steamloopback.host/index.html",
      webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/shared2",
    }, { webkit_early_js = "/*early*/" }, {}, s, false, false, true)
    assert_true(welcome_conn:_is_remote_webkit_target() == true,
      "Welcome to Steam is treated as a remote webkit target")
    assert_true(shared_conn:_is_remote_webkit_target() == false,
      "SharedJSContext is not treated as a remote webkit target")
  end

  -- Stale on-disk Lua detection across Steam restarts (loop.lua_dir_signature).
  do
    local loop = require("loop")
    local fs = require("fs")
    local tmp = "/tmp/lumen-lua-sig-" .. tostring(os.time()) .. "-" .. tostring(math.random(100000))
    fs.create_directories(tmp .. "/menu")
    local function write_txt(p, body)
      local fh = assert(io.open(p, "w"))
      fh:write(body)
      fh:close()
    end
    write_txt(tmp .. "/boot.lua", "-- v1")
    write_txt(tmp .. "/menu/01-core.js", "// v1")
    local sig1 = loop.lua_dir_signature(tmp)
    assert_true(type(sig1) == "string" and sig1:find("boot.lua=", 1, true)
        and sig1:find("menu/01-core.js=", 1, true),
      "lua_dir_signature snapshots both *.lua and menu/*.js files")
    write_txt(tmp .. "/boot.lua", "-- v2 updated")
    local sig2 = loop.lua_dir_signature(tmp)
    assert_true(sig2 ~= sig1, "lua_dir_signature changes when a *.lua file changes")
    write_txt(tmp .. "/menu/01-core.js", "// v2 updated menu fragment")
    local sig3 = loop.lua_dir_signature(tmp)
    assert_true(sig3 ~= sig2, "lua_dir_signature changes when a menu/*.js file changes")
    fs.remove_all(tmp)
  end

  -- Fix 3: Authoritative route-aware overlay routing via SharedJSContext.
  -- 1) Main window on React route (/library/app/1868140) while a background
  --    store.steampowered.com webview reports visible -> overlay MUST open in
  --    Steam shell, MUST NOT target the background webview, and MUST NOT close
  --    the optimistic shell overlay.
  do
    local s = injector.new({ channels = {}, registry = {} })
    local shared_ws = "ws://localhost:8080/devtools/page/shared-route"
    local store_ws = "ws://localhost:8080/devtools/page/bg-store"
    local shell_ws = "ws://localhost:8080/devtools/page/shell-react"
    local shared_sock, shell_sock = fake_sock(), fake_sock()
    s.conns[shared_ws] = {
      ws_url = shared_ws, title = "SharedJSContext",
      url = "https://steamloopback.host/index.html",
      sock = shared_sock, session = cdp.new_session(),
    }
    s.conns[shell_ws] = {
      ws_url = shell_ws, title = "Steam", url = "about:blank?browserType=4",
      browser_target = false, injected = true,
      sock = shell_sock, session = cdp.new_session(),
    }
    s:set_view_visibility(store_ws, true)
    local probed_store = false
    local closed_shell = false
    local synced_webview_flag = nil
    local orig_close = s._close_shell_overlay
    s._close_shell_overlay = function(...)
      closed_shell = true
      return orig_close(...)
    end
    local orig_sync = s._sync_shell_webview_flag
    s._sync_shell_webview_flag = function(self_arg, val)
      synced_webview_flag = val
      return orig_sync(self_arg, val)
    end
    local targets = {
      { title = "SharedJSContext", url = "https://steamloopback.host/index.html",
        webSocketDebuggerUrl = shared_ws },
      { title = "Welcome to Steam", url = "https://store.steampowered.com/",
        webSocketDebuggerUrl = store_ws },
    }
    local ok, reason = s:_fire_on_top("window.__lumenOpenOverlay&&window.__lumenOpenOverlay()", {
      list_targets = function() return targets end,
      get_port = function() return 8080 end,
      evaluate = function(_, ws)
        if ws == shared_ws then
          return '{"pathname":"/library/app/1868140","url":"https://store.steampowered.com/"}'
        end
        if ws == store_ws then
          probed_store = true
          return "fired"
        end
        return "hidden"
      end,
    })
    assert_true(ok == true and reason == "shell",
      "React route (/library/app/1868140) routes overlay directly to Steam shell")
    assert_true(not probed_store,
      "background Store webview is never probed or fired while on a React route")
    assert_true(not closed_shell,
      "shell overlay is never closed when routing to a React page")
    assert_true(synced_webview_flag == false and #shell_sock.sent == 2,
      "React route syncs __lumenWebviewVisible=false and opens overlay in shell")
  end

  -- 2) Main window on /browser/ with active MainWindowBrowserManager.m_URL and
  --    two visible webviews -> overlay MUST target the matching URL webview.
  do
    local s = injector.new({ channels = {}, registry = {} })
    local shared_ws = "ws://localhost:8080/devtools/page/shared-browser"
    local store_ws = "ws://localhost:8080/devtools/page/store-bg"
    local comm_ws = "ws://localhost:8080/devtools/page/comm-active"
    local shell_ws = "ws://localhost:8080/devtools/page/shell-browser"
    local shared_sock, shell_sock = fake_sock(), fake_sock()
    s.conns[shared_ws] = {
      ws_url = shared_ws, title = "SharedJSContext",
      url = "https://steamloopback.host/index.html",
      sock = shared_sock, session = cdp.new_session(),
    }
    s.conns[shell_ws] = {
      ws_url = shell_ws, title = "Steam", url = "about:blank?browserType=4",
      browser_target = false, injected = true,
      sock = shell_sock, session = cdp.new_session(),
    }
    local targets = {
      { title = "SharedJSContext", url = "https://steamloopback.host/index.html",
        webSocketDebuggerUrl = shared_ws },
      { title = "Welcome to Steam", url = "https://store.steampowered.com/",
        webSocketDebuggerUrl = store_ws },
      { title = "Steam Community", url = "https://steamcommunity.com/app/1868140?tab=news",
        webSocketDebuggerUrl = comm_ws },
    }
    local fired_ws = nil
    local probe_order = {}
    local ok, reason = s:_fire_on_top("window.__lumenOpenOverlay&&window.__lumenOpenOverlay()", {
      list_targets = function() return targets end,
      get_port = function() return 8080 end,
      evaluate = function(_, ws)
        if ws == shared_ws then
          return '{"pathname":"/browser/","url":"https://steamcommunity.com/app/1868140/"}'
        end
        probe_order[#probe_order + 1] = ws
        fired_ws = ws
        return "fired"
      end,
    })
    assert_true(ok == true and reason == "webview" and fired_ws == comm_ws,
      "browser route with two visible webviews targets the one matching MainWindowBrowserManager.m_URL")
    assert_true(#probe_order == 1 and probe_order[1] == comm_ws,
      "matching URL webview is probed first before background Store webview")
    assert_true(#shell_sock.sent == 0,
      "shell is not opened when the matching browser webview accepts the overlay")
  end

  -- 3a) Main window on /browser/ while Store webview is still unready (e.g.
  --     navigating or injecting on startup) -> MUST fail closed as "uncertain"
  --     and NEVER open behind the Store webview in the Steam shell.
  do
    local s = injector.new({ channels = {}, registry = {} })
    local shared_ws = "ws://localhost:8080/devtools/page/shared-unready"
    local store_ws = "ws://localhost:8080/devtools/page/store-unready"
    local shell_ws = "ws://localhost:8080/devtools/page/shell-unready"
    local shared_sock, shell_sock = fake_sock(), fake_sock()
    s.conns[shared_ws] = {
      ws_url = shared_ws, title = "SharedJSContext",
      url = "https://steamloopback.host/index.html",
      sock = shared_sock, session = cdp.new_session(),
    }
    s.conns[shell_ws] = {
      ws_url = shell_ws, title = "Steam", url = "about:blank?browserType=4",
      browser_target = false, injected = true,
      sock = shell_sock, session = cdp.new_session(),
    }
    local targets = {
      { title = "SharedJSContext", url = "https://steamloopback.host/index.html",
        webSocketDebuggerUrl = shared_ws },
      { title = "Welcome to Steam", url = "https://store.steampowered.com/",
        webSocketDebuggerUrl = store_ws },
    }
    local ok, reason = s:_fire_on_top("window.__lumenShowChangelog&&window.__lumenShowChangelog()", {
      list_targets = function() return targets end,
      get_port = function() return 8080 end,
      evaluate = function(_, ws)
        if ws == shared_ws then
          return '{"pathname":"/browser/","url":"https://store.steampowered.com/"}'
        end
        return "unready"
      end,
    })
    assert_true(ok == false and reason == "uncertain" and #shell_sock.sent == 0,
      "on /browser/ with an unready Store webview, relay fails closed instead of opening behind Store")
  end

  -- 3b) Main window on /browser/ when every webview explicitly reports hidden
  --     (none covering the shell) -> falls back cleanly to Steam shell.
  do
    local s = injector.new({ channels = {}, registry = {} })
    local shared_ws = "ws://localhost:8080/devtools/page/shared-fallback"
    local store_ws = "ws://localhost:8080/devtools/page/store-hidden"
    local shell_ws = "ws://localhost:8080/devtools/page/shell-fallback"
    local shared_sock, shell_sock = fake_sock(), fake_sock()
    s.conns[shared_ws] = {
      ws_url = shared_ws, title = "SharedJSContext",
      url = "https://steamloopback.host/index.html",
      sock = shared_sock, session = cdp.new_session(),
    }
    s.conns[shell_ws] = {
      ws_url = shell_ws, title = "Steam", url = "about:blank?browserType=4",
      browser_target = false, injected = true,
      sock = shell_sock, session = cdp.new_session(),
    }
    local targets = {
      { title = "SharedJSContext", url = "https://steamloopback.host/index.html",
        webSocketDebuggerUrl = shared_ws },
      { title = "Welcome to Steam", url = "https://store.steampowered.com/",
        webSocketDebuggerUrl = store_ws },
    }
    local ok, reason = s:_fire_on_top("window.__lumenOpenOverlay&&window.__lumenOpenOverlay()", {
      list_targets = function() return targets end,
      get_port = function() return 8080 end,
      evaluate = function(_, ws)
        if ws == shared_ws then
          return '{"pathname":"/browser/","url":"https://store.steampowered.com/"}'
        end
        return "hidden"
      end,
    })
    assert_true(ok == true and reason == "shell" and #shell_sock.sent == 1,
      "on /browser/ when all webviews report hidden, overlay falls back cleanly to Steam shell")
  end
end

print("test_inject: ALL PASS")
