-- about: RPC layer for the Lumen settings menu's "About" tab.
--
-- Exposes two backend methods (registered into the CDP dispatch registry by
-- register()), each returning a JSON string per the callServerMethod convention
-- the polyfill resolves:
--   GetAboutVersions() -> {success, components=[{key,name,installed,latest,state}]}
--   UpdateAll()        -> {success[, error]}  (opens a terminal running install.sh)
--
-- Versions are sourced from the RELEASES, not local files: the plugin's bundled
-- version string is unreliable, so the canonical "installed" marker is the
-- release tag the installer stamps into versions.json at install time, compared
-- against each repo's latest published release tag (GitHub releases API). When
-- the stamp is absent (installs predating it) "installed" reads as unknown and
-- the tab still shows the latest + offers Update All.
--
-- The pure helpers (tag parse/normalize/compare, terminal detection, command
-- building) take their effects (http, fs, which) as injectable args so they are
-- host-testable without a network or a desktop (tools/test_about.lua).
local json = require("json")
local privatefs = require("privatefs")

local about = {}

-- The three stack components, in display order. `key` matches the versions.json
-- field the installer writes; `repo` is the GitHub owner/name for the API;
-- `asset_pat` is a Lua pattern matching the release asset filename (so we can
-- read THAT asset's fingerprint, not just the tag).
about.COMPONENTS = {
  { key = "slsteam_moon", name = "slsteam-moon",    repo = "swwayps/slsteam-moon",
    mirror_key = "slsteam-moon",
    asset_pat = "^slsteam%-moon%-linux%-.*%-lumen%.zip$",
    beta_path = "dist/slsteam-moon-linux.zip" },
  { key = "plugin",       name = "LuaTools plugin", repo = "swwayps/luatools-moon",
    mirror_key = "plugin",
    asset_pat = "^luatools%-linux%.zip$",
    beta_path = "dist/luatools-linux.zip" },
  { key = "lumen",        name = "Lumen",           repo = "swwayps/lumen",
    mirror_key = "lumen",
    asset_pat = "^lumen%-linux%.zip$",
    beta_path = "dist/lumen-linux.zip" },
}

about.MIRROR_MANIFEST_URL =
  "https://cdn.jsdelivr.net/gh/swwayps/jsdelivr@main/manifest.json"

-- Optional components tracked for post-update changelogs when present in versions.json.
about.OPTIONAL_COMPONENTS = {
  cloudredirect = {
    key = "cloudredirect",
    name = "CloudRedirect",
    repo = "swwayps/cloudredirect-moon",
  },
}

-- Optional About-tab version entry for cloudredirect-moon, shown right after
-- Lumen only when cloud_redirect.so is installed. Releases publish the hook
-- directly on master without attached release assets, so latest metadata combines
-- /releases/latest (tag + published_at) with /contents/cloud_redirect.so?ref=master
-- (blob sha + size), matching install.sh's cloudredirect_release_info().
about.CLOUDREDIRECT_COMPONENT = {
  key = "cloudredirect",
  name = "cloudredirect-moon",
  repo = "swwayps/cloudredirect-moon",
  asset_pat = "^cloud_redirect%.so$",
  stable_path = "cloud_redirect.so",
  stable_ref = "master",
}

-- The public one-liner the Update All button runs in a terminal. Raw-branch URL
-- (not a release asset) so installer fixes go live without a rebuild.
about.INSTALL_URL =
  "https://raw.githubusercontent.com/swwayps/luatools-moon/main/install.sh"

-- The public one-liner the Uninstall button runs in a terminal.
about.UNINSTALL_URL =
  "https://raw.githubusercontent.com/swwayps/luatools-moon/main/uninstall.sh"

-- Where the installer stamps the installed release tags.
function about.versions_path()
  local home = os.getenv("HOME") or ""
  return home .. "/.local/share/Lumen/versions.json"
end

-- Snapshot of versions last acknowledged by the post-update changelog modal.
function about.last_seen_path()
  local home = os.getenv("HOME") or ""
  return home .. "/.local/share/Lumen/last-seen-versions.json"
end

-- Unified update-channel preference. The file keeps the legacy per-component
-- shape so older installers remain compatible, but all three values are always
-- normalized to one channel. A mixed legacy file migrates toward Beta when any
-- component requested it, preserving the user's opt-in.
function about.channels_path()
  local home = os.getenv("HOME") or ""
  return home .. "/.local/share/Lumen/update-channels.json"
end

local CHANNEL_KEYS = { "slsteam_moon", "plugin", "lumen" }
local function valid_channel(value)
  return value == "beta" and "beta" or "stable"
end

function about.normalize_channels(raw)
  raw = type(raw) == "table" and raw or {}
  local channel = valid_channel(raw.channel)
  if channel ~= "beta" then
    for _, key in ipairs(CHANNEL_KEYS) do
      if raw[key] == "beta" then channel = "beta"; break end
    end
  end
  local out = {}
  for _, key in ipairs(CHANNEL_KEYS) do out[key] = channel end
  return out
end

function about.read_channels(path, read_file)
  read_file = read_file or function(p)
    local f = io.open(p, "rb"); if not f then return nil end
    local d = f:read("*a"); f:close(); return d
  end
  local raw = read_file(path)
  if type(raw) ~= "string" or raw == "" then
    return about.normalize_channels(nil)
  end
  local ok, decoded = pcall(json.decode, raw)
  if not ok then decoded = nil end
  return about.normalize_channels(decoded)
end

-- Atomic save: write a complete sibling file, then replace the destination.
-- Effects are injectable so the contract is host-testable without disk IO.
function about.save_channels(path, channels, deps)
  deps = deps or {}
  local write_file = deps.write_file or function(p, body)
    local f = io.open(p, "wb"); if not f then return false end
    local ok = f:write(body); f:close(); return ok and true or false
  end
  local rename = deps.rename or os.rename
  local remove = deps.remove or os.remove
  local tmp = path .. ".tmp"
  local body = json.encode(about.normalize_channels(channels))
  if not write_file(tmp, body) then return false, "could not write channel preferences" end
  local ok, err = rename(tmp, path)
  if not ok then
    pcall(remove, tmp)
    return false, err or "could not replace channel preferences"
  end
  return true
end

function about.set_channel(path, channel, deps)
  if channel ~= "stable" and channel ~= "beta" then
    return false, "unknown channel"
  end
  return about.save_channels(path, { channel = channel }, deps)
end

-- read_installed(path[, read_file]) -> table of key->tag (empty table on any
-- failure). `read_file` defaults to a plain io read so it's injectable in tests.
function about.read_installed(path, read_file)
  read_file = read_file or function(p)
    local f = io.open(p, "rb"); if not f then return nil end
    local d = f:read("*a"); f:close(); return d
  end
  local raw = read_file(path)
  if not raw or raw == "" then return {} end
  local ok, data = pcall(json.decode, raw)
  if not ok or type(data) ~= "table" then return {} end
  return data
end

-- installed_entry(installed, key) -> { tag, asset_at, size, id } for one
-- component, tolerating both the rich object shape the installer now writes
-- ({tag, asset_at, size, id}) and the legacy flat-string shape ("v2.6", tag only).
--
-- json.decode renders a JSON `null` as a truthy sentinel (NOT nil), so a stamp
-- like {asset_at:null,size:null,id:null} — written when the forge didn't return
-- those fields at install time — would otherwise read as a present-but-different
-- fingerprint and trigger a bogus "update". Each field is therefore accepted
-- only when it has its expected concrete type; anything else (sentinel, missing)
-- collapses to nil so the entry degrades cleanly to a tag-only legacy stamp.
function about.installed_entry(installed, key)
  local v = installed and installed[key]
  if type(v) == "table" then
    return {
      tag      = (type(v.tag) == "string" and v.tag ~= "" and v.tag) or nil,
      asset_at = (type(v.asset_at) == "string" and v.asset_at ~= "" and v.asset_at) or nil,
      size     = (type(v.size) == "number" and v.size) or nil,
      id       = ((type(v.id) == "number" or type(v.id) == "string") and v.id) or nil,
      channel  = valid_channel(v.channel),
    }
  elseif type(v) == "string" and v ~= "" then
    return { tag = v, channel = "stable" }  -- legacy: tag only, no asset fingerprint
  end
  return {}
end

-- Normalize a release tag for comparison: trim, drop a leading "v", lowercase.
-- "v2.5" and "2.5" compare equal; nil/"" -> nil.
function about.norm_tag(tag)
  if type(tag) ~= "string" then return nil end
  local t = tag:gsub("^%s+", ""):gsub("%s+$", "")
  if t == "" then return nil end
  t = t:gsub("^[vV]", "")
  return t:lower()
end

-- ISO timestamp ("2026-06-21T03:15:25+02:00") -> "dd/mm/yyyy". "" on nil/garbage.
-- A build date shown next to the tag so an asset-only update (same tag, newer
-- upload) reads clearly instead of looking like "v2.6 vs v2.6, why update?".
function about.fmt_date(iso)
  if type(iso) ~= "string" then return "" end
  local y, m, d = iso:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)")
  if not y then return "" end
  return d .. "/" .. m .. "/" .. y
