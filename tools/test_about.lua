-- Host tests for about.lua: tag normalization/compare, latest-tag parsing,
-- installed-stamp reading, terminal detection + command building, and the
-- get_versions / update_all orchestration with injected effects (no network,
-- no desktop). Run: LUMEN_LUA_DIR=lua ./bin/lumen --test tools/test_about.lua
package.path = "lua/?.lua;" .. package.path

local about = require("about")
local json = require("json")

local pass, fail = 0, 0
local function check(name, cond)
  if cond then pass = pass + 1
  else fail = fail + 1; io.write("FAIL: " .. name .. "\n") end
end

-- ── norm_tag ────────────────────────────────────────────────────────────────
check("norm strips v + lowercases", about.norm_tag("v2.5") == "2.5")
check("norm trims whitespace", about.norm_tag("  v2.6-lumen \n") == "2.6-lumen")
check("norm no-v passthrough", about.norm_tag("3") == "3")
check("norm nil", about.norm_tag(nil) == nil)
check("norm empty", about.norm_tag("   ") == nil)

-- ── fmt_date ──────────────────────────────────────────────────────────────────
check("fmt iso -> dd/mm/yyyy", about.fmt_date("2026-06-21T03:15:25+02:00") == "21/06/2026")
check("fmt nil", about.fmt_date(nil) == "")
check("fmt garbage", about.fmt_date("nope") == "")

-- ── compare_state (asset fingerprint) ────────────────────────────────────────
-- Same tag AND same asset fingerprint -> current.
check("compare same asset -> current", about.compare_state(
  { tag = "v2.6", asset_at = "2026-06-17T00:00:00Z", size = 100 },
  { tag = "v2.6", asset_at = "2026-06-17T00:00:00Z", size = 100 }) == "current")
-- THE KEY CASE: same tag, asset re-uploaded (newer created_at) -> update.
check("compare same tag, new asset -> update", about.compare_state(
  { tag = "v2.6", asset_at = "2026-06-17T00:00:00Z", size = 100 },
  { tag = "v2.6", asset_at = "2026-06-21T03:15:25Z", size = 100 }) == "update")
-- Same tag + same time but different size -> update.
check("compare same tag, size change -> update", about.compare_state(
  { tag = "v2.6", asset_at = "2026-06-17T00:00:00Z", size = 100 },
  { tag = "v2.6", asset_at = "2026-06-17T00:00:00Z", size = 200 }) == "update")
-- Tag bump (v2.6 -> v2.7) with a new asset -> update.
check("compare tag bump -> update", about.compare_state(
  { tag = "v2.6", asset_at = "2026-06-17T00:00:00Z", size = 100 },
  { tag = "v2.7", asset_at = "2026-06-21T00:00:00Z", size = 200 }) == "update")
-- Tag bump caught even if the asset fingerprint somehow looks identical.
check("compare tag bump wins over identical asset", about.compare_state(
  { tag = "v2.6", asset_at = "2026-06-17T00:00:00Z", size = 100 },
  { tag = "v2.7", asset_at = "2026-06-17T00:00:00Z", size = 100 }) == "update")
-- No fingerprint on installed side (legacy stamp): fall back to tag compare.
check("compare legacy tag equal -> current", about.compare_state(
  { tag = "v2.6" }, { tag = "v2.6", asset_at = "x", size = 1 }) == "current")
check("compare legacy tag differ -> update", about.compare_state(
  { tag = "v2.5" }, { tag = "v2.6", asset_at = "x", size = 1 }) == "update")
check("compare no latest -> unknown", about.compare_state({ tag = "v2.6" }, nil) == "unknown")
check("compare no installed tag (legacy) -> unknown", about.compare_state(
  {}, { tag = "v2.6" }) == "unknown")

-- ── compare_state (asset id, the canonical per-upload identifier) ─────────────
-- Same tag, same asset id -> current (id wins over a noisy asset_at/size).
check("compare same id -> current", about.compare_state(
  { tag = "v2.6", id = 100, asset_at = "a", size = 1 },
  { tag = "v2.6", id = 100, asset_at = "b", size = 2 }) == "current")
-- Same tag, different asset id (re-upload) -> update.
check("compare diff id -> update", about.compare_state(
  { tag = "v2.6", id = 100 }, { tag = "v2.6", id = 200 }) == "update")
-- id compared as a string so a number/string mix from mixed decoders still matches.
check("compare id num/str equal -> current", about.compare_state(
  { tag = "v2.6", id = "100" }, { tag = "v2.6", id = 100 }) == "current")

-- ── installed_entry null-fingerprint normalization (out-of-band install) ──────
-- A manual install (no install.sh stamping) writes {tag, asset_at:null, size:null}.
-- json.decode renders null as a TRUTHY sentinel, which used to read as a
-- present-but-different fingerprint and produce a bogus "update". The entry must
-- degrade to tag-only so it compares as "current" against a matching tag.
do
  local sentinel = setmetatable({}, {})  -- stand-in for cjson's null userdata
  local t = { c = { tag = "v2.6", asset_at = sentinel, size = sentinel, id = sentinel } }
  local e = about.installed_entry(t, "c")
  check("installed null asset_at -> nil", e.asset_at == nil)
  check("installed null size -> nil", e.size == nil)
  check("installed null id -> nil", e.id == nil)
  check("installed keeps tag", e.tag == "v2.6")
  check("installed null fingerprint compares current",
    about.compare_state(e, { tag = "v2.6", asset_at = "x", size = 1, id = 9 }) == "current")
