-- Regression coverage for slsteam-moon notifications in Steam's Gamepad UI.
-- Run: LUMEN_LUA_DIR=lua ./bin/lumen --test tools/test_gamepad_notify.lua

package.path = "lua/?.lua;" .. package.path

local json = require("json")
local cdp = require("cdp")
local injector = require("injector")
local queue = require("notifyqueue")

local failures = 0
local function check(name, cond)
  if cond then print("ok:   " .. name)
  else print("FAIL: " .. name); failures = failures + 1 end
end

-- Detect the Steam UI mode, never a distribution name. This covers SteamOS,
-- Bazzite, ChimeraOS and ordinary Big Picture sessions using the same client.
check("Steam Big Picture title is Gamepad UI",
  injector.targets_have_gamepad_ui({
    { title = "Steam Big Picture Mode", url = "https://steamloopback.host/" },
  }))
check("IN_GAMEPADUI target is Gamepad UI",
  injector.targets_have_gamepad_ui({
    { title = "Steam", url = "https://steamloopback.host/?IN_GAMEPADUI=true" },
  }))
check("IN_GAMESCOPE target is Gamepad UI",
  injector.targets_have_gamepad_ui({
    { title = "Steam", url = "https://steamloopback.host/?IN_GAMESCOPE=true" },
  }))
check("desktop shell is not Gamepad UI",
  not injector.targets_have_gamepad_ui({
    { title = "Steam", url = "https://steamloopback.host/?browserType=4" },
    { title = "SharedJSContext", url = "https://steamloopback.host/routes/steamweb" },
  }))
check("Big Picture shell marks the Steam UI ready",
  injector.targets_ui_ready({
    { title = "Steam Big Picture Mode", url = "about:blank?browserType=4" },
  }))
check("Quick Access popup marks the Steam UI ready",
  injector.targets_ui_ready({
    { title = "QuickAccess_uid2", url = "about:blank?browserviewpopup=1" },
  }))
check("SharedJSContext alone is not a ready shell",
  not injector.targets_ui_ready({
    { title = "SharedJSContext", url = "https://steamloopback.host/routes/steamweb" },
  }))
-- The menu bundle is desktop-only, so Big Picture is not a menu shell even
-- though it IS Gamepad UI (the toast checks above still route there).
check("the desktop shell is the visible menu shell",
  injector.is_menu_shell_title("Steam"))
check("Big Picture is not a visible menu shell",
  not injector.is_menu_shell_title("Steam Big Picture Mode"))
check("SharedJSContext is not a visible menu shell",
  not injector.is_menu_shell_title("SharedJSContext"))

-- Localized Big Picture titles and unlocalized Gamepad UI popups (all 32 locales)
check("Portuguese Big Picture title is Gamepad UI and marks UI ready",
  injector.targets_have_gamepad_ui({
    { title = "Modo Big Picture do Steam", url = "about:blank?browserType=4" },
  }) and injector.targets_ui_ready({
    { title = "Modo Big Picture do Steam", url = "about:blank?browserType=4" },
  }))
check("German Big-Picture title is Gamepad UI",
  injector.targets_have_gamepad_ui({
    { title = "Big-Picture-Modus", url = "about:blank?browserType=4" },
  }))
check("QuickAccess_ popup detects Gamepad UI in non-Latin locales (e.g. Russian/CJK)",
  injector.targets_have_gamepad_ui({
    { title = "Режим Big Picture", url = "about:blank?browserType=4" },
    { title = "QuickAccess_uid2", url = "about:blank?browserviewpopup=1" },
  }))
check("MainMenu_ popup detects Gamepad UI regardless of shell title",
  injector.targets_have_gamepad_ui({
    { title = "Steam 大屏幕模式", url = "about:blank?browserType=4" },
    { title = "MainMenu_uid1", url = "about:blank?browserviewpopup=1" },
  }))
check("Store page mentioning Big Picture in title is NOT Gamepad UI",
  not injector.targets_have_gamepad_ui({
    { title = "Big Picture Simulator on Steam", url = "https://store.steampowered.com/app/12345" },
  }))

