-- Native Steam restart RPC. Kept in Lumen so it works in both full-plugin and
-- --noplugin installs, always relaunching through slsteam-moon's wrapper.
local json = require("json")

local steamrestart = {}

local function shell_quote(value)
  return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

function steamrestart.build_command(helper_path)
  local quoted = shell_quote(helper_path)
  -- Escape Steam's systemd user unit cgroup (KillMode=control-group kills
  -- nohup children the instant Steam exits) while keeping the desktop session.
  return "if [ -S \"${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/bus\" ]"
    .. " && command -v systemd-run >/dev/null 2>&1"
    .. " && systemd-run --user --collect --quiet -- bash " .. quoted
    .. " </dev/null >/dev/null 2>&1;"
    .. " then :; else nohup bash " .. quoted .. " </dev/null >/dev/null 2>&1 & fi"
end

function steamrestart.build_preflight_command(helper_path)
  return "bash " .. shell_quote(helper_path)
    .. " --check </dev/null >/dev/null 2>&1"
end

local function default_exists(path)
  local file = io.open(path, "rb")
  if not file then return false end
  file:close()
  return true
end

local function command_succeeded(result)
  return result == true or result == 0
end

function steamrestart.restart(deps)
  deps = deps or {}
  local lua_dir = deps.lua_dir or os.getenv("LUMEN_LUA_DIR") or "lua"
  local helper_path = lua_dir .. "/restart_steam.sh"
  local exists = deps.exists or default_exists
  if not exists(helper_path) then
    return false, "restart helper not found: " .. helper_path
  end

  local preflight = deps.preflight or function(path)
    return command_succeeded(os.execute(
      steamrestart.build_preflight_command(path)))
  end
  local checked, available = pcall(preflight, helper_path)
  if not checked or available ~= true then
    return false, "injected launcher not available"
  end

  local spawn = deps.spawn or os.execute
  local called, result = pcall(spawn, steamrestart.build_command(helper_path))
  if called and command_succeeded(result) then return true end
  return false, "could not start restart helper"
end

local function read_cef_session_id()
  local home = os.getenv("HOME")
  if not home or home == "" then return nil end
  local file = io.open(home .. "/.local/share/Lumen/cef_port", "rb")
  if not file then return nil end
  local content = file:read("*a")
  file:close()
  if not content or content == "" then return nil end
  local trimmed = content:gsub("^%s+", ""):gsub("%s+$", "")
  if trimmed == "" then return nil end
  return trimmed
end

function steamrestart.register(registry, deps)
  local now = deps and deps.now or os.time
  local session_id = deps and deps.session_id or read_cef_session_id
  local restart_guard_until = 0
  local restart_session_id = nil
  registry.RestartSteam = function()
    local started_at = now()
    local cur_session = session_id()
    -- If a new Steam client instance has already booted and published a fresh
    -- cef_port contract (different owner pid/start), the previous restart is
    -- finished and should not block a subsequent Save & Restart.
    if restart_session_id and cur_session and cur_session ~= restart_session_id then
      restart_guard_until = 0
      restart_session_id = nil
    end
    if started_at < restart_guard_until then
      return json.encode({
        success = false,
        error = "Steam restart already in progress",
      })
    end
    local ok, err = steamrestart.restart(deps)
    if ok then
      restart_guard_until = started_at + 60
      restart_session_id = cur_session
    end
    local response = { success = ok == true }
    if not ok then response.error = tostring(err) end
    return json.encode(response)
  end
  return registry
end

return steamrestart