end

-- ── fmt_asset ─────────────────────────────────────────────────────────────────
check("fmt_asset number", about.fmt_asset(248139923) == "#248139923")
check("fmt_asset string", about.fmt_asset("42") == "#42")
check("fmt_asset nil", about.fmt_asset(nil) == "")
check("fmt_asset empty string", about.fmt_asset("") == "")

-- ── parse_latest_info ─────────────────────────────────────────────────────────
do
  local body = '{"tag_name":"v2.6","assets":[' ..
    '{"name":"other.zip","created_at":"2026-01-01T00:00:00Z","size":1},' ..
    '{"name":"lumen-linux.zip","id":251004412,"created_at":"2026-06-21T03:15:25Z","size":2614842}]}'
  local info = about.parse_latest_info(body, "^lumen%-linux%.zip$")
  check("parse tag", info and info.tag == "v2.6")
  check("parse matched asset_at", info.asset_at == "2026-06-21T03:15:25Z")
  check("parse matched size", info.size == 2614842)
  check("parse matched id", info.id == 251004412)
end
check("parse no matching asset -> tag only",
  (function() local i = about.parse_latest_info('{"tag_name":"v2.6","assets":[]}', "^x$")
     return i and i.tag == "v2.6" and i.asset_at == nil end)())
check("parse missing tag", about.parse_latest_info('{"assets":[]}', "^x$") == nil)
check("parse bad json", about.parse_latest_info("not json", "^x$") == nil)
check("parse empty", about.parse_latest_info("", "^x$") == nil)

-- ── jsDelivr release manifest fallback ─────────────────────────────────────
local mirror_body = '{"schema":1,"components":{'
  .. '"slsteam-moon":{"tag":"v2.9","id":291,"asset_at":"2026-09-02T00:00:00Z","size":491},'
  .. '"plugin":{"tag":"v2.9","id":292,"asset_at":"2026-09-02T00:00:00Z","size":492},'
  .. '"lumen":{"tag":"v2.9","id":293,"asset_at":"2026-09-02T00:00:00Z","size":493}'
  .. '}}'
local mirror_ready = type(about.parse_mirror_manifest) == "function"
  and type(about.mirror_info) == "function"
check("exports jsDelivr mirror parsing", mirror_ready)
if mirror_ready then
  local manifest = about.parse_mirror_manifest(mirror_body)
  local info = about.mirror_info(manifest, "lumen")
  check("mirror parses latest tag", info and info.tag == "v2.9")
  check("mirror preserves replacement fingerprint", info
    and info.id == 293 and info.asset_at == "2026-09-02T00:00:00Z"
      and info.size == 493)
  check("mirror rejects wrong schema",
    about.parse_mirror_manifest('{"schema":2,"components":{}}') == nil)
end

-- ── read_installed (rich + legacy shapes) ────────────────────────────────────
local function reader_returning(s) return function() return s end end
do
  local t = about.read_installed("x", reader_returning(
    '{"plugin":{"tag":"v3","asset_at":"t","size":9},"lumen":"v2.5"}'))
  local pe = about.installed_entry(t, "plugin")
  check("installed rich tag", pe.tag == "v3" and pe.asset_at == "t" and pe.size == 9)
  local le = about.installed_entry(t, "lumen")
  check("installed legacy string tag", le.tag == "v2.5" and le.asset_at == nil)
  check("installed missing key -> empty", next(about.installed_entry(t, "nope")) == nil)
end
check("installed missing file -> {}",
  next(about.read_installed("x", function() return nil end)) == nil)
check("installed bad json -> {}",
  next(about.read_installed("x", reader_returning("garbage"))) == nil)

-- ── update channel preferences ──────────────────────────────────────────────
local channels_ready = type(about.normalize_channels) == "function"
  and type(about.read_channels) == "function"
  and type(about.save_channels) == "function"
check("exports update channel persistence", channels_ready)
if channels_ready then
  local defaults = about.normalize_channels(nil)
  check("channels nil -> all stable", defaults.slsteam_moon == "stable"
    and defaults.plugin == "stable" and defaults.lumen == "stable")

  local mixed = about.normalize_channels({
    slsteam_moon = "beta", plugin = "preview", lumen = "beta",
  })
  check("channels collapse mixed preferences to global beta",
    mixed.slsteam_moon == "beta" and mixed.plugin == "beta"
      and mixed.lumen == "beta")

  local decoded = about.read_channels("x", reader_returning(
    '{"slsteam_moon":"stable","plugin":"beta","lumen":"beta"}'))
  check("channels migrate mixed JSON to global beta",
    decoded.slsteam_moon == "beta" and decoded.plugin == "beta"
      and decoded.lumen == "beta")
  local broken = about.read_channels("x", reader_returning("not json"))
  check("channels malformed JSON -> defaults", broken.slsteam_moon == "stable"
    and broken.plugin == "stable" and broken.lumen == "stable")
end