-- Gamescope SP BPM uses browserType=4 just like the desktop shell, so the
-- desktop-only menu channel must NEVER route into SP BPM.
do
  local menu_assets = { js = { "menu" } }
  local channels = {
    { titles = { ["Steam"] = true }, empty_title_urls = { "browserType=4" },
      desktop_only = true, assets = menu_assets },
  }
  local gamescope_targets = {
    { title = "Modo Big Picture do Steam", url = "about:blank?browserType=4",
      webSocketDebuggerUrl = "ws://127.0.0.1:8080/devtools/page/bpm" },
    { title = "QuickAccess_uid2", url = "about:blank?browserviewpopup=1",
      webSocketDebuggerUrl = "ws://127.0.0.1:8080/devtools/page/qa" },
  }
  local routed_bpm = injector.route_targets_with_recovery(gamescope_targets, channels)
  check("Gamescope SP BPM (browserType=4) does NOT receive desktop menu bundle",
    #routed_bpm == 0)
  check("is_menu_shell_target rejects localized SP BPM even with browserType=4",
    not injector.is_menu_shell_target("Modo Big Picture do Steam", "about:blank?browserType=4"))

  local desktop_restart_targets = {
    { title = "", url = "about:blank?browserType=4",
      webSocketDebuggerUrl = "ws://127.0.0.1:8080/devtools/page/desk" },
  }
  local routed_desk = injector.route_targets_with_recovery(desktop_restart_targets, channels)
  check("Desktop shell with empty title after RestartJSContext still receives menu bundle",
    #routed_desk == 1 and routed_desk[1].target.webSocketDebuggerUrl == "ws://127.0.0.1:8080/devtools/page/desk")
  check("is_menu_shell_target accepts empty-title desktop shell with browserType=4",
    injector.is_menu_shell_target("", "about:blank?browserType=4"))
end

local valid = queue.decode_event(json.encode({
  version = 1,
  created_ms = 100000,
  title = "SLSsteam-moon",
  body = "Ready",
  timeout_ms = 10000,
}), 105000)
check("fresh queue event is accepted",
  valid and valid.title == "SLSsteam-moon" and valid.body == "Ready")
check("timeout is preserved", valid and valid.timeout_ms == 10000)

check("stale queue event is rejected",
  queue.decode_event(json.encode({
    version = 1, created_ms = 1000, title = "x", body = "y", timeout_ms = 10000,
  }), 200000) == nil)
check("future-dated queue event is rejected",
  queue.decode_event(json.encode({
    version = 1, created_ms = 300000, title = "x", body = "y", timeout_ms = 10000,
  }), 200000) == nil)
check("oversized body is rejected",
  queue.decode_event(json.encode({
    version = 1, created_ms = 100000, title = "x", body = string.rep("z", 5000), timeout_ms = 10000,
  }), 105000) == nil)
check("invalid timeout is rejected",
  queue.decode_event(json.encode({
    version = 1, created_ms = 100000, title = "x", body = "y", timeout_ms = -1,
  }), 105000) == nil)
check("malformed JSON is rejected", queue.decode_event("not json", 105000) == nil)

-- drain() consumes only complete *.json files, returns valid events in stable
-- filename order, removes stale/invalid files, and leaves producer temp files.
local dir = "/tmp/lumen-notify-test-" .. tostring(math.random(100000, 999999))
lfs = require("lfs")
lfs.mkdir(dir)
local function write(name, body)
  local f = assert(io.open(dir .. "/" .. name, "wb")); f:write(body); f:close()
end
write("event-2.json", json.encode({
  version = 1, created_ms = 100000, title = "second", body = "b", timeout_ms = 10000,
}))
write("event-1.json", json.encode({
  version = 1, created_ms = 100000, title = "first", body = "a", timeout_ms = 10000,
}))
write("event-stale.json", json.encode({
  version = 1, created_ms = 1, title = "stale", body = "x", timeout_ms = 10000,
}))
write(".event-partial.tmp", "{")
local drained = queue.drain(dir, 200000)
check("drain returns complete fresh events", #drained == 2)
check("drain uses stable filename order",
  drained[1] and drained[1].title == "first" and drained[2].title == "second")
check("drain removes consumed event", lfs.attributes(dir .. "/event-1.json") == nil)
check("drain removes rejected event", lfs.attributes(dir .. "/event-stale.json") == nil)
check("drain leaves producer temp file", lfs.attributes(dir .. "/.event-partial.tmp") ~= nil)
os.remove(dir .. "/.event-partial.tmp")
lfs.rmdir(dir)

if failures > 0 then
  error(tostring(failures) .. " check(s) failed")
end
print("ALL PASS")
