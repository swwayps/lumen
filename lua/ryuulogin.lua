local ryuulogin = {}

ryuulogin.LOGIN_URL = "https://generator.ryuu.lol/login/discord"
ryuulogin.HOME_URL = "https://generator.ryuu.lol/"
ryuulogin.COOKIE_URLS = { "https://generator.ryuu.lol/", "https://ryuu.lol/" }

local RYUU_ORIGINS = {
  "https://generator.ryuu.lol",
}

local function urldecode(value)
  value = tostring(value or ""):gsub("+", " ")
  return (value:gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

local function origin_host(url)
  return tostring(url or ""):match("^https?://([^/%?#]+)")
end

local function discord_host(host)
  host = tostring(host or ""):lower()
  return host == "discord.com" or host:sub(-12) == ".discord.com"
end

local function ryuu_cookie_domain(domain)
  domain = tostring(domain or ""):lower():gsub("^%.", "")
  return domain == "ryuu.lol" or domain == "generator.ryuu.lol"
end

function ryuulogin.safe_auth_url(url)
  url = tostring(url or "")
  if url:find("[\r\n]") then return nil end
  if url ~= ryuulogin.LOGIN_URL then return nil end
  return url
end

function ryuulogin.login_windows(targets)
  local result = {}
  for _, target in ipairs(type(targets) == "table" and targets or {}) do
    if type(target) == "table" and target.webSocketDebuggerUrl then
      local url = tostring(target.url or "")
      local host = tostring(origin_host(url) or ""):lower()
      local ours = false
      if host == "generator.ryuu.lol" then
        ours = true
      elseif discord_host(host)
          and (url:match("^https://[^/]*discord%.com/oauth2/authorize")
            or url:match("^https://[^/]*discord%.com/api/oauth2/authorize")) then
        local decoded = urldecode(url)
        ours = decoded:find("generator.ryuu.lol", 1, true) ~= nil
      end
      if ours then result[#result + 1] = target end
    end
  end
  return result
end

function ryuulogin.has_landed_on_home(targets)
  for _, target in ipairs(type(targets) == "table" and targets or {}) do
    if type(target) == "table" then
      local url = tostring(target.url or "")
      local host = tostring(origin_host(url) or ""):lower()
      if host == "generator.ryuu.lol" then
        local path = url:match("^https?://[^/%?#]+(/[^%?#]*)") or "/"
        if path == "/" or path == "" then
          return true
        end
      end
    end
  end
  return false
end

function ryuulogin.extract_session_cookie(cookie_result)
  local cookies = type(cookie_result) == "table" and cookie_result.cookies or nil
  for _, cookie in ipairs(type(cookies) == "table" and cookies or {}) do
    if type(cookie) == "table"
        and cookie.name == "session"
        and ryuu_cookie_domain(cookie.domain)
        and type(cookie.value) == "string"
        and cookie.value ~= "" then
      return cookie.value
    end
  end
  return nil
end

function ryuulogin.cookie_deletions(cookie_result)
  local deletions = {}
  local cookies = type(cookie_result) == "table" and cookie_result.cookies or nil
  for _, cookie in ipairs(type(cookies) == "table" and cookies or {}) do
    if type(cookie) == "table"
        and ryuu_cookie_domain(cookie.domain)
        and type(cookie.name) == "string"
        and cookie.name ~= "" then
      local item = {
        name = cookie.name,
        domain = cookie.domain,
        path = type(cookie.path) == "string" and cookie.path or "/",
      }
      if cookie.partitionKey ~= nil then item.partitionKey = cookie.partitionKey end
      deletions[#deletions + 1] = item
    end
  end
  return deletions
end

function ryuulogin.storage_origins()
  local result = {}
  for index, origin in ipairs(RYUU_ORIGINS) do result[index] = origin end
  return result
end

return ryuulogin