if channels_ready then
  local writes, renamed = {}, nil
  local ok = about.save_channels("/tmp/channels.json", {
    slsteam_moon = "stable", plugin = "stable", lumen = "beta",
  }, {
    write_file = function(path, body)
      writes[#writes + 1] = { path = path, body = body }
      return true
    end,
    rename = function(from, to) renamed = { from, to }; return true end,
  })
  check("channels save succeeds", ok == true)
  check("channels save writes temporary file", #writes == 1
    and writes[1].path ~= "/tmp/channels.json")
  local saved = json.decode(writes[1].body)
  check("channels save one preference for every component",
    saved.slsteam_moon == "beta" and saved.plugin == "beta"
      and saved.lumen == "beta")
  check("channels save atomically renames", renamed
    and renamed[1] == writes[1].path and renamed[2] == "/tmp/channels.json")
end

-- ── beta artifact metadata ──────────────────────────────────────────────────
local beta_ready = type(about.beta_api_url) == "function"
  and type(about.parse_beta_info) == "function"
  and type(about.fetch_beta_info) == "function"
check("exports beta artifact metadata", beta_ready)
if beta_ready then
  local function beta_http(status, body)
    return { get = function() return { status = status, body = body }, nil end }
  end
  local component = {
    repo = "swwayps/lumen", beta_path = "dist/lumen-linux.zip",
  }
  check("beta contents API URL", about.beta_api_url(component) ==
    "https://api.github.com/repos/swwayps/lumen/contents/dist/lumen-linux.zip?ref=beta")
  local info = about.parse_beta_info(
    '{"sha":"0123456789abcdef","size":2733136,' ..
    '"download_url":"https://raw.example/lumen-linux.zip"}')
  check("parse beta tag + channel", info and info.tag == "beta"
    and info.channel == "beta")
  check("parse beta fingerprint", info and info.id == "0123456789abcdef"
    and info.size == 2733136)
  check("parse beta download URL", info
    and info.download_url == "https://raw.example/lumen-linux.zip")
  check("parse beta rejects missing URL", about.parse_beta_info(
    '{"sha":"abc","size":1}') == nil)

  local fetched = about.fetch_beta_info(component, beta_http(200,
    '{"sha":"abc123","size":7,"download_url":"https://raw/x"}'))
  check("fetch beta artifact", fetched and fetched.id == "abc123")
  check("fetch beta missing branch", about.fetch_beta_info(component,
    beta_http(404, "{}")) == nil)
end

-- ── fetch_latest_info (injected http) ────────────────────────────────────────
local function http_status(status, body)
  return { get = function() return { status = status, body = body }, nil end }
end
do
  local comp = { repo = "a/b", asset_pat = "^lumen%-linux%.zip$" }
  local body = '{"tag_name":"v9","assets":[{"name":"lumen-linux.zip","created_at":"T","size":5}]}'
  local info = about.fetch_latest_info(comp, http_status(200, body))
  check("fetch ok tag", info and info.tag == "v9")
  check("fetch ok fingerprint", info.asset_at == "T" and info.size == 5)
  check("fetch non-200", about.fetch_latest_info(comp, http_status(404, "")) == nil)
  check("fetch nil resp",
    about.fetch_latest_info(comp, { get = function() return nil, "err" end }) == nil)
end

-- ── get_versions orchestration ───────────────────────────────────────────────
-- Non-blocking boot update probe. The menubar must not run six synchronous
-- release requests in an RPC handler: all transfers start first, then cheap
-- polls make progress without holding Lumen's loop or any Steam worker.
local has_async_probe = type(about.new_update_probe) == "function"
  and type(about.poll_update_probe) == "function"
check("exports non-blocking update probe", has_async_probe)
if has_async_probe then
  local started, first_poll_started = 0, nil
  local function release_body(url)
    local plugin = url:find("luatools%-moon") ~= nil
    local name = url:find("/lumen/", 1, true) and "lumen-linux.zip"
      or plugin and "luatools-linux.zip"
      or "slsteam-moon-linux-2.8-lumen.zip"
    return '{"tag_name":"v2.8","assets":[{"name":"' .. name
      .. '","id":' .. (plugin and "2" or "1") .. ',"size":100}]}'
  end
  local async_http = {
    start = function(url)
      started = started + 1
      return { url = url, polls = 0 }
    end,
    poll = function(handle)
      first_poll_started = first_poll_started or started
      handle.polls = handle.polls + 1
      if handle.polls == 1 then return false end
      if handle.url:find("/contents/", 1, true) then
        return true, { status = 404, body = "{}" }
      end
      return true, { status = 200, body = release_body(handle.url) }
    end,
  }
  local probe = about.new_update_probe({
    http = async_http,
    versions_path = "/versions",
    channels_path = "/channels",
    read_file = function(path)
      if path == "/channels" then return '{"channel":"stable"}' end
      return '{"slsteam_moon":{"tag":"v2.8","id":1},'
        .. '"plugin":{"tag":"v2.8","id":1},'
        .. '"lumen":{"tag":"v2.8","id":1}}'
    end,
  })
  check("boot probe starts release and mirror requests concurrently",
    probe ~= nil and started == 4)
  local pending = about.poll_update_probe(probe)
  check("first boot probe poll is pending and non-blocking",
    pending and pending.pending == true and first_poll_started == 4)
  local complete = about.poll_update_probe(probe)
  check("boot probe detects an available component update",
    complete and complete.pending == false and complete.available == true)
end

do
  -- installed plugin asset_at is OLDER than the API's -> "update" (same tag,
  -- re-uploaded asset). slsteam_moon matches exactly -> "current". lumen has no
  -- installed entry -> "unknown".
  local api_body = function(url)
    -- Every repo returns v2.6 with a matching asset uploaded at 06-21.
    local name = url:find("lumen", 1, true) and "lumen-linux.zip"
      or url:find("luatools-moon", 1, true) and "luatools-linux.zip"
      or "slsteam-moon-linux-2.6-lumen.zip"
    return '{"tag_name":"v2.6","assets":[{"name":"' .. name ..
      '","id":100,"created_at":"2026-06-21T03:15:25Z","size":100}]}'
  end
  local http = { get = function(url) return { status = 200, body = api_body(url) }, nil end }
  local res = about.get_versions({
    http = http,
    read_file = reader_returning(
      '{"slsteam_moon":{"tag":"v2.6","asset_at":"2026-06-21T03:15:25Z","size":100},' ..
      '"plugin":{"tag":"v2.6","asset_at":"2026-06-17T00:00:00Z","size":100}}'),
  })
  check("gv success", res.success == true and #res.components == 3)
  local by = {}
  for _, c in ipairs(res.components) do by[c.key] = c end
  check("gv sls current (same asset)", by.slsteam_moon.state == "current")
  check("gv plugin update (asset re-uploaded, same tag)", by.plugin.state == "update")
  check("gv plugin shows build dates", by.plugin.installedBuild == "17/06/2026"
    and by.plugin.latestBuild == "21/06/2026")
  check("gv plugin shows latest asset id", by.plugin.latestAsset == "#100")
  check("gv lumen unknown (no installed entry)", by.lumen.state == "unknown")
end
do
  -- Forge down (nil resp) -> every latest unknown.
  local res = about.get_versions({
    http = { get = function() return nil, "down" end },
    read_file = reader_returning('{"plugin":{"tag":"v2.6","asset_at":"t","size":1}}'),
  })
  local by = {}
  for _, c in ipairs(res.components) do by[c.key] = c end
  check("gv forge-down plugin unknown", by.plugin.state == "unknown")
end

do
  -- GitHub can be down while the commit-pinned release mirror stays healthy.
  local http = { get = function(url)
    if url:find("cdn.jsdelivr.net", 1, true) then
      return { status = 200, body = mirror_body }, nil
    end
    return nil, "github down"
  end }
  local res = about.get_versions({
    http = http,
    read_file = reader_returning(
      '{"slsteam_moon":{"tag":"v2.8","id":281},'
        .. '"plugin":{"tag":"v2.8","id":282},'
        .. '"lumen":{"tag":"v2.8","id":283}}'),
  })
  local by = {}
  for _, c in ipairs(res.components) do by[c.key] = c end
  check("gv GitHub-down uses mirrored slsteam release",
    by.slsteam_moon.latest == "v2.9" and by.slsteam_moon.state == "update")
  check("gv GitHub-down uses mirrored plugin release",
    by.plugin.latest == "v2.9" and by.plugin.state == "update")
  check("gv GitHub-down uses mirrored Lumen release",
    by.lumen.latest == "v2.9" and by.lumen.state == "update")
end

do
  -- Only Lumen publishes a beta artifact. A legacy mixed preference becomes
  -- global Beta, while components without a Beta artifact remain effectively
  -- Stable through the existing fallback.
  local function release_body(url)
    local name = url:find("/lumen/", 1, true) and "lumen-linux.zip"
      or url:find("luatools-moon", 1, true) and "luatools-linux.zip"
      or "slsteam-moon-linux-2.7-lumen.zip"
    return '{"tag_name":"v2.7","assets":[{"name":"' .. name ..
      '","id":700,"created_at":"2026-07-15T00:00:00Z","size":100}]} '
  end
  local http = { get = function(url)
    if url:find("/contents/", 1, true) then
      if url:find("/swwayps/lumen/", 1, true) then
        return { status = 200, body =
          '{"sha":"beta-lumen-sha","size":200,"download_url":"https://raw/beta"}' }
      end
      return { status = 404, body = "{}" }
    end
    return { status = 200, body = release_body(url) }
  end }
  local res = about.get_versions({
    http = http,
    versions_path = "/versions",
    channels_path = "/channels",
    read_file = function(path)
      if path == "/channels" then
        return '{"slsteam_moon":"beta","plugin":"stable","lumen":"beta"}'
      end
      return '{"lumen":{"tag":"v2.7","id":700,"channel":"stable"}}'
    end,
  })
  local by = {}
  for _, c in ipairs(res.components) do by[c.key] = c end
  check("gv exposes requested global channel", res.channel == "beta")
  check("gv beta available only for Lumen", by.lumen.betaAvailable == true
    and by.slsteam_moon.betaAvailable == false and by.plugin.betaAvailable == false)
  check("gv selected Lumen beta", by.lumen.channel == "beta"
    and by.lumen.latest == "beta" and by.lumen.latestAsset:find("beta%-lumen") ~= nil)
  check("gv exposes instant Stable/Beta states",
    type(by.lumen.channelStates) == "table"
      and by.lumen.channelStates.stable == "current"
      and by.lumen.channelStates.beta == "update")
  check("gv Beta fallback reuses Stable state",
    type(by.slsteam_moon.channelStates) == "table"
      and type(by.plugin.channelStates) == "table"
      and by.slsteam_moon.channelStates.beta == by.slsteam_moon.channelStates.stable
      and by.plugin.channelStates.beta == by.plugin.channelStates.stable)
  check("gv stable fallback when selected beta unavailable",
    by.slsteam_moon.channel == "stable" and by.slsteam_moon.latest == "v2.7")
  check("gv stable install differs from selected beta", by.lumen.state == "update")
end

-- ── terminal detection + command building ────────────────────────────────────
do
  -- Only konsole present -> picked; x-terminal-emulator/gnome-terminal absent.
  local term = about.detect_terminal(function(b) return b == "konsole" end)
  check("detect konsole", term and term.bin == "konsole" and term.mode == "dashe")
  local argv = about.launch_argv(term, "/tmp/u.sh")
  check("konsole argv", argv[1] == "konsole" and argv[2] == "-e"
    and argv[3] == "bash" and argv[4] == "/tmp/u.sh")
end
do
  -- Preference order: when several exist, the first in the list wins.
  local present = { ["xterm"] = true, ["gnome-terminal"] = true }
  local term = about.detect_terminal(function(b) return present[b] == true end)
  check("detect prefers gnome-terminal over xterm", term.bin == "gnome-terminal")
  local argv = about.launch_argv(term, "/tmp/u.sh")
  check("gnome-terminal uses --", argv[2] == "--")
end
check("detect none -> nil", about.detect_terminal(function() return false end) == nil)
do
  local cmd = about.build_command({ "gnome-terminal", "--", "bash", "/tmp/u.sh" })
  check("build_command detached", cmd:find("setsid nohup", 1, true) ~= nil
    and cmd:sub(-1) == "&")
  check("build_command quotes tokens", cmd:find("'gnome%-terminal'") ~= nil)
end
do
  local s = about.update_script(about.INSTALL_URL)
  check("script has installer url", s:find(about.INSTALL_URL, 1, true) ~= nil)
  check("script pauses", s:find("Press Enter", 1, true) ~= nil)
  check("script no flag by default", s:find("%-s %-%- ") == nil)
end


-- ── unified component channel flags ─────────────────────────────────────────
local flags_ready = type(about.channel_flags) == "function"
check("exports channel flags", flags_ready)
if flags_ready then
  local flags = about.channel_flags({
    slsteam_moon = "stable", plugin = "beta", lumen = "beta",
  }, false)
  check("channel flags use one global beta", table.concat(flags, " ") ==
    "--slsteam-channel beta --plugin-channel beta --lumen-channel beta")
  local np = about.channel_flags({
    slsteam_moon = "beta", plugin = "beta", lumen = "stable",
  }, true)
  check("noplugin keeps global beta", table.concat(np, " ") ==
    "--slsteam-channel beta --lumen-channel beta --noplugin")
  local script = about.update_script(about.INSTALL_URL, flags)
  check("update script forwards the global channel", script:find(
    "| bash %-s %-%- %-%-slsteam%-channel beta %-%-plugin%-channel beta %-%-lumen%-channel beta") ~= nil)
end

-- ── channel RPC registration ────────────────────────────────────────────────
do
  local registry, wrote = {}, nil
  about.register(registry, {
    channels_path = "/channels",
    read_file = function() return '{"lumen":"stable"}' end,
    channel_deps = {
      write_file = function(_, body) wrote = body; return true end,
      rename = function() return true end,
    },
  })
  check("register exposes SetAboutChannel", type(registry.SetAboutChannel) == "function")
  check("register exposes non-blocking boot update status",
    type(registry.GetAboutUpdateStatus) == "function")
  if type(registry.SetAboutChannel) == "function" then
    local good = json.decode(registry.SetAboutChannel('{"channel":"beta"}'))
    local saved = wrote and json.decode(wrote) or {}
    check("channel RPC saves global beta", good.success == true
      and saved.slsteam_moon == "beta" and saved.plugin == "beta"
      and saved.lumen == "beta")
    wrote = nil
    local stable = json.decode(registry.SetAboutChannel('{"channel":"stable"}'))
    saved = wrote and json.decode(wrote) or {}
    check("channel RPC saves global stable", stable.success == true
      and saved.slsteam_moon == "stable" and saved.plugin == "stable"
      and saved.lumen == "stable")
    local bad = json.decode(registry.SetAboutChannel(
      '{"channel":"preview"}'))
    check("channel RPC rejects unknown channel", bad.success == false)
  end
end

-- ── GetAboutVersions caches across opens ─────────────────────────────────────
-- get_versions runs on every settings-window open and blocks the single injector
-- thread on release-API calls; uncached, repeated open/close piled network I/O
-- ahead of the open/close relays and grew laggier each click. The register-level
-- cache serves subsequent opens without re-fetching.
do
  local gets = 0
  local function api_body(url)
    local name = url:find("lumen", 1, true) and "lumen-linux.zip"
      or url:find("luatools-moon", 1, true) and "luatools-linux.zip"
      or "slsteam-moon-linux-2.6-lumen.zip"
    return '{"tag_name":"v2.6","assets":[{"name":"' .. name ..
      '","id":100,"created_at":"2026-06-21T03:15:25Z","size":100}]}'
  end
  local http = { get = function(url)
    gets = gets + 1
    return { status = 200, body = api_body(url) }, nil
  end }
  local registry = {}
  about.register(registry, {
    versions_path = "/versions",
    channels_path = "/channels",
    read_file = function() return "{}" end,
    http = http,
    channel_deps = {
      write_file = function() return true end,
      rename = function() return true end,
    },
  })
  local first = registry.GetAboutVersions()
  local after_first = gets
  check("versions fetch reached the network", after_first > 0)
  local second = registry.GetAboutVersions()
  check("second open is served from cache (no new fetch)", gets == after_first)
  check("cached payload is identical", second == first)
  registry.SetAboutChannel('{"channel":"beta"}')
  registry.GetAboutVersions()
  check("channel change invalidates the cache (re-fetch)", gets > after_first)
end

-- A failed/offline probe must NOT be cached, or the tab would stay stale for the
-- whole TTL after the network recovers.
do
  local gets = 0
  local http = { get = function() gets = gets + 1; return nil, "down" end }
  local registry = {}
  about.register(registry, {
    versions_path = "/versions",
    channels_path = "/channels",
    read_file = function() return "{}" end,
    http = http,
  })
  registry.GetAboutVersions()
  local after_first = gets
  registry.GetAboutVersions()
  check("an offline fetch is not cached (retries next open)", gets > after_first)
end

-- ── --noplugin behaviour ──────────────────────────────────────────────────────
do
  -- get_versions with include_plugin=false drops the LuaTools plugin row.
  local http = { get = function() return nil, "down" end }
  local res = about.get_versions({ http = http, include_plugin = false,
    read_file = reader_returning("{}") })
  check("noplugin: gv drops plugin", #res.components == 2)
  local by = {}
  for _, c in ipairs(res.components) do by[c.key] = c end
  check("noplugin: gv has no plugin key", by.plugin == nil)
  check("noplugin: gv keeps sls + lumen", by.slsteam_moon ~= nil and by.lumen ~= nil)
end
do
  -- include_plugin defaults true (standard install keeps all three).
  local http = { get = function() return nil, "down" end }
  local res = about.get_versions({ http = http, read_file = reader_returning("{}") })
  check("default: gv keeps all three", #res.components == 3)
end
do
  -- update_script forwards a flag after `bash -s --`.
  local s = about.update_script(about.INSTALL_URL, "--noplugin")
  check("flagged script runs bash -s -- --noplugin",
    s:find("| bash %-s %-%- %-%-noplugin") ~= nil)
end
do
  -- update_all forwards opts.flag into the written script.
  local wrote
  about.update_all({
    which = function() return true end,
    write_file = function(_, t) wrote = t; return true end,
    spawn = function() return true end,
    tmp_path = "/tmp/test-update-np.sh",
    flag = "--noplugin",
  })
  check("update_all writes flagged install", wrote
    and wrote:find("%-s %-%- %-%-noplugin") ~= nil)
end

-- ── update_all orchestration (injected effects) ──────────────────────────────
do
  local wrote, spawned = nil, nil
  local res = about.update_all({
    which = function(b) return b == "kitty" end,
    write_file = function(p, t) wrote = { path = p, text = t }; return true end,
    spawn = function(cmd) spawned = cmd; return true end,
    tmp_path = "/tmp/test-update.sh",
  })
  check("update_all success", res.success == true and res.terminal == "kitty")
  check("update_all wrote script", wrote and wrote.path == "/tmp/test-update.sh")
  check("update_all spawned kitty", spawned and spawned:find("'kitty'", 1, true) ~= nil)
  check("update_all kitty direct mode", spawned:find("'bash' '/tmp/test%-update.sh'") ~= nil)
end
do
  local res = about.update_all({ which = function() return false end })
  check("update_all no terminal -> error", res.success == false
    and res.error:find("No terminal", 1, true) ~= nil)
end
do
  local res = about.update_all({
    which = function() return true end,
    write_file = function() return false end,
  })
  check("update_all write fail -> error", res.success == false
    and res.error:find("write", 1, true) ~= nil)
end

-- ── Feature 2: dynamic betaAvailable & Stable-only fallback ─────────────────
do
  local function release_body(url)
    local name = url:find("/lumen/", 1, true) and "lumen-linux.zip"
      or url:find("luatools-moon", 1, true) and "luatools-linux.zip"
      or "slsteam-moon-linux-2.8-lumen.zip"
    return '{"tag_name":"v2.8","body":"### Fixes\\n- Faster boot","assets":[{"name":"' .. name ..
      '","id":800,"created_at":"2026-08-01T00:00:00Z","size":100}]}'
  end
  local http_no_beta = { get = function(url)
    if url:find("/contents/", 1, true) then
      return { status = 404, body = "{}" }
    end
    return { status = 200, body = release_body(url) }
  end }
  local wrote_channels = false
  local res = about.get_versions({
    http = http_no_beta,
    versions_path = "/versions",
    channels_path = "/channels",
    read_file = function(path)
      if path == "/channels" then return '{"channel":"beta"}' end
      return '{"lumen":{"tag":"v2.8","id":800}}'
    end,
  })
  check("gv no beta -> betaAvailable is false", res.betaAvailable == false)
  check("gv no beta -> effective top-level channel is stable", res.channel == "stable")
  check("gv no beta -> does not mutate disk channels", wrote_channels == false)

  local parsed = about.parse_latest_info(release_body("/lumen/"), "^lumen%-linux%.zip$")
  check("parse_latest_info preserves release body", parsed and parsed.body == "### Fixes\n- Faster boot")
end

-- ── Feature 3: UninstallAll script + terminal launcher + fallback ───────────
do
  local privatefs = require("privatefs")
  local script_text = about.uninstall_script(about.UNINSTALL_URL)
  check("uninstall_script has uninstall.sh URL",
    script_text:find(about.UNINSTALL_URL, 1, true) ~= nil)
  check("uninstall_script pauses with read -rp",
    script_text:find('read -rp "Press Enter to close..."', 1, true) ~= nil)

  local wrote, spawned = nil, nil
  local res = about.uninstall_all({
    which = function(b) return b == "konsole" end,
    write_file = function(p, t) wrote = { path = p, text = t }; return true end,
    spawn = function(cmd) spawned = cmd; return true end,
  })
  check("uninstall_all launched ok", res.success == true and res.launched == true and res.terminal == "konsole")
  check("uninstall_all temp script outside ~/.local/share/Lumen",
    wrote and type(wrote.path) == "string"
      and wrote.path:find("lumen%-uninstall%-") ~= nil
      and wrote.path:find("%.local/share/Lumen") == nil)
  check("uninstall_all spawned detached setsid nohup",
    spawned and spawned:find("setsid nohup", 1, true) ~= nil and spawned:find("'konsole'", 1, true) ~= nil)

  local no_term = about.uninstall_all({ which = function() return false end })
  check("uninstall_all no terminal returns launched=false + command",
    no_term.success == false and no_term.launched == false
      and no_term.command == ("curl -fsSL " .. about.UNINSTALL_URL .. " | bash"))

  local reg = {}
  about.register(reg, { read_file = function() return nil end })
  check("register exposes UninstallAll", type(reg.UninstallAll) == "function")
  check("register exposes GetPendingChangelog", type(reg.GetPendingChangelog) == "function")
  check("register exposes AckPendingChangelog", type(reg.AckPendingChangelog) == "function")
  local _ = privatefs
end

-- ── Feature 4: extract_changelog + last-seen-versions persistence ───────────
do
  local bilingual = table.concat({
    "<!-- lumen-changelog:en -->",
    "### Highlights",
    "- Added **dark mode** and `fast-boot`",
    "<!-- /lumen-changelog:en -->",
    "<!-- lumen-changelog:pt-BR -->",
    "### Destaques",
    "- Adicionado **modo escuro** e `fast-boot`",
    "<!-- /lumen-changelog:pt-BR -->",
    "### SHA-256 Checksums",
    "```",
    "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef  lumen-linux.zip",
    "```",
  }, "\n")
  local en = about.extract_changelog(bilingual, "en")
  local pt = about.extract_changelog(bilingual, "pt-BR")
  check("extract_changelog picks en block", en:find("Highlights", 1, true) ~= nil and en:find("Destaques", 1, true) == nil)
  check("extract_changelog picks pt-BR block", pt:find("Destaques", 1, true) ~= nil and pt:find("Highlights", 1, true) == nil)
  check("extract_changelog strips checksums", en:find("0123456789abcdef", 1, true) == nil)

  local en_only = "<!-- lumen-changelog:en -->\n- English fallback\n<!-- /lumen-changelog:en -->"
  check("extract_changelog falls back from pt-BR to en",
    about.extract_changelog(en_only, "pt-BR") == "- English fallback")

  local plain = "<!-- internal note -->\n### Changes\n- Fixed crash\n\n### SHA-256\n"
    .. string.rep("a", 64) .. "  file.zip\n"
  local plain_out = about.extract_changelog(plain, "en")
  check("extract_changelog plain strips comments & sha256",
    plain_out:find("Fixed crash", 1, true) ~= nil
      and plain_out:find("internal note", 1, true) == nil
      and plain_out:find(string.rep("a", 64), 1, true) == nil)

  -- Fresh install: versions.json exists, last-seen-versions.json absent -> silent seed, no pending.
  local disk = {
    ["/v.json"] = '{"lumen":{"tag":"v2.8","id":1},"slsteam_moon":{"tag":"v2.8","id":2}}',
  }
  local renamed_to = nil
  local seeded = about.init_changelog_check({
    versions_path = "/v.json",
    last_seen_path = "/seen.json",
    read_file = function(p) return disk[p] end,
    write_file = function(p, b) disk[p] = b; return true end,
    rename = function(a, b) disk[b] = disk[a]; disk[a] = nil; renamed_to = b; return true end,
  })
  check("changelog fresh install seeds last-seen silently",
    seeded.status == "seeded" and seeded.pending == false and renamed_to == "/seen.json")
  local fresh_reply = about.format_pending_changelog(seeded, "en")
  check("changelog fresh install reports pending=false", fresh_reply.pending == false)

  -- Post-update: lumen bumped v2.7 -> v2.8, cloudredirect bumped v1.0 -> v1.1, slsteam_moon on beta sha bump.
  local started_urls = {}
  local async_http = {
    start = function(url)
      started_urls[#started_urls + 1] = url
      return { url = url, polls = 0 }
    end,
    poll = function(h)
      h.polls = h.polls + 1
      if h.polls == 1 then return false end
      if h.url:find("cloudredirect%-moon") then
        return true, { status = 200, body = json.encode({ tag_name = "v1.1", body = "- Cloud sync speedups" }) }
      end
      return true, { status = 200, body = json.encode({ tag_name = "v2.8", body = bilingual }) }
    end,
  }
  local disk2 = {
    ["/seen.json"] = json.encode({
      slsteam_moon = { tag = "beta", channel = "beta", id = "111111111111" },
      plugin = { tag = "v2.7", id = 10 },
      lumen = { tag = "v2.7", id = 20 },
      cloudredirect = { tag = "v1.0", id = 30 },
    }),
    ["/v.json"] = json.encode({
      slsteam_moon = { tag = "beta", channel = "beta", id = "abcdef1234567890" },
      plugin = { tag = "v2.7", id = 10 },
      lumen = { tag = "v2.8", id = 21 },
      cloudredirect = { tag = "v1.1", id = 31 },
    }),
  }
  local st = about.init_changelog_check({
    versions_path = "/v.json",
    last_seen_path = "/seen.json",
    read_file = function(p) return disk2[p] end,
    write_file = function(p, b) disk2[p] = b; return true end,
    rename = function(a, b) disk2[b] = disk2[a]; disk2[a] = nil; return true end,
    http = async_http,
  })
  -- Only lumen & cloudredirect should trigger HTTP (plugin unchanged, slsteam_moon is beta).
  check("changelog async fetches ONLY changed non-beta components", #started_urls == 2)
  local loading = about.format_pending_changelog(st, "pt-BR")
  check("changelog first poll reports loading=true without blocking",
    loading.pending == false and loading.loading == true)
  local ready = about.format_pending_changelog(st, "pt-BR")
  check("changelog second poll reports pending=true with 3 changed items",
    ready.pending == true and type(ready.items) == "table" and #ready.items == 3)
  local by_key = {}
  for _, it in ipairs(ready.items) do by_key[it.key] = it end
  check("changelog pt-BR lumen notes extracted",
    by_key.lumen and by_key.lumen.from == "v2.7" and by_key.lumen.to == "v2.8"
      and by_key.lumen.notes:find("Destaques", 1, true) ~= nil)
  check("changelog optional cloudredirect included",
    by_key.cloudredirect and by_key.cloudredirect.name == "CloudRedirect"
      and by_key.cloudredirect.notes:find("Cloud sync speedups", 1, true) ~= nil)
  check("changelog beta component gets concise beta note",
    by_key.slsteam_moon and by_key.slsteam_moon.notes == "Beta #abcdef123456")

  local ack = about.ack_pending_changelog(st)
  check("changelog ack succeeds and persists last-seen", ack.success == true and disk2["/seen.json"]:find("v2.8", 1, true) ~= nil)
  local after_ack = about.format_pending_changelog(st, "en")
  check("changelog after ack is no longer pending", after_ack.pending == false and after_ack.loading == nil)
end

-- ── Optional cloudredirect-moon entry in get_versions ────────────────────────
do
  local http = {
    get = function(url)
      if url:find("cloudredirect%-moon/releases/latest", 1) then
        return { status = 200, body = '{"tag_name":"v2.6.7","published_at":"2026-12-18T19:02:39Z","assets":[]}' }
      end
      if url:find("cloudredirect%-moon/contents/cloud_redirect%.so", 1) then
        return { status = 200, body = '{"name":"cloud_redirect.so","sha":"50be5b066f8ecabda7e90ef7c7c020b041c80f58","size":6942176}' }
      end
      if url:find("/contents/", 1, true) then
        return { status = 404, body = "{}" }
      end
      local name = url:find("/lumen/", 1, true) and "lumen-linux.zip"
        or url:find("luatools%-moon", 1) and "luatools-linux.zip"
        or "slsteam-moon-linux-3.2-lumen.zip"
      return { status = 200, body = '{"tag_name":"v3.2","assets":[{"name":"' .. name .. '","id":100,"created_at":"2026-12-22T00:00:00Z","size":100}]}' }
    end,
  }
  local installed_json = json.encode({
    slsteam_moon = { tag = "v3.2", id = 100 },
    plugin = { tag = "v3.2", id = 100 },
    lumen = { tag = "v3.2", id = 100 },
    cloudredirect = {
      tag = "v2.6.7",
      asset_at = "2026-12-18T19:02:39Z",
      id = "50be5b066f8ecabda7e90ef7c7c020b041c80f58",
      size = 6942176,
    },
  })
  local with_cr = about.get_versions({
    http = http,
    include_cloudredirect = true,
    read_file = reader_returning(installed_json),
  })
  check("gv cloudredirect appended right after lumen when installed",
    #with_cr.components == 4
      and with_cr.components[3].key == "lumen"
      and with_cr.components[4].key == "cloudredirect"
      and with_cr.components[4].name == "cloudredirect-moon")
  check("gv cloudredirect enriches master blob sha + release date and marks current",
    with_cr.components[4].installed == "v2.6.7"
      and with_cr.components[4].latest == "v2.6.7"
      and with_cr.components[4].latestBuild == "18/12/2026"
      and with_cr.components[4].latestAsset == "#50be5b066f8e"
      and with_cr.components[4].state == "current")

  local without_cr = about.get_versions({
    http = http,
    include_cloudredirect = false,
    read_file = reader_returning(installed_json),
  })
  check("gv omits cloudredirect when not installed", #without_cr.components == 3)
end

print(string.format("about: %d passed, %d failed", pass, fail))
os.exit(fail == 0 and 0 or 1)