end

-- fmt_asset(id) -> "#<id>" or "". GitHub's asset id is the unique identifier of
-- a SPECIFIC uploaded file: re-uploading the asset (even under the same release
-- tag) yields a brand-new id. Showing it next to the version makes an
-- asset-only update legible ("#248139923 vs #251004412") instead of the
-- confusing "v2.6 vs v2.6, why update?". Non-id values (sentinel/missing) -> "".
function about.fmt_asset(id)
  if type(id) == "number" then
    return "#" .. string.format("%d", id)
  elseif type(id) == "string" and id ~= "" then
    -- Release asset ids are short numbers; beta ids are Git blob SHAs. Keep
    -- the latter legible without letting the version line grow unpredictably.
    return "#" .. (#id > 12 and id:sub(1, 12) or id)
  end
  return ""
end

-- compare_state(inst, latest) -> "current" | "update" | "unknown", where inst
-- and latest are { tag, asset_at, size, id } tables. An update is reported when
-- ANY signal changed, so both release workflows are covered:
--   * tag bump (e.g. v2.6 -> v2.7)                                   -> update
--   * SAME tag, asset re-uploaded (new asset id / upload time / size) -> update
-- The asset id is the canonical per-upload identifier (a re-upload always gets a
-- fresh one), so it's preferred when both sides carry it; the asset_at+size
-- fingerprint is the fallback for stamps written before ids were recorded, and a
-- bare tag comparison is the last resort for legacy tag-only stamps. No latest,
-- or no installed identity at all -> unknown.
function about.compare_state(inst, latest)
  inst = inst or {}
  latest = latest or {}
  local lt = about.norm_tag(latest.tag)
  if not lt then return "unknown" end
  local it = about.norm_tag(inst.tag)
  -- No installed identity (no tag, no asset fingerprint at all) -> can't tell.
  if not it and not inst.asset_at and inst.id == nil then return "unknown" end
  -- 1) Tag changed -> update (caught even if we can't compare assets).
  if it and it ~= lt then return "update" end
  -- 2) Same (or unknown) tag: the asset id is the most precise signal.
  if inst.id ~= nil and latest.id ~= nil then
    if tostring(inst.id) ~= tostring(latest.id) then return "update" end
    return "current"
  end
  -- 3) No id on one side: compare the upload-time + size fingerprint.
  if inst.asset_at and latest.asset_at then
    if inst.asset_at ~= latest.asset_at
        or tostring(inst.size or "") ~= tostring(latest.size or "") then
      return "update"
    end
    return "current"
  end
  -- 4) No asset fingerprint to compare (legacy stamp): tags match -> current.
  if it and it == lt then return "current" end
  return "unknown"
end

-- API URL for a repo's latest published (non-draft, non-prerelease) release.
function about.api_url(repo)
  return "https://api.github.com/repos/" .. repo .. "/releases/latest"
end

function about.parse_mirror_manifest(body)
  if type(body) ~= "string" or body == "" then return nil end
  local ok, data = pcall(json.decode, body)
  if not ok or type(data) ~= "table" or data.schema ~= 1
      or type(data.components) ~= "table" then
    return nil
  end
  return data
end

function about.mirror_info(manifest, key)
  local v = type(manifest) == "table" and type(manifest.components) == "table"
    and manifest.components[key] or nil
  if type(v) ~= "table" or type(v.tag) ~= "string" or v.tag == "" then
    return nil
  end
  return {
    tag = v.tag,
    asset_at = (type(v.asset_at) == "string" and v.asset_at ~= "" and v.asset_at) or nil,
    size = (type(v.size) == "number" and v.size) or nil,
    id = ((type(v.id) == "number" or type(v.id) == "string") and v.id) or nil,
  }
