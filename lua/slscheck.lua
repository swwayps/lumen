-- slscheck: backend for the "slsteam-moon not loaded" warning and diagnostics.
--
-- Exposes two RPCs (registered into the CDP dispatch registry by register()),
-- each returning a JSON string per the callServerMethod convention:
--   GetSlsLoaded()   -> {success, loaded}   is SLSsteam.so mapped into Steam?
--   RunSlsDiagnose() -> {success[, error, terminal]}  open a terminal + diagnose.sh
--
-- The menu (menu/13-sls-check.js) calls GetSlsLoaded the moment the moon button
-- anchors; if slsteam-moon didn't inject, the menubar pill stays expanded in red
-- and clicking it opens a modal explaining how to check the Steam shortcut and
-- offering the Diagnose action (RunSlsDiagnose) to collect logs for a GitHub
-- Issue.
--
-- Detection lives in proc.lib_mapped (a /proc/<pid>/maps scan of the running
-- `steam` client). The terminal-launch machinery is reused verbatim from
-- about.lua so a single implementation covers "Update All" and diagnostics.
local json = require("json")
local proc = require("proc")
local about = require("about")
local privatefs = require("privatefs")

local slscheck = {}

-- The main Steam client process (comm, exact) and the library we look for in
-- its address space. slsteam-moon loads via LD_AUDIT at preinit, so by the time
-- the moon button anchors it is definitely mapped if the session is injected.
slscheck.STEAM_COMM = "steam"
slscheck.LIB_NEEDLE = "SLSsteam.so"

-- Diagnostics collector script served from the luatools-moon main branch.
slscheck.DIAGNOSE_URL =
  "https://raw.githubusercontent.com/swwayps/luatools-moon/main/diagnose.sh"

-- Single-quote a token for safe POSIX-shell interpolation.
local function shq(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

-- is_loaded(opts) -> boolean. opts.mapped is injectable for tests; by default it
-- scans /proc for SLSsteam.so in the running `steam` process.
function slscheck.is_loaded(opts)
  opts = opts or {}
  local mapped = opts.mapped
    or function() return proc.lib_mapped(slscheck.STEAM_COMM, slscheck.LIB_NEEDLE) end
  return mapped() and true or false
end

-- get_loaded(opts) -> JSON string {success=true, loaded=<bool>}.
function slscheck.get_loaded(opts)
  return json.encode({ success = true, loaded = slscheck.is_loaded(opts) })
end

-- The bash script the terminal runs: fetch + run diagnose.sh and keep the
-- window open afterwards so the user can copy the uploaded log link for a
-- GitHub Issue. No user-controlled input is interpolated (the URL is a
-- constant), so this is injection-safe.
function slscheck.diagnose_script(url)
  local run = "curl -fsSL " .. shq(url) .. " | bash"
  return table.concat({
    "#!/usr/bin/env bash",
    "set -u",
    'echo "luatools-moon diagnostics"',
    "echo",
    run,
    "status=$?",
    "echo",
    'if [ "$status" -ne 0 ]; then',
    '  echo "Diagnostics could not finish (exit $status). Check your internet connection."',
    "fi",
    'read -rp "Press Enter to close this window… " _',
    "",
  }, "\n")
end

-- run_diagnose(opts) -> table {success[, error, terminal]}. opts (injectable for
-- tests): which (PATH probe), write_file, spawn, tmp_path. Reuses about.lua's
-- terminal detection + detached-launch helpers.
function slscheck.run_diagnose(opts)
  opts = opts or {}
  local which = opts.which or function(bin)
    local f = io.popen("command -v " .. shq(bin) .. " 2>/dev/null", "r")
    if not f then return false end
    local out = f:read("*a") or ""
    f:close()
    return out:gsub("%s+", "") ~= ""
  end
  local write_file = opts.write_file or privatefs.write_script
  local spawn = opts.spawn or function(cmd) return os.execute(cmd) end

  local term = about.detect_terminal(which)
  if not term then
    return {
      success = false,
      error = "No terminal emulator found. Run diagnostics manually: "
        .. "curl -fsSL " .. slscheck.DIAGNOSE_URL .. " | bash",
    }
  end

  local script = opts.tmp_path or privatefs.temp_script_path("lumen-diagnose")
  if not script then
    return { success = false, error = "Could not create a private working directory." }
  end
  if not write_file(script, slscheck.diagnose_script(slscheck.DIAGNOSE_URL)) then
    return { success = false, error = "Could not write the diagnostics script." }
  end

  spawn(about.build_command(about.launch_argv(term, script)))
  return { success = true, terminal = term.bin }
end

-- register(registry): install GetSlsLoaded / RunSlsDiagnose. Args from the
-- dispatcher are ignored (both are parameterless).
function slscheck.register(registry)
  registry.GetSlsLoaded = function() return slscheck.get_loaded() end
  registry.RunSlsDiagnose = function() return json.encode(slscheck.run_diagnose()) end
  return registry
end

return slscheck
