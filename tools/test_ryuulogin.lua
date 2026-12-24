package.path = "lua/?.lua;" .. package.path

local login = require("ryuulogin")
local failures = 0
local function check(name, condition)
  if condition then print("ok   " .. name)
  else print("FAIL " .. name); failures = failures + 1 end
end

local valid = "https://generator.ryuu.lol/login/discord"
check("R1 only the official Ryuu Discord authorize URL is accepted",
  login.safe_auth_url(valid) == valid)
check("R2 lookalike, query-tampered, and arbitrary URLs are rejected",
  login.safe_auth_url("https://generator.ryuu.lol.evil.invalid/login/discord") == nil
    and login.safe_auth_url("https://generator.ryuu.lol/login/discord?next=https://evil.invalid") == nil
    and login.safe_auth_url("http://generator.ryuu.lol/login/discord") == nil
    and login.safe_auth_url(valid .. "\r\nX-Inject: 1") == nil)

local windows = login.login_windows({
  { id = "ryuu-login", url = valid, webSocketDebuggerUrl = "ws://one" },
  { id = "discord-oauth", url = "https://discord.com/oauth2/authorize?redirect_uri=https%3A%2F%2Fgenerator.ryuu.lol%2Fcallback", webSocketDebuggerUrl = "ws://two" },
  { id = "discord-api-oauth", url = "https://discord.com/api/oauth2/authorize?redirect_uri=https%3A%2F%2Fgenerator.ryuu.lol%2Fcallback", webSocketDebuggerUrl = "ws://two-b" },
  { id = "ryuu-home", url = "https://generator.ryuu.lol/", webSocketDebuggerUrl = "ws://three" },
  { id = "unrelated-discord", url = "https://discord.com/channels/@me", webSocketDebuggerUrl = "ws://four" },
  { id = "unrelated-oauth", url = "https://discord.com/oauth2/authorize?redirect_uri=https%3A%2F%2Fdb.lua.tools%2Fcb", webSocketDebuggerUrl = "ws://five" },
})
check("R3 cleanup tracks only windows belonging to the Ryuu OAuth round trip", #windows == 4)

check("R4 has_landed_on_home detects generator.ryuu.lol/ and ignores /login and /callback",
  login.has_landed_on_home({ { url = "https://generator.ryuu.lol/" } }) == true
    and login.has_landed_on_home({ { url = "https://generator.ryuu.lol/login" } }) == false
    and login.has_landed_on_home({ { url = "https://generator.ryuu.lol/callback?code=abc" } }) == false
    and login.has_landed_on_home({ { url = "https://discord.com/oauth2/authorize" } }) == false)

local extracted = login.extract_session_cookie({ cookies = {
  { name = "session", domain = ".other.example", value = "wrong" },
  { name = "other", domain = ".ryuu.lol", value = "ignored" },
  { name = "session", domain = ".ryuu.lol", value = "eyJ.real.cookie" },
} })
check("R5 session cookie extraction targets ryuu.lol session cookie only",
  extracted == "eyJ.real.cookie")

local deletions = login.cookie_deletions({ cookies = {
  { name = "session", domain = ".ryuu.lol", path = "/", partitionKey = "pk" },
  { name = "cf", domain = "generator.ryuu.lol", path = "/" },
  { name = "steamLoginSecure", domain = "steamcommunity.com", path = "/" },
  { name = "sid", domain = ".discord.com", path = "/" },
} })
check("R6 cookie cleanup includes ryuu.lol and generator.ryuu.lol only", #deletions == 2)
check("R7 cookie deletion preserves exact domain, path, and partition key",
  deletions[1].name == "session" and deletions[1].domain == ".ryuu.lol"
    and deletions[1].path == "/" and deletions[1].partitionKey == "pk")

local origins = login.storage_origins()
check("R8 storage cleanup is an explicit generator.ryuu.lol allowlist",
  #origins == 1 and origins[1] == "https://generator.ryuu.lol")

if failures > 0 then os.exit(1) end
print("ALL RYUU LOGIN SECURITY CHECKS PASSED")