end

function about.fetch_mirror_manifest(http_mod)
  local r, _ = http_mod.get(about.MIRROR_MANIFEST_URL, {
    timeout = 6,
    headers = { ["Accept"] = "application/json", ["User-Agent"] = "lumen" },
  })
  if not r or r.status ~= 200 then return nil end
  return about.parse_mirror_manifest(r.body)
end

-- GitHub's contents endpoint returns only small metadata and proves both the
-- beta branch and its expected dist asset exist; it never downloads the ZIP.
function about.beta_api_url(component)
  return "https://api.github.com/repos/" .. component.repo .. "/contents/"
    .. component.beta_path .. "?ref=beta"
end

function about.parse_beta_info(body)
  if type(body) ~= "string" or body == "" then return nil end
  local ok, data = pcall(json.decode, body)
  if not ok or type(data) ~= "table" then return nil end
  if type(data.sha) ~= "string" or data.sha == ""
      or type(data.download_url) ~= "string" or data.download_url == "" then
    return nil
  end
  return {
    tag = "beta",
    channel = "beta",
    id = data.sha,
    size = type(data.size) == "number" and data.size or nil,
    download_url = data.download_url,
  }
end

function about.fetch_beta_info(component, http_mod)
  if not component or not component.beta_path then return nil end
  local r, _ = http_mod.get(about.beta_api_url(component), {
    timeout = 4,
    headers = { ["Accept"] = "application/vnd.github+json", ["User-Agent"] = "lumen" },
  })
  if not r or r.status ~= 200 then return nil end
  return about.parse_beta_info(r.body)
end

function about.stable_contents_api_url(component)
  local url = "https://api.github.com/repos/" .. component.repo .. "/contents/"
    .. component.stable_path
  if type(component.stable_ref) == "string" and component.stable_ref ~= "" then
    url = url .. "?ref=" .. component.stable_ref
  end
  return url
end

function about.parse_contents_info(body)
  if type(body) ~= "string" or body == "" then return nil end
  local ok, data = pcall(json.decode, body)
  if not ok or type(data) ~= "table" then return nil end
  if type(data.sha) ~= "string" or data.sha == "" then return nil end
  return {
    id = data.sha,
    size = type(data.size) == "number" and data.size or nil,
  }
end

local function merge_contents_info(info, cinfo)
  if not cinfo then return info end
  if not info then
    return { tag = "", id = cinfo.id, size = cinfo.size }
  end
  if info.id == nil then
    info.id = cinfo.id
    if info.size == nil then info.size = cinfo.size end
    if info.asset_at == nil and info.published_at ~= nil then
      info.asset_at = info.published_at
    end
  end
  return info
end

-- parse_latest_info(body, asset_pat) -> { tag, asset_at, size, id } or nil. Pure
-- (decode only). Finds the asset whose name matches `asset_pat` and returns its
-- upload fingerprint (id + created_at + size) alongside the release tag.
function about.parse_latest_info(body, asset_pat)
  if type(body) ~= "string" or body == "" then return nil end
  local ok, data = pcall(json.decode, body)
  if not ok or type(data) ~= "table" then return nil end
  local tag = data.tag_name
  if type(tag) ~= "string" or tag == "" then return nil end
  local info = { tag = tag }
  if type(data.published_at) == "string" and data.published_at ~= "" then
    info.published_at = data.published_at
  elseif type(data.created_at) == "string" and data.created_at ~= "" then
    info.published_at = data.created_at
  end
  if type(data.body) == "string" and data.body ~= "" then
    info.body = data.body
  end
  local assets = data.assets
  if type(assets) == "table" and type(asset_pat) == "string" and asset_pat ~= "" then
    for _, a in ipairs(assets) do
      if type(a) == "table" and type(a.name) == "string"
          and a.name:match(asset_pat) then
        info.asset_at = (type(a.created_at) == "string" and a.created_at) or nil
        info.size = (type(a.size) == "number" and a.size) or nil
        info.id = ((type(a.id) == "number" or type(a.id) == "string") and a.id) or nil
        break
      end
    end
  end
  return info
end

-- fetch_latest_info(component, http_mod) -> { tag, asset_at, size } or nil.
-- Short timeout so a slow/down forge doesn't stall the injector loop.
function about.fetch_latest_info(component, http_mod)
  local r, _ = http_mod.get(about.api_url(component.repo), {
    timeout = 6,
    headers = { ["Accept"] = "application/json", ["User-Agent"] = "lumen" },
  })
  local info = (r and r.status == 200)
    and about.parse_latest_info(r.body, component.asset_pat) or nil
  if component.stable_path and (not info or info.id == nil) then
    local cr, _ = http_mod.get(about.stable_contents_api_url(component), {
      timeout = 6,
      headers = { ["Accept"] = "application/vnd.github+json", ["User-Agent"] = "lumen" },
    })
    local cinfo = (cr and cr.status == 200)
      and about.parse_contents_info(cr.body) or nil
    info = merge_contents_info(info, cinfo)
  end
  return info
end

