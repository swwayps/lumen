-- Run: lua5.4 tools/test_cdp.lua
package.path = "lua/?.lua;" .. package.path
local cdp = require("cdp")
local json = require("json")

local function assert_true(c, m) if not c then error("FAIL: " .. (m or "")) end end

-- Shared target fixture for the routing test: one shell target (matched by
-- title) and one store web view (matched by URL fragment).
local SAMPLE = {
  { title = "SharedJSContext", webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/B" },
  { title = "Steam Store", url = "https://store.steampowered.com/app/1",
    webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/D" },
}

-- 1. find_shared_js_context picks the target whose title is SharedJSContext.
do
  local targets = {
    { title = "Steam", webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/A" },
    { title = "SharedJSContext", webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/B" },
    { title = "Friends", webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/C" },
  }
  local t = cdp.find_shared_js_context(targets)
  assert_true(t ~= nil, "found a target")
  assert_true(t.webSocketDebuggerUrl:match("/page/B$") ~= nil, "picked SharedJSContext")
end

-- Browser-view identity must survive routing so the injector can probe initial
-- document visibility natively after a context reload (the first JS event can
-- race Runtime.addBinding and be lost).
do
  local routed = cdp.route_targets(SAMPLE, {
    {urls={"store.steampowered.com"}, browser=true, assets={js={"menu"}}},
  })
  assert_true(#routed == 1 and routed[1].browser == true,
    "browser identity is preserved for native visibility probing")
end

-- 2. returns nil when there's no SharedJSContext yet (boot race).
do
  local t = cdp.find_shared_js_context({ { title = "Steam" } })
  assert_true(t == nil, "nil when absent")
end

-- 3. build_command produces an id'd CDP command and increments ids.
do
  local s = cdp.new_session()
  local c1 = s:build_command("Runtime.enable")
  local c2 = s:build_command("Runtime.evaluate", { expression = "1+1" })
  assert_true(c1:match('"id":1') ~= nil, "first id is 1")
  assert_true(c1:match('"method":"Runtime%.enable"') ~= nil, "method present")
  assert_true(c2:match('"id":2') ~= nil, "id increments")
  assert_true(c2:match('"expression":"1%+1"') ~= nil, "params present")
end

-- Flattened browser-target sessions carry `sessionId` at the top level. Lumen
-- uses those sessions to pause each newly-created Steam renderer, install the
-- theme hook/provider, and only then let it run.
do
  local s = cdp.new_session()
  local command = json.decode(s:build_command("Fetch.enable", {patterns={}}, "SESSION-1"))
  assert_true(command.sessionId == "SESSION-1",
    "commands can target a flattened child session")
  local event = cdp.parse_message('{"method":"Fetch.requestPaused","sessionId":"SESSION-1","params":{"requestId":"r"}}')
  assert_true(event.session_id == "SESSION-1",
    "flattened events preserve their child session identity")
  local result = cdp.parse_message('{"id":7,"sessionId":"SESSION-1","result":{}}')
  assert_true(result.session_id == "SESSION-1",
    "flattened command results preserve their child session identity")
end

-- 4. parse_message classifies results vs events.
do
  local r = cdp.parse_message('{"id":1,"result":{"ok":true}}')
  assert_true(r.kind == "result" and r.id == 1, "classifies result")
  local e = cdp.parse_message('{"method":"Runtime.executionContextCreated","params":{}}')
  assert_true(e.kind == "event" and e.method == "Runtime.executionContextCreated", "classifies event")
end

-- 5. route_targets passes through a channel's `control` flag (generic; used to
--    tag special-purpose connections).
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

-- ── origin matching (exact host, https only) ────────────────────────────────
-- Channels used to be matched with a plain substring search over the target
-- URL, so any navigable page whose URL merely CONTAINED "store.steampowered.com"
-- (e.g. https://attacker.example/?ref=store.steampowered.com) was handed the
-- privileged CDP binding. Matching is now host-exact and https-only.

-- 6. parse_origin splits an https URL into a lowercased host and a path.
do
  local host, path = cdp.parse_origin("https://Store.SteamPowered.com/app/1?x=2#y")
  assert_true(host == "store.steampowered.com", "host lowercased")
  assert_true(path == "/app/1", "path without query/fragment")
  local h2, p2 = cdp.parse_origin("https://steamcommunity.com")
  assert_true(h2 == "steamcommunity.com" and p2 == "/", "empty path becomes /")
end

-- 7. parse_origin rejects non-https, userinfo and malformed input.
do
  assert_true(cdp.parse_origin("http://store.steampowered.com/") == nil, "rejects http")
  assert_true(cdp.parse_origin("ws://store.steampowered.com/") == nil, "rejects ws")
  assert_true(cdp.parse_origin("https://store.steampowered.com@evil.example/") == nil,
    "rejects userinfo")
  assert_true(cdp.parse_origin("data:text/html,<b>") == nil, "rejects data URL")
  assert_true(cdp.parse_origin(nil) == nil, "rejects nil")
end

-- 8. origin_matches requires an exact host, not a substring.
do
  local origins = { { host = "store.steampowered.com" }, { host = "steamcommunity.com" } }
  assert_true(cdp.origin_matches("https://store.steampowered.com/app/1", origins),
    "exact host matches")
  assert_true(not cdp.origin_matches("https://attacker.example/?ref=store.steampowered.com",
    origins), "query-string lookalike rejected")
  assert_true(not cdp.origin_matches("https://store.steampowered.com.evil.example/", origins),
    "suffix lookalike rejected")
  assert_true(not cdp.origin_matches("https://evilstore.steampowered.com/", origins),
    "prefixed host rejected")
  assert_true(not cdp.origin_matches("http://store.steampowered.com/", origins),
    "http rejected even on the right host")
end

-- 9. origin_matches honours an optional path_prefix on segment boundaries.
do
  local offers = { { host = "store.steampowered.com",
                     path_prefix = "/marketingmessages/list" } }
  assert_true(cdp.origin_matches("https://store.steampowered.com/marketingmessages/list",
    offers), "exact path matches")
  assert_true(cdp.origin_matches("https://store.steampowered.com/marketingmessages/list/",
    offers), "trailing slash matches")
  assert_true(not cdp.origin_matches("https://store.steampowered.com/marketingmessages/listing",
    offers), "sibling path with shared prefix rejected")
  assert_true(not cdp.origin_matches("https://store.steampowered.com/app/1", offers),
    "unrelated path rejected")
end

-- 10. select_targets / route_targets take origin specs, and a lookalike URL is
--     routed to no channel at all.
do
  local targets = {
    { title = "Steam Store", url = "https://store.steampowered.com/app/1",
      webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/D" },
    { title = "Evil", url = "https://attacker.example/?ref=store.steampowered.com",
      webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/E" },
  }
  local channels = {
    { origins = { { host = "store.steampowered.com" } }, assets = { js = { "x" } } },
  }
  local routed = cdp.route_targets(targets, channels)
  assert_true(#routed == 1, "only the genuine store target routed")
  assert_true(routed[1].target.webSocketDebuggerUrl:match("/page/D$") ~= nil,
    "routed target is the store page")
end

-- 11. route_targets carries a channel's `remote` flag so the caller can apply a
--     reduced registry to contexts that host remote content.
do
  local channels = {
    { origins = { { host = "store.steampowered.com" } }, remote = true, assets = {} },
    { titles = { ["SharedJSContext"] = true }, assets = {} },
  }
  local routed = cdp.route_targets(SAMPLE, channels)
  local store, shell
  for _, r in ipairs(routed) do
    if r.target.title == "Steam Store" then store = r end
    if r.target.title == "SharedJSContext" then shell = r end
  end
  assert_true(store ~= nil and store.remote == true, "remote flag set on web view")
  assert_true(shell ~= nil and shell.remote ~= true, "shell channel is not remote")
end
-- 12. composing theme assets reach every target without mutating/duplicating
-- the base channel assets across repeated discovery passes.
do
  local base = { js = { "menu" }, css = {} }
  local channels = {
    { urls = { "store.steampowered.com" }, assets = base },
    { titles = { ["SharedJSContext"] = true }, control = true },
    { all = true, compose = true, assets = {
      js = { "theme" }, deferred_js = { "compiled-popup-theme" }, css = {}
    } },
  }
  local first = cdp.route_targets(SAMPLE, channels)
  local second = cdp.route_targets(SAMPLE, channels)
  assert_true(#base.js == 1, "base assets are not mutated")
  for _, routed in ipairs({first, second}) do
    for _, r in ipairs(routed) do
      assert_true(#r.assets.js == (r.target.title == "Steam Store" and 2 or 1),
        "theme composed exactly once")
      assert_true(#r.assets.deferred_js == 1
          and r.assets.deferred_js[1] == "compiled-popup-theme",
        "deferred theme assets survive composing without entering the immediate bundle")
    end
  end
end

-- 13. Recent Steam data: browser targets can be routed by title pattern even
-- when /json exposes no store/community URL.
do
  local targets = {{title="data:text/html,&lt;body&gt;", url="data:text/html,%3Cbody%3E",
    webSocketDebuggerUrl="ws://localhost/devtools/page/data"}}
  local routed = cdp.route_targets(targets, {{title_patterns={"^data:text/html"},assets={js={"menu"}}}})
  assert_true(#routed == 1 and routed[1].assets.js[1] == "menu", "data browser routed")
end

-- 14. Main shell is routable before its title becomes "Steam" after a context
-- restart, using the stable browserType=4 URL flag.
do
  local targets = {{title="",url="about:blank?createflags=274&browserType=4&w=1280",
    webSocketDebuggerUrl="ws://localhost/devtools/page/shell"}}
  local routed = cdp.route_targets(targets, {{titles={Steam=true},urls={"browserType=4"},assets={js={"menu"}}}})
  assert_true(#routed == 1, "untitled main shell routed")
end

-- 15. Composing a theme channel onto a Store channel preserves anonymous_web
-- and propagates bypass_csp in both directions.
do
  local vp = function() return "body{}", "text/css" end
  local targets = {{
    title = "Steam Store",
    url = "https://store.steampowered.com/app/440",
    webSocketDebuggerUrl = "ws://localhost/devtools/page/store",
  }}
  local routed = cdp.route_targets(targets, {
    { urls = { "store.steampowered.com" }, assets = { js = { "menu" }, anonymous_web = true } },
    { all = true, compose = true, assets = { css = { "theme" }, bypass_csp = true, virtual_provider = vp } },
  })
  assert_true(#routed == 1, "store target routed once")
  assert_true(routed[1].assets.anonymous_web == true, "anonymous_web survives theme composition")
  assert_true(routed[1].assets.bypass_csp == true, "bypass_csp propagates from composed theme channel")
  assert_true(routed[1].assets.virtual_provider == vp, "virtual_provider attaches from composed theme channel")

  local routed_base_csp = cdp.route_targets(targets, {
    { urls = { "store.steampowered.com" }, assets = { js = { "menu" }, bypass_csp = true } },
    { all = true, compose = true, assets = { css = { "theme" } } },
  })
  assert_true(routed_base_csp[1].assets.bypass_csp == true, "base bypass_csp survives composition")
end

-- 16. Composing channels skip non-page targets (service_worker, worker) and
-- propagate document-start theme bootstraps (webkit_early_js, shared_reload_*).
do
  local targets = {
    { title = "Steam Store", type = "page", url = "https://store.steampowered.com/",
      webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/store" },
    { title = "SW", type = "service_worker", url = "https://store.steampowered.com/sw.js",
      webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/sw" },
    { title = "Worker", type = "worker", url = "https://steamloopback.host/worker.js",
      webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/worker" },
  }
  local routed = cdp.route_targets(targets, {
    { all = true, compose = true, assets = {
      js = { "theme" },
      webkit_early_js = "/* early webkit */",
      shared_reload_guard_js = "/* guard */",
      shared_reload_theme_js = "/* popup */",
    } },
  })
  assert_true(#routed == 1 and routed[1].target.title == "Steam Store",
    "compose skips service_worker and worker targets")
  assert_true(routed[1].assets.webkit_early_js == "/* early webkit */"
      and routed[1].assets.shared_reload_guard_js == "/* guard */"
      and routed[1].assets.shared_reload_theme_js == "/* popup */",
    "compose propagates document-start theme bootstraps")
end

-- 17. Composing a custom theme channel (Steam-WebKit + webkit_early_js) onto a
-- Store app channel preserves luatools.js, lumen_menu.js, polyfill, and CSS.
do
  local vp = function() return "body{}", "text/css" end
  local store_assets = {
    polyfill = true,
    css = { "/* luatools.css */" },
    js = { "/* luatools.js */", "/* lumen_menu.js */" },
  }
  local targets = {
    {
      title = "Team Fortress 2 on Steam",
      type = "page",
      url = "https://store.steampowered.com/app/440/Team_Fortress_2/",
      webSocketDebuggerUrl = "ws://localhost:8080/devtools/page/store-app",
    },
  }
  local routed = cdp.route_targets(targets, {
    {
      origins = { { host = "store.steampowered.com" }, { host = "steamcommunity.com" } },
      remote = true,
      browser = true,
      assets = store_assets,
    },
    {
      all = true,
      compose = true,
      assets = {
        polyfill = nil,
        css = {},
        js = { "/* theme_bootstrap */" },
        webkit_early_js = "/* webkit_early_js */",
        virtual_provider = vp,
        bypass_csp = true,
      },
    },
  })
  assert_true(#routed == 1, "store app page routed once")
  assert_true(routed[1].remote == true and routed[1].browser == true,
    "store channel remote/browser flags preserved")
  assert_true(routed[1].assets.polyfill == true,
    "polyfill flag preserved when theme channel has polyfill=nil")
  assert_true(#routed[1].assets.css == 1 and routed[1].assets.css[1] == "/* luatools.css */",
    "base Store CSS preserved")
  assert_true(#routed[1].assets.js == 3
      and routed[1].assets.js[1] == "/* luatools.js */"
      and routed[1].assets.js[2] == "/* lumen_menu.js */"
      and routed[1].assets.js[3] == "/* theme_bootstrap */",
    "luatools.js and lumen_menu.js are preserved in order before theme bootstrap")
  assert_true(routed[1].assets.webkit_early_js == "/* webkit_early_js */"
      and routed[1].assets.virtual_provider == vp
      and routed[1].assets.bypass_csp == true,
    "theme WebKit early bootstrap, virtual_provider, and bypass_csp compose cleanly")
  assert_true(#store_assets.js == 2, "base store_assets table is not mutated")
end

print("test_cdp: ALL PASS")