-- get_versions(opts) -> table {success=true, components={...}}. opts (all
-- optional, injectable for tests):
--   http        : http module (defaults to require("http"))
--   read_file   : reader for the versions stamp
--   versions_path : override the stamp path
function about.get_versions(opts)
  opts = opts or {}
  local http_mod = opts.http or require("http")
  -- include_plugin defaults to true; a --noplugin install passes false so the
  -- LuaTools plugin row is dropped from the About tab's version list.
  local include_plugin = opts.include_plugin ~= false
  local installed = about.read_installed(
    opts.versions_path or about.versions_path(), opts.read_file)
  local include_cloudredirect
  if opts.include_cloudredirect ~= nil then
    include_cloudredirect = opts.include_cloudredirect == true
  else
    include_cloudredirect = type(installed) == "table" and installed.cloudredirect ~= nil
  end
  local channels = about.read_channels(
    opts.channels_path or about.channels_path(), opts.read_file)

  local mirror_manifest, mirror_fetched
  local function stable_info(component)
    local latest = about.fetch_latest_info(component, http_mod)
    if latest and latest.id ~= nil then return latest end
    if not component.mirror_key then return latest end
    if not mirror_fetched then
      mirror_manifest = about.fetch_mirror_manifest(http_mod)
      mirror_fetched = true
    end
    return about.mirror_info(mirror_manifest,
      component.mirror_key or component.key) or latest
  end

  local components_list = {}
  for _, c in ipairs(about.COMPONENTS) do
    if include_plugin or c.key ~= "plugin" then
      components_list[#components_list + 1] = c
    end
  end
  if include_cloudredirect then
    components_list[#components_list + 1] = about.CLOUDREDIRECT_COMPONENT
  end

  local out = {}
  local any_beta_available = false
  for _, c in ipairs(components_list) do
    local inst = about.installed_entry(installed, c.key)
    local stable_latest = stable_info(c)
    local beta_latest = about.fetch_beta_info(c, http_mod)
    local beta_available = beta_latest ~= nil
    if beta_available then any_beta_available = true end
    local channel = channels[c.key] == "beta" and beta_available and "beta" or "stable"
    local latest = channel == "beta" and beta_latest or stable_latest
    local stable_state = about.compare_state(inst, stable_latest)
    local beta_state = beta_available
      and about.compare_state(inst, beta_latest) or stable_state
    out[#out + 1] = {
      key = c.key,
      name = c.name,
      channel = channel,
      betaAvailable = beta_available,
      channelStates = {
        stable = stable_state,
        beta = beta_state,
      },
      installed = inst.tag or "",
      latest = (latest and latest.tag) or "",
      installedBuild = about.fmt_date(inst.asset_at),
      latestBuild = about.fmt_date(latest and latest.asset_at),
      installedAsset = about.fmt_asset(inst.id),
      latestAsset = about.fmt_asset(latest and latest.id),
      state = channel == "beta" and beta_state or stable_state,
    }
  end
  return {
    success = true,
    betaAvailable = any_beta_available,
    channel = (channels.slsteam_moon == "beta" and any_beta_available) and "beta" or "stable",
    components = out,
  }
end

-- True when a get_versions result carries at least one resolved latest tag,
-- i.e. the release lookup actually reached the network. An offline probe leaves
-- every component's latest as "", which the caller uses to skip caching a
-- failed fetch.
function about.versions_fetch_reached_network(data)
  if type(data) ~= "table" or type(data.components) ~= "table" then
    return false
  end
  for _, c in ipairs(data.components) do
    if type(c.latest) == "string" and c.latest ~= "" then return true end
  end
  return false
end

-- Start every release lookup concurrently for the tiny menubar boot status.
-- The returned handles are advanced only by poll_update_probe(), so neither an
-- RPC handler nor any Steam thread waits on network I/O.
function about.new_update_probe(opts)
  opts = opts or {}
  local http_mod = opts.http or require("http")
  if type(http_mod.start) ~= "function" or type(http_mod.poll) ~= "function" then
    return nil, "asynchronous HTTP is unavailable"
  end
  local probe = {
    http = http_mod,
    installed = about.read_installed(
      opts.versions_path or about.versions_path(), opts.read_file),
    channels = about.read_channels(
      opts.channels_path or about.channels_path(), opts.read_file),
    tasks = {},
  }
  local include_plugin = opts.include_plugin ~= false
  local include_cloudredirect
  if opts.include_cloudredirect ~= nil then
    include_cloudredirect = opts.include_cloudredirect == true
  else
    include_cloudredirect = type(probe.installed) == "table" and probe.installed.cloudredirect ~= nil
  end
  local request_opts = {
    timeout = 6,
    max_bytes = 2 * 1024 * 1024,
    headers = { ["Accept"] = "application/vnd.github+json", ["User-Agent"] = "lumen" },
  }
  local function start(url)
    local ok, handle = pcall(http_mod.start, url, request_opts)
    return { handle = ok and handle or nil, done = not (ok and handle) }
  end
  probe.mirror = start(about.MIRROR_MANIFEST_URL)
  local probe_components = {}
  for _, component in ipairs(about.COMPONENTS) do
    if include_plugin or component.key ~= "plugin" then
      probe_components[#probe_components + 1] = component
    end
  end
  if include_cloudredirect then
    probe_components[#probe_components + 1] = about.CLOUDREDIRECT_COMPONENT
  end
  for _, component in ipairs(probe_components) do
    probe.tasks[#probe.tasks + 1] = {
      component = component,
      stable = start(about.api_url(component.repo)),
      stable_contents = component.stable_path
        and start(about.stable_contents_api_url(component)) or { done = true },
      beta = component.beta_path and probe.channels[component.key] == "beta"
        and start(about.beta_api_url(component)) or { done = true },
    }
  end
  return probe
end

local function poll_update_slot(http_mod, slot)
  if slot.done then return end
  local ok, done, response = pcall(http_mod.poll, slot.handle)
  if not ok then slot.done = true; return end
  if done ~= true then return end
  slot.done = true
  slot.response = response
  slot.handle = nil
end

function about.poll_update_probe(probe)
  if type(probe) ~= "table" or type(probe.tasks) ~= "table"
      or type(probe.http) ~= "table" then
    return { success = false, pending = false, available = false }
  end
  if probe.result then return probe.result end
  local pending = false
  poll_update_slot(probe.http, probe.mirror)
  if not probe.mirror.done then pending = true end
  for _, task in ipairs(probe.tasks) do
    poll_update_slot(probe.http, task.stable)
    if task.stable_contents then poll_update_slot(probe.http, task.stable_contents) end
    poll_update_slot(probe.http, task.beta)
    if not task.stable.done
        or (task.stable_contents and not task.stable_contents.done)
        or not task.beta.done then
      pending = true
    end
  end
  if pending then return { success = true, pending = true, available = false } end

  local available = false
  local mirror_response = probe.mirror.response
  local mirror_manifest = mirror_response and mirror_response.status == 200
    and about.parse_mirror_manifest(mirror_response.body) or nil
  for _, task in ipairs(probe.tasks) do
    local stable_response = task.stable.response
    local beta_response = task.beta.response
    local stable_latest = stable_response and stable_response.status == 200
      and about.parse_latest_info(stable_response.body, task.component.asset_pat) or nil
    if task.component.stable_path and (not stable_latest or stable_latest.id == nil) then
      local cr = task.stable_contents and task.stable_contents.response
      local cinfo = cr and cr.status == 200 and about.parse_contents_info(cr.body) or nil
      stable_latest = merge_contents_info(stable_latest, cinfo)
    end
    if (not stable_latest or stable_latest.id == nil) and task.component.mirror_key then
      stable_latest = about.mirror_info(mirror_manifest,
        task.component.mirror_key or task.component.key) or stable_latest
    end
    local beta_latest = beta_response and beta_response.status == 200
      and about.parse_beta_info(beta_response.body) or nil
    local requested = probe.channels[task.component.key]
    local latest = requested == "beta" and beta_latest or stable_latest
    if requested == "beta" and not beta_latest then latest = stable_latest end
    local installed = about.installed_entry(probe.installed, task.component.key)
    if about.compare_state(installed, latest) == "update" then available = true end
  end
  probe.result = { success = true, pending = false, available = available }
  return probe.result
end

-- ── Update All: open the user's terminal running the installer ──────────────

-- Known terminal emulators, in preference order, with how each runs a program:
--   dashe    : <bin> -e bash <script>      (xterm, konsole, x-terminal-emulator)
--   dashdash : <bin> -- bash <script>      (gnome-terminal, ptyxis)
--   x        : <bin> -x bash <script>      (xfce4-terminal: -x = exec the rest)
--   direct   : <bin> bash <script>         (kitty)
about.TERMINALS = {
  { bin = "x-terminal-emulator", mode = "dashe" },
  { bin = "gnome-terminal",      mode = "dashdash" },
  { bin = "ptyxis",              mode = "dashdash" },
  { bin = "konsole",             mode = "dashe" },
  { bin = "xfce4-terminal",      mode = "x" },
  { bin = "kitty",               mode = "direct" },
  { bin = "alacritty",           mode = "dashe" },
  { bin = "xterm",               mode = "dashe" },
}

-- detect_terminal(which) -> { bin=, mode= } or nil. `which(bin)` returns true if
-- the binary is on PATH; injectable so tests don't depend on the host.
function about.detect_terminal(which)
  for _, t in ipairs(about.TERMINALS) do
    if which(t.bin) then return t end
  end
  return nil
end

-- launch_argv(term, script) -> array of argv tokens to run `bash <script>` in
-- the given terminal. Pure; the caller quotes/spawns.
function about.launch_argv(term, script)
  if term.mode == "dashe" then
    return { term.bin, "-e", "bash", script }
  elseif term.mode == "dashdash" then
    return { term.bin, "--", "bash", script }
  elseif term.mode == "x" then
    return { term.bin, "-x", "bash", script }
  else -- direct
    return { term.bin, "bash", script }
  end
end

-- Single-quote a token for safe POSIX-shell interpolation.
local function shq(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

-- The bash script the terminal runs: the installer one-liner, then a pause so
-- the window stays open for the user to read the result. No user-controlled
-- input is interpolated (the URL is a constant, and `flags` contains only our
-- fixed option strings), so this is injection-safe. Flags are appended after
-- `bash -s --` so an update keeps the selected channels and install mode.
function about.update_script(install_url, flag)
  local run = "curl -fsSL " .. shq(install_url) .. " | bash"
  local flags = flag
  if type(flags) == "string" then flags = flags ~= "" and { flags } or {} end
  if type(flags) == "table" and #flags > 0 then
    run = run .. " -s -- " .. table.concat(flags, " ")
  end
  return table.concat({
    "#!/usr/bin/env bash",
    "set -u",
    'echo "Updating slsteam-moon / Lumen / LuaTools…"',
    "echo",
    run,
    "status=$?",
    "echo",
    'if [ "$status" -eq 0 ]; then',
    '  echo "Done. Restart Steam to apply the updates."',
    "else",
    '  echo "Update exited with status $status."',
    "fi",
    'read -rp "Press Enter to close this window…" _',
    "",
  }, "\n")
end

-- build_command(argv) -> a detached shell command string (setsid+nohup, output
-- discarded, backgrounded) that survives the caller. argv tokens are quoted.
function about.build_command(argv)
  local parts = {}
  for _, tok in ipairs(argv) do parts[#parts + 1] = shq(tok) end
  return "setsid nohup " .. table.concat(parts, " ") .. " >/dev/null 2>&1 &"
end

-- update_all(opts) -> table {success[, error]}. opts (injectable for tests):
--   which      : PATH probe (defaults to `command -v`)
--   write_file : write the temp script (defaults to io)
--   spawn      : run the detached command (defaults to os.execute)
--   tmp_path   : override the temp script path
--   flag       : extra installer flag to forward (e.g. "--noplugin")
function about.update_all(opts)
  opts = opts or {}
  local which = opts.which or function(bin)
    local f = io.popen("command -v " .. shq(bin) .. " 2>/dev/null", "r")
    if not f then return false end
    local out = f:read("*a") or ""
    f:close()
    return out:gsub("%s+", "") ~= ""
  end
  -- The script is written into a private per-user directory with O_EXCL and
  -- O_NOFOLLOW at mode 0700, under an unpredictable name: a terminal is about to
  -- EXECUTE it, and the old /tmp/lumen-update-<os.time()>.sh could be
  -- pre-created by any local process (as a symlink, redirecting the write; or as
  -- a file it owns, letting it rewrite the contents before the terminal starts).
  local write_file = opts.write_file or privatefs.write_script
  local spawn = opts.spawn or function(cmd) return os.execute(cmd) end

  local term = about.detect_terminal(which)
  if not term then
    return {
      success = false,
      error = "No terminal emulator found. Run the installer manually: "
        .. "curl -fsSL " .. about.INSTALL_URL .. " | bash",
    }
  end

  local script = opts.tmp_path or privatefs.temp_script_path("lumen-update")
  if not script then
    return { success = false, error = "Could not create a private working directory." }
  end
  if not write_file(script, about.update_script(about.INSTALL_URL,
      opts.flags or opts.flag)) then
    return { success = false, error = "Could not write the update script." }
  end

  local argv = about.launch_argv(term, script)
  spawn(about.build_command(argv))
  return { success = true, terminal = term.bin }
end

-- ── Uninstall: open the user's terminal running uninstall.sh ─────────────────
function about.uninstall_script(uninstall_url)
  local run = "curl -fsSL " .. shq(uninstall_url) .. " | bash"
  return table.concat({
    "#!/usr/bin/env bash",
    "set -u",
    'echo "Uninstalling LuaTools / slsteam-moon / Lumen…"',
    "echo",
    run,
    "status=$?",
    "echo",
    'if [ "$status" -eq 0 ]; then',
    '  echo "Uninstall complete."',
    "else",
    '  echo "Uninstall exited with status $status."',
    "fi",
    'read -rp "Press Enter to close..." _',
    "",
  }, "\n")
end

-- uninstall_all(opts) -> table {success, launched[, terminal][, command][, error]}.
-- Reuses the safe terminal-launcher pattern from update_all: temp script lives
-- under privatefs.temp_script_path("lumen-uninstall") (outside ~/.local/share/Lumen
-- so uninstall.sh's pkill cannot terminate the runner) and runs detached.
function about.uninstall_all(opts)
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
  local command = "curl -fsSL " .. about.UNINSTALL_URL .. " | bash"

  local term = about.detect_terminal(which)
  if not term then
    return {
      success = false,
      launched = false,
      command = command,
      error = "No terminal emulator found. Run the uninstaller manually: " .. command,
    }
  end

  local script = opts.tmp_path or privatefs.temp_script_path("lumen-uninstall")
  if not script then
    return {
      success = false,
      launched = false,
      command = command,
      error = "Could not create a private working directory.",
    }
  end
  if not write_file(script, about.uninstall_script(about.UNINSTALL_URL)) then
    return {
      success = false,
      launched = false,
      command = command,
      error = "Could not write the uninstall script.",
    }
  end

  local argv = about.launch_argv(term, script)
  spawn(about.build_command(argv))
  return { success = true, launched = true, terminal = term.bin }
end

-- ── Post-update changelog helpers ────────────────────────────────────────────

local SHA256_HEX = string.rep("%x", 64)
local CHANGELOG_MAX_LEN = 2000

local function normalize_changelog_lang(lang)
  if type(lang) == "string" and lang:lower():find("^pt") then
    return "pt-BR"
  end
  return "en"
end

local function extract_changelog_block(text, tag)
  local esc = tag:gsub("%-", "%%-")
  local open_pat = "<!%-%-%s*lumen%-changelog:" .. esc .. "%s*%-%->"
  local close_pat = "<!%-%-%s*/lumen%-changelog:" .. esc .. "%s*%-%->"
  local _, s = text:find(open_pat)
  if not s then return nil end
  local e = text:find(close_pat, s + 1)
  if not e then return nil end
  return text:sub(s + 1, e - 1)
end

local function strip_checksum_sections(text)
  local out = {}
  local skip_section = false
  local in_code = false
  local code_buf = {}
  local code_has_sha = false

  local function flush_code()
    if #code_buf > 0 and not code_has_sha then
      for _, l in ipairs(code_buf) do out[#out + 1] = l end
    end
    code_buf = {}
    code_has_sha = false
  end

  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    local trimmed = line:gsub("^%s+", ""):gsub("%s+$", "")
    local heading = trimmed:match("^(#+)%s+(.*)$")
    if heading then
      if in_code then in_code = false; flush_code() end
      local htext = trimmed:lower()
      if htext:find("sha%-?256") or htext:find("checksum") then
        skip_section = true
      else
        skip_section = false
        out[#out + 1] = line
      end
    elseif not skip_section then
      if trimmed:find("^```") then
        if in_code then
          code_buf[#code_buf + 1] = line
          in_code = false
          flush_code()
        else
          in_code = true
          code_buf = { line }
          code_has_sha = false
        end
      elseif in_code then
        if trimmed:find(SHA256_HEX) then code_has_sha = true end
        code_buf[#code_buf + 1] = line
      else
        if not trimmed:find(SHA256_HEX) then
          out[#out + 1] = line
        end
      end
    end
  end
  if in_code then flush_code() end
  return table.concat(out, "\n")
end

-- Extract bilingual changelog notes from a GitHub Release body.
-- Looks for <!-- lumen-changelog:pt-BR -->...<!-- /lumen-changelog:pt-BR -->
-- and <!-- lumen-changelog:en -->...<!-- /lumen-changelog:en --> blocks,
-- falling back to en, then to the plain body with HTML comments and SHA-256
-- checksum blocks stripped and length-capped cleanly.
function about.extract_changelog(body, lang)
  if type(body) ~= "string" or body == "" then return "" end
  local normalized = body:gsub("\r\n", "\n"):gsub("\r", "\n")
  local target = normalize_changelog_lang(lang)
  local chosen = extract_changelog_block(normalized, target)
  if not chosen and target ~= "en" then
    chosen = extract_changelog_block(normalized, "en")
  end
  if not chosen then
    chosen = normalized
  end
  -- Strip HTML comments and SHA-256 checksum blocks.
  chosen = chosen:gsub("<!%-%-.-%-%->", "")
  chosen = strip_checksum_sections(chosen)
  chosen = chosen:gsub("\n\n\n+", "\n\n")
  chosen = chosen:gsub("^%s+", ""):gsub("%s+$", "")
  if #chosen > CHANGELOG_MAX_LEN then
    local cut = chosen:sub(1, CHANGELOG_MAX_LEN)
    local last_nl = cut:match("^.*()\n")
    if last_nl and last_nl > 120 then
      cut = cut:sub(1, last_nl - 1)
    end
    chosen = cut:gsub("%s+$", "") .. "…"
  end
  return chosen
end

function about.save_json_atomic(path, data, deps)
  deps = deps or {}
  local write_file = deps.write_file or function(p, body)
    local f = io.open(p, "wb"); if not f then return false end
    local ok = f:write(body); f:close(); return ok and true or false
  end
  local rename = deps.rename or os.rename
  local remove = deps.remove or os.remove
  local tmp = path .. ".tmp"
  local body = json.encode(data)
  if not write_file(tmp, body) then return false, "could not write " .. tostring(path) end
  local ok, err = rename(tmp, path)
  if not ok then
    pcall(remove, tmp)
    return false, err or ("could not replace " .. tostring(path))
  end
  return true
end

function about.changelog_components(installed, include_plugin)
  local list = {}
  for _, c in ipairs(about.COMPONENTS) do
    if include_plugin ~= false or c.key ~= "plugin" then
      list[#list + 1] = c
    end
  end
  if type(installed) == "table" and installed.cloudredirect ~= nil then
    list[#list + 1] = about.OPTIONAL_COMPONENTS.cloudredirect
  end
  return list
end

function about.diff_installed_versions(last_seen, current, include_plugin)
  local changes = {}
  if type(current) ~= "table" then return changes end
  last_seen = type(last_seen) == "table" and last_seen or {}
  for _, c in ipairs(about.changelog_components(current, include_plugin)) do
    local prev = about.installed_entry(last_seen, c.key)
    local curr = about.installed_entry(current, c.key)
    local prev_tag = about.norm_tag(prev.tag)
    local curr_tag = about.norm_tag(curr.tag)
    local changed = false
    if curr_tag and prev_tag ~= curr_tag then
      changed = true
    elseif curr.id ~= nil and tostring(prev.id or "") ~= tostring(curr.id) then
      changed = true
    end
    if changed then
      changes[#changes + 1] = {
        component = c,
        from = prev.tag or "",
        to = curr.tag or "",
        prev = prev,
        curr = curr,
      }
    end
  end
  return changes
end

local function read_raw_file(path, read_file)
  if read_file then return read_file(path) end
  local f = io.open(path, "rb")
  if not f then return nil end
  local d = f:read("*a")
  f:close()
  return d
end

local function beta_fallback_notes(curr)
  local asset = about.fmt_asset(curr and curr.id)
  if asset ~= "" then return "Beta " .. asset end
  return "Beta"
end

-- Non-blocking boot changelog probe.
-- Fresh install (last-seen-versions.json absent): silently seeds from versions.json
-- and marks no pending changelog.
-- Post-update (any component tag or beta sha/asset_id changed): starts non-blocking
-- async HTTP (http.start) for ONLY the changed non-beta components.
function about.init_changelog_check(opts)
  opts = opts or {}
  local versions_path = opts.versions_path or about.versions_path()
  local last_seen_path = opts.last_seen_path or about.last_seen_path()
  local include_plugin = opts.include_plugin ~= false
  local deps = {
    write_file = opts.write_file,
    rename = opts.rename,
    remove = opts.remove,
  }

  local current_raw = read_raw_file(versions_path, opts.read_file)
  if type(current_raw) ~= "string" or current_raw == "" then
    return { status = "idle", pending = false }
  end
  local ok_cur, current = pcall(json.decode, current_raw)
  if not ok_cur or type(current) ~= "table" or next(current) == nil then
    return { status = "idle", pending = false }
  end

  local seen_raw = read_raw_file(last_seen_path, opts.read_file)
  if type(seen_raw) ~= "string" or seen_raw == "" then
    about.save_json_atomic(last_seen_path, current, deps)
    return { status = "seeded", pending = false }
  end
  local ok_seen, last_seen = pcall(json.decode, seen_raw)
  if not ok_seen or type(last_seen) ~= "table" then
    about.save_json_atomic(last_seen_path, current, deps)
    return { status = "seeded", pending = false }
  end

  local changes = about.diff_installed_versions(last_seen, current, include_plugin)
  if #changes == 0 then
    return { status = "up_to_date", pending = false }
  end

  local http_mod = opts.http
  if not http_mod then
    local ok_http, mod = pcall(require, "http")
    if ok_http then http_mod = mod end
  end
  local can_async = type(http_mod) == "table"
    and type(http_mod.start) == "function"
    and type(http_mod.poll) == "function"

  local request_opts = {
    timeout = 6,
    max_bytes = 2 * 1024 * 1024,
    headers = { ["Accept"] = "application/vnd.github+json", ["User-Agent"] = "lumen" },
  }

  local tasks = {}
  local any_loading = false
  for _, ch in ipairs(changes) do
    local is_beta = (ch.curr and ch.curr.channel == "beta")
      or about.norm_tag(ch.to) == "beta"
    local task = {
      key = ch.component.key,
      name = ch.component.name,
      from = ch.from,
      to = ch.to,
      is_beta = is_beta,
      fallback_notes = is_beta and beta_fallback_notes(ch.curr) or "",
      done = true,
      handle = nil,
      response = nil,
    }
    if not is_beta and can_async then
      local ok_s, handle = pcall(http_mod.start, about.api_url(ch.component.repo), request_opts)
      if ok_s and handle then
        task.done = false
        task.handle = handle
        any_loading = true
      end
    end
    tasks[#tasks + 1] = task
  end

  local state = {
    status = any_loading and "loading" or "ready",
    pending = not any_loading,
    current_versions = current,
    last_seen_path = last_seen_path,
    deps = deps,
    http = http_mod,
    tasks = tasks,
  }
  if not any_loading then
    state.items = {}
    for _, task in ipairs(tasks) do
      state.items[#state.items + 1] = {
        key = task.key,
        name = task.name,
        from = task.from,
        to = task.to,
        raw_body = nil,
        fallback_notes = task.fallback_notes,
      }
    end
  end
  return state
end

function about.poll_changelog_check(state)
  if type(state) ~= "table" or state.status ~= "loading" then return state end
  local pending = false
  for _, task in ipairs(state.tasks or {}) do
    if not task.done then
      local ok, done, response = pcall(state.http.poll, task.handle, 0)
      if not ok then
        task.done = true
        task.handle = nil
      elseif done == true then
        task.done = true
        task.response = response
        task.handle = nil
      else
        pending = true
      end
    end
  end
  if pending then return state end

  local items = {}
  for _, task in ipairs(state.tasks or {}) do
    local raw_body = nil
    if task.response and task.response.status == 200 and type(task.response.body) == "string" then
      local ok, data = pcall(json.decode, task.response.body)
      if ok and type(data) == "table" and type(data.body) == "string" and data.body ~= "" then
        raw_body = data.body
      end
    end
    items[#items + 1] = {
      key = task.key,
      name = task.name,
      from = task.from,
      to = task.to,
      raw_body = raw_body,
      fallback_notes = task.fallback_notes,
    }
  end
  state.items = items
  state.status = "ready"
  state.pending = #items > 0
  return state
end

function about.format_pending_changelog(state, lang)
  if type(state) ~= "table" then
    return { success = true, pending = false }
  end
  if state.status == "loading" then
    about.poll_changelog_check(state)
  end
  if state.status == "loading" then
    return { success = true, pending = false, loading = true }
  end
  if state.status ~= "ready" or not state.pending or not state.items or #state.items == 0 then
    return { success = true, pending = false }
  end
  local items = {}
  for _, item in ipairs(state.items) do
    local notes = item.raw_body and about.extract_changelog(item.raw_body, lang) or ""
    if notes == "" then notes = item.fallback_notes or "" end
    items[#items + 1] = {
      key = item.key,
      name = item.name,
      from = item.from,
      to = item.to,
      notes = notes,
    }
  end
  return {
    success = true,
    pending = true,
    items = items,
  }
end

function about.ack_pending_changelog(state)
  if type(state) ~= "table" then return { success = true } end
  local ok = true
  local err = nil
  if state.current_versions and state.last_seen_path then
    ok, err = about.save_json_atomic(state.last_seen_path, state.current_versions, state.deps)
  end
  state.status = "acked"
  state.pending = false
  state.items = nil
  return { success = ok and true or false, error = err }
end

-- Deterministic installer argv for the unified channel. The installer still
-- receives one flag per component for compatibility and independently falls
-- back to Stable when a component has no Beta artifact. --noplugin removes the
-- absent plugin's flag.
function about.channel_flags(channels, no_plugin)
  channels = about.normalize_channels(channels)
  local flags = {
    "--slsteam-channel", channels.slsteam_moon,
  }
  if not no_plugin then
    flags[#flags + 1] = "--plugin-channel"
    flags[#flags + 1] = channels.plugin
  end
  flags[#flags + 1] = "--lumen-channel"
  flags[#flags + 1] = channels.lumen
  if no_plugin then flags[#flags + 1] = "--noplugin" end
  return flags
end

local g_active_changelog_state = nil

function about.poll_registered_changelog()
  if g_active_changelog_state and g_active_changelog_state.status == "loading" then
    about.poll_changelog_check(g_active_changelog_state)
  end
end

-- register(registry[, opts]): install GetAboutVersions / UpdateAll / UninstallAll /
-- GetPendingChangelog / AckPendingChangelog, wrapping the table-returning core in
-- JSON encoding (the dispatch contract). opts.no_plugin (a --noplugin install)
-- drops the LuaTools plugin from the version list and forwards --noplugin to the
-- Update All installer run.
function about.register(registry, opts)
  opts = opts or {}
  local no_plugin = opts.no_plugin and true or false
  local channel_path = opts.channels_path or about.channels_path()
  local update_probe, update_result, update_checked_at
  local changelog_state = about.init_changelog_check({
    include_plugin = not no_plugin,
    versions_path = opts.versions_path,
    last_seen_path = opts.last_seen_path,
    read_file = opts.read_file,
    write_file = opts.changelog_deps and opts.changelog_deps.write_file,
    rename = opts.changelog_deps and opts.changelog_deps.rename,
    remove = opts.changelog_deps and opts.changelog_deps.remove,
    http = opts.http,
  })
  g_active_changelog_state = changelog_state
  -- GetAboutVersions runs on EVERY settings-window open (the tab preloads it),
  -- and get_versions makes synchronous release-API calls that block the single
  -- injector thread while they run. Uncached, each open re-fetched and every
  -- open/close relay queued behind that network I/O, so repeated open/close got
  -- progressively laggier. Releases change rarely, so a short TTL cache keeps
  -- the loop free on subsequent opens. SetAboutChannel clears it (the channel
  -- changes what get_versions returns).
  local versions_cache, versions_cache_at
  local VERSIONS_TTL = 300
  registry.GetAboutVersions = function()
    local now = os.time()
    if versions_cache and versions_cache_at
        and now - versions_cache_at < VERSIONS_TTL then
      return versions_cache
    end
    local data = about.get_versions({
      include_plugin = not no_plugin,
      include_cloudredirect = opts.include_cloudredirect,
      versions_path = opts.versions_path,
      channels_path = channel_path,
      read_file = opts.read_file,
      http = opts.http,
    })
    local encoded = json.encode(data)
    -- Only cache a fetch that actually reached the release API (some component
    -- resolved a latest tag). An offline/failed probe leaves every latest blank;
    -- caching that would keep the tab stale for the whole TTL even after the
    -- network recovers, so let the next open retry instead.
    if about.versions_fetch_reached_network(data) then
      versions_cache, versions_cache_at = encoded, now
    end
    return encoded
  end
  registry.GetAboutUpdateStatus = function()
    local now = os.time()
    if update_result and update_checked_at and now - update_checked_at < 300 then
      return json.encode(update_result)
    end
    if not update_probe then
      update_probe = about.new_update_probe({
        include_plugin = not no_plugin,
        include_cloudredirect = opts.include_cloudredirect,
        versions_path = opts.versions_path,
        channels_path = channel_path,
        read_file = opts.read_file,
        http = opts.http,
      })
      if not update_probe then
        return json.encode({ success = false, pending = false, available = false })
      end
    end
    local status = about.poll_update_probe(update_probe)
    if status.pending ~= true then
      update_result, update_checked_at, update_probe = status, now, nil
    end
    return json.encode(status)
  end
  registry.SetAboutChannel = function(raw)
    local ok_decode, req = pcall(json.decode, raw or "")
    if not ok_decode or type(req) ~= "table" then
      return json.encode({ success = false, error = "invalid request" })
    end
    local deps = opts.channel_deps or {}
    if opts.read_file and deps.read_file == nil then
      deps.read_file = opts.read_file
    end
    local ok, err = about.set_channel(channel_path, req.channel, deps)
    -- The channel drives which tag/state get_versions reports, so a saved change
    -- must drop the cached snapshot; the frontend's follow-up refresh then reads
    -- fresh values for the new channel.
    if ok then versions_cache, versions_cache_at = nil, nil end
    return json.encode({ success = ok and true or false, error = err })
  end
  registry.UpdateAll = function()
    local channels = about.read_channels(channel_path, opts.read_file)
    return json.encode(about.update_all({
      flags = about.channel_flags(channels, no_plugin),
    }))
  end
  registry.UninstallAll = function()
    return json.encode(about.uninstall_all(opts.uninstall_opts))
  end
  registry.GetPendingChangelog = function(raw)
    local lang = "en"
    if type(raw) == "string" and raw ~= "" then
      local ok_decode, req = pcall(json.decode, raw)
      if ok_decode and type(req) == "table" and type(req.lang) == "string" then
        lang = req.lang
      end
    end
    return json.encode(about.format_pending_changelog(changelog_state, lang))
  end
  registry.AckPendingChangelog = function()
    return json.encode(about.ack_pending_changelog(changelog_state))
  end
  return registry
end

return about
