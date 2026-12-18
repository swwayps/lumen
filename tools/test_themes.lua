package.path = (os.getenv("LUMEN_LUA_DIR") or "lua") .. "/?.lua;" .. package.path

local json = require("json")
local themes = require("themes")
local engine = require("themeengine")
local b64 = require("b64")
local fs = require("fs")

local function eq(a, b, msg) assert(a == b, (msg or "mismatch") .. ": " .. tostring(a) .. " ~= " .. tostring(b)) end

local d = themes.default_config()
eq(d.enabled, false, "disabled by default")
eq(d.allow_javascript, true, "javascript defaults on")
eq(d.force_default_theme, false, "external default-theme override defaults off")
eq(themes.active_key({
  enabled=true, active="Fixture", force_default_theme=true,
}), nil, "external override suppresses the configured custom theme")
eq(themes.active_key({
  enabled=true, active="Fixture", force_default_theme=false,
}), "Fixture", "custom theme remains active when the override is off")
do
  local path = "/tmp/lumen-theme-override-test-" .. tostring(os.time()) .. ".json"
  local file = assert(io.open(path, "w"))
  file:write('{"enabled":true,"active":"Fixture","force_default_theme":true}')
  file:close()
  local forced = themes.load_config(path)
  eq(forced.force_default_theme, true, "themes.json persists the external override")
  eq(themes.active_key(forced), nil, "themes.json override selects the default Steam theme")
  assert(themes.consume_default_override(forced, path))
  local consumed = themes.load_config(path)
  eq(consumed.force_default_theme, false, "default-theme override resets after a safe boot")
  eq(consumed.enabled, true, "consuming the override preserves theme enablement")
  eq(consumed.active, "Fixture", "consuming the override preserves the selected theme")
  os.remove(path)
end
eq(#engine.DEFAULT_PATCHES, 14, "complete default table")
eq(assert(b64.decode(b64.encode("theme\0bytes"))), "theme\0bytes", "base64 round trip")
eq(json.encode(themes.list("/tmp/lumen-themes-path-that-does-not-exist")), "[]", "empty theme list is JSON array")

-- Installed themes are shown in download/install order, newest first. Existing
-- themes without metadata can fall back to the filesystem timestamp, but a
-- persisted origin timestamp is authoritative and deterministic.
do
  local root = "/tmp/lumen-theme-order-test-" .. tostring(os.time())
  fs.create_directories(root .. "/alpha")
  fs.create_directories(root .. "/zulu")
  local alpha = assert(io.open(root .. "/alpha/skin.json", "w"))
  alpha:write('{"name":"Alpha","author":"A","description":"Older"}')
  alpha:close()
  local zulu = assert(io.open(root .. "/zulu/skin.json", "w"))
  zulu:write('{"name":"Zulu","author":"Z","description":"Newest"}')
  zulu:close()
  local ordered = themes.list(root, {
    alpha = { installed_at = 100 },
    zulu = { installed_at = 200 },
  })
  eq(ordered[1].native, "zulu", "newest downloaded theme is listed first")
  eq(ordered[2].native, "alpha", "oldest downloaded theme is listed last")
  fs.remove_all(root)
end

assert(themes.validate_manifest({ name="T", author="A", description="D", Patches={} }))
assert(themes.validate_manifest({ name="T", author="A", description="D", Patches={{
  MatchRegexString=".DesktopUI", TargetCss={"dist/client.css","dist/shared.css"},
  TargetJs={"dist/client.js","dist/shared.js"},
}} }), "Millennium patch target arrays are valid")
assert(not themes.validate_manifest({ name="T", author="A", description="D",
  Patches={{ MatchRegexString=".*", TargetCss="../escape.css" }} }))
assert(not themes.validate_manifest({ name="T", author="A", description="D",
  Patches={{ MatchRegexString=".*", TargetCss={"safe.css","../escape.css"} }} }),
  "every member of a target array is path-validated")

local got_url, posted
local fake = {
  get = function(url)
    got_url = url
    return { status=200, body=json.encode({ name="Theme", skin_data={ name="Theme", author="A",
      description="D", github={ owner="Owner", repo_name="Repo" } } }) }
  end,
  post = function(url, body)
    posted = {url=url, body=json.decode(body)}
    return { status=200, body=json.encode({data={download="https://example.invalid/theme.zip",latestHash="abc"}}) }
  end,
}
local item = assert(themes.lookup("zQndv1rI0FXLh3QTRgOL", {http=fake}))
eq(item.owner, "Owner"); eq(item.repo, "Repo")
assert(got_url:match("zQndv1rI0FXLh3QTRgOL$"))
assert(not themes.lookup("short", {http=fake}))

-- PopupManager can create a window before that target has its own CDP Fetch
-- handler. The lightweight hook must keep the default Steam body hidden until
-- its virtual theme stylesheets finish loading, then reveal it (with a timeout
-- fail-safe so a malformed theme can never leave a permanent blank window).
do
  local root = "/tmp/lumen-theme-prepaint-test-" .. tostring(os.time())
  local dir = root .. "/Fixture"
  fs.create_directories(dir .. "/fonts")
  local manifest = assert(io.open(dir .. "/skin.json", "w"))
  manifest:write('{"name":"Fixture","author":"A","description":"D","Patches":[' ..
    '{"MatchRegexString":"^Steam$","TargetCss":"libraryroot.custom.css"}],' ..
    '"RootColors":"colors.css",' ..
    '"Steam-WebKit":"webkit.css",' ..
    '"Conditions":{"Z last":{"default":"on","values":{"on":{"TargetCss":{' ..
    '"affects":["^Steam$"],"src":"z.css"}}}},' ..
    '"A first":{"default":"on","values":{"on":{"TargetCss":{' ..
    '"affects":["^Steam$"],"src":"a.css"}}}}}}')
  manifest:close()
  local font = assert(io.open(dir .. "/fonts/fixture.woff2", "wb"))
  font:write("fixture-font")
  font:close()
  local fallback_font = assert(io.open(dir .. "/fonts/fixture.woff", "wb"))
  fallback_font:write("redundant-fixture-fallback")
  fallback_font:close()
  local large_font_bytes = string.rep("large-font-fixture", 70000)
  local large_font = assert(io.open(dir .. "/fonts/large.woff2", "wb"))
  large_font:write(large_font_bytes)
  large_font:close()
  local css = assert(io.open(dir .. "/libraryroot.custom.css", "w"))
  css:write('@font-face{font-family:Fixture;src:url("./fonts/fixture.woff2") format("woff2"),' ..
    'url("./fonts/fixture.woff") format("woff")}' ..
    '@font-face{font-family:Large;src:url("./fonts/large.woff2")}' ..
    'body{background:#123}')
  css:close()
  local colors = assert(io.open(dir .. "/colors.css", "w"))
  colors:write(':root{--arbitrary-surface:#112233;--arbitrary-accent:rgb(220, 80, 40);}')
  colors:close()
  local webkit = assert(io.open(dir .. "/webkit.css", "w"))
  webkit:write("body{--webkit-only-marker:1}")
  webkit:close()
  local zcss = assert(io.open(dir .. "/z.css", "w")); zcss:write("body{color:#aaa}"); zcss:close()
  local acss = assert(io.open(dir .. "/a.css", "w")); acss:write("body{color:#bbb}"); acss:close()
  local parsed = assert(themes.read_manifest(dir))
  assert(parsed.__condition_order[1] == "Z last"
      and parsed.__condition_order[2] == "A first",
    "condition cascade order follows skin.json declaration order")
  local runtime = assert(engine.build({enabled=true,allow_javascript=true,
    active="Fixture",preferences={Fixture={__rootcolors={
      ["arbitrary-surface"]="#334455",
    }}},origins={Fixture={commit="test"}}}, root))
  assert(runtime.assets.js[1]:find("__lumenThemePaletteSeed", 1, true)
      and runtime.assets.js[1]:find("arbitrary%-surface")
      and runtime.assets.js[1]:find("#334455", 1, true)
      and runtime.assets.js[1]:find("arbitrary%-accent")
      and runtime.popup_hook:find("__lumenThemePaletteSeed", 1, true),
    "every target receives effective RootColors and the active theme revision as a palette seed")
  assert(runtime.assets.js[1]:find('indexOf("lumen-theme-"+P.native+"-")', 1, true),
    "full bootstrap preserves synchronous nodes belonging to the active theme")
  assert(runtime.assets.js[1]:find('"promotePopup":false', 1, true)
      and runtime.assets.js[1]:find("if(previous.length)return", 1, true)
      and not runtime.assets.js[1]:find("P.promotePopup", 1, true),
    "full bootstrap preserves prepaint popup CSS instead of parsing the same theme twice")
  assert(runtime.assets.js[1]:find('"browserOnly":true', 1, true)
      and runtime.assets.js[1]:find('a.browserOnly&&location.hostname==="steamloopback.host"', 1, true),
    "Steam-WebKit assets are excluded from internal steamloopback documents")
  assert(not runtime.popup_hook:find("webkit%-only%-marker"),
    "popup hook does not carry Store/Community CSS that can never match a native menu")
  assert(type(runtime.assets.webkit_early_js) == "string"
      and runtime.assets.webkit_early_js:find("webkit-only-marker", 1, true)
      and runtime.assets.webkit_early_js:find("steamloopback.host", 1, true),
    "remote Store/Community pages receive an inline document-start WebKit CSS bootstrap")
  for _, bundle in ipairs({ runtime.assets.js[1], runtime.assets.webkit_early_js }) do
    assert(bundle:find("lumen-luatools-icon-compat", 1, true),
      "compat style id is emitted in both full and early WebKit bootstraps")
    assert(bundle:find(".apphub_OtherSiteInfo:has(.luatools-button,.luatools-restart-button,.luatools-remove-button,.luatools-fixes-button,.luatools-proton-btn)", 1, true),
      "compat CSS protects .apphub_OtherSiteInfo when it holds LuaTools Store buttons")
    assert(bundle:find(".luatools-header-button", 1, true)
        and bundle:find(">span", 1, true)
        and bundle:find("visibility:visible!important", 1, true)
        and bundle:find("opacity:1!important", 1, true)
        and bundle:find("position:relative!important", 1, true)
        and bundle:find("z-index:21!important", 1, true),
      "compat CSS enforces theme-agnostic visibility, opacity, positioning, and z-index for LuaTools buttons and span children")
    assert(not bundle:find("SpaceTheme", 1, true),
      "LuaTools Store compat CSS never hardcodes a specific theme name")
  end
  assert(runtime.popup_hook:find('name==="SP Desktop_uid0"||href.indexOf("browserType=4")>=0', 1, true),
    "main shell matches ^Steam$ immediately after RestartJSContext even before document.title is set")
  assert(runtime.popup_hook:find("querySelector", 1, true)
      and runtime.assets.js[1]:find("querySelector", 1, true),
    "surface matchers support CSS attribute selectors used by Millennium themes")
  assert(not runtime.popup_hook:find("d.querySelector(m.classSel)", 1, true)
      and runtime.popup_hook:find("probe.indexOf(m.classSel)>=0", 1, true)
      and runtime.assets.js[1]:find("probe.indexOf(x)>=0", 1, true),
    "class surface matchers check root html/body classes instead of matching hidden DOM descendants")
  assert(runtime.assets.shared_reload_guard_js == runtime.popup_guard_hook
      and runtime.assets.shared_reload_theme_js == runtime.popup_hook,
    "runtime exposes document-start reload hooks for SharedJSContext")
  assert(runtime.assets.js[1]:find("z.css", 1, true)
      < runtime.assets.js[1]:find("a.css", 1, true),
    "condition assets retain their manifest cascade order")
  assert(runtime.popup_hook:find("lumen%-theme%-prepaint"),
    "popup hook installs a prepaint guard")
  assert(type(runtime.popup_guard_hook) == "string"
      and #runtime.popup_guard_hook < 8192,
    "cold boot uses a tiny prepaint hook instead of evaluating the compiled theme")
  assert(runtime.popup_guard_hook:find("AddPopupCreatedCallback", 1, true)
      and runtime.popup_guard_hook:find("lumen%-theme%-prepaint")
      and runtime.popup_guard_hook:find("2500", 1, true)
      and not runtime.popup_guard_hook:find("8000", 1, true),
    "the tiny hook guards existing and future popups with a tight 2500ms fail-safe")
  assert(runtime.popup_hook:find('document.title==="SharedJSContext"', 1, true)
      and runtime.popup_hook:find('location.pathname==="/index.html"', 1, true)
      and runtime.popup_hook:find('IN_STEAMUI_SHARED_CONTEXT=true', 1, true),
    "popup hook matches SharedJSContext on both steamrt64 and legacy clients")
  assert(runtime.popup_hook:find("trapPopupManager()", 1, true)
      and runtime.popup_hook:find('Object.defineProperty(window,"g_PopupManager"', 1, true),
    "popup hook traps g_PopupManager assignment before first paint")
  assert(runtime.popup_guard_hook:find("Object.defineProperty", 1, true)
      and runtime.popup_guard_hook:find('"g_PopupManager"', 1, true),
    "the file preloader traps PopupManager assignment before library.js can create a popup")
  assert(not runtime.popup_guard_hook:find("body{background:#123}", 1, true)
      and not runtime.popup_guard_hook:find("data:font/woff2", 1, true),
    "the prepaint hook carries no theme CSS or embedded fonts")
  assert(runtime.popup_hook:find("!already||hold", 1, true),
    "an idempotent popup refresh never hides an already-themed visible window")
  assert(runtime.popup_hook:find("addEventListener", 1, true)
      and runtime.popup_hook:find('"load"', 1, true),
    "popup hook waits for virtual stylesheets")
  assert(runtime.popup_hook:find("8000", 1, true),
    "popup prepaint guard has a bounded fail-safe")
  assert(runtime.popup_hook:find("__lumenOriginalFocus", 1, true)
      and runtime.popup_hook:find("__lumenPendingPopupFocus", 1, true)
      and runtime.popup_hook:find("firstElementChild", 1, true),
    "a cold context menu defers its first native focus until React has committed content")
  assert(runtime.popup_hook:find("__lumenPopupContentObserver", 1, true)
      and runtime.popup_hook:find("MutationObserver", 1, true),
    "cold popup readiness is event-driven instead of adding a permanent polling loop")
  assert(runtime.popup_hook:find("setTimeout(function(){original.apply", 1, true),
    "the deferred native focus yields one turn for Steam's own menu resize")
  assert(runtime.assets.js[1]:find('if(n.id==="lumen-theme-prepaint"', 1, true)
      and runtime.popup_hook:find('if(n.id==="lumen-theme-prepaint"', 1, true),
    "theme cleanup preserves the prepaint guard in both full and popup bootstraps")
  assert(runtime.popup_hook:find("createflags=4538378", 1, true),
    "a context-menu document remains guarded before Steam assigns its body classes")
  assert(not runtime.popup_hook:find("body{background:#123}", 1, true),
    "popup hook serves file-backed CSS via shared <link> instead of inlining full CSS bodies")
  assert(runtime.popup_asset_root == dir,
    "native preload exposes the active theme directory as its local asset root")
  assert(not runtime.popup_hook:find("data:font\\/woff2;base64", 1, true)
      and not runtime.popup_hook:find(b64.encode("fixture-font"), 1, true)
      and not runtime.popup_hook:find(b64.encode(large_font_bytes):sub(1, 128), 1, true),
    "popup hook never embeds font binaries into its parser-blocking bootstrap")
  assert(runtime.popup_hook:find(json.encode("https://steamloopback.host/lumen-theme-assets/libraryroot.custom.css?lumen-theme=Fixture%3Atest"), 1, true)
      and runtime.popup_hook:find(json.encode("https://steamloopback.host/lumen-theme-assets/colors.css?lumen-theme=Fixture%3Atest"), 1, true),
    "popup CSS loads file-backed stylesheets from the same-origin native asset mount")
  assert(runtime.popup_hook:find("--arbitrary-surface:#334455;", 1, true),
    "generated inline :root overrides remain inlined as <style> in popup hook")
  assert(not runtime.popup_hook:find("lumen-theme.local/Fixture/test/fonts/fixture.woff2", 1, true),
    "pre-login assets never depend on the later CDP virtual provider")
  local cdp_fallback = assert(engine.build({enabled=true,allow_javascript=true,
    active="Fixture",preferences={Fixture={__rootcolors={accent="#ff00aa"},
      radius=8,variant="Rounded"}},origins={Fixture={commit="test"}}},
    root, { native_preload = false }))
  assert(cdp_fallback.popup_hook:find("lumen-theme.local\\/Fixture\\/test\\/fonts\\/fixture.woff2", 1, true)
      and not cdp_fallback.popup_hook:find("steamloopback.host\\/lumen-theme-assets\\/", 1, true),
    "CDP fallback rewrites popup asset URLs to lumen-theme.local instead of steamloopback.host")
  assert(runtime.popup_hook:find("setInterval", 1, true)
      and runtime.popup_hook:find("g_PopupManager", 1, true),
    "popup hook waits for PopupManager during cold boot")
  assert(runtime.popup_hook:find("__lumenDocumentThemeArmed", 1, true),
    "the universal bootstrap arms each document only once per theme revision")
  assert(not runtime.popup_hook:find("requestAnimationFrame", 1, true),
    "hidden SharedJSContext cleanup never depends on a visual animation frame")
  assert(runtime.popup_hook:find("MillenniumWindow_ContextMenu", 1, true)
      and runtime.popup_hook:find("replace(/[^a-zA-Z0-9]/g", 1, true),
    "popup hook adds Millennium context-menu compatibility breadcrumbs")
  local document_hook = runtime.assets.document_bootstrap_source
  assert(type(document_hook) == "string" and document_hook ~= runtime.popup_hook,
    "page targets receive a lightweight loader, not the compiled theme body")
  assert(#document_hook < 4096,
    "per-document registration stays small enough to install across every Steam target")
  assert(document_hook:find("lumen%-theme%-prepaint")
      and document_hook:find("import(", 1, true),
    "the loader hides the default document before importing the compiled theme")
  assert(document_hook:find("createflags=4538378", 1, true)
      and document_hook:find("setTimeout(reveal,8000)", 1, true),
    "a native menu keeps the prepaint guard when its early module import is unavailable")
  assert(document_hook:find("MutationObserver", 1, true)
      and not document_hook:find("queueMicrotask", 1, true),
    "a document without <html> waits passively instead of starving the parser")
  assert(not document_hook:find("g_PopupManager", 1, true),
    "ordinary page loaders do not poll for SharedJSContext-only globals")
  assert(runtime.assets.shared_bootstrap_source == document_hook,
    "SharedJSContext uses the same small loader on future documents")
  assert(runtime.assets.bypass_csp == true,
    "theme JavaScript explicitly opts the browser gateway into CSP bypass")
  assert(runtime.assets.browser_gateway ~= true,
    "production themes never activate Steam's incompatible browser auto-attach")
  local bootstrap_url = runtime.assets.document_bootstrap_url
  assert(type(bootstrap_url) == "string"
      and document_hook:find(json.encode(bootstrap_url), 1, true),
    "the loader imports its versioned virtual bootstrap URL")
  assert(bootstrap_url:find("/__lumen_bootstrap%-%x+%.js$"),
    "the bootstrap URL changes with its implementation to avoid a stale module cache")
  local bootstrap_body, bootstrap_mime = runtime.assets.virtual_provider(bootstrap_url)
  assert(bootstrap_body == runtime.popup_hook
      and bootstrap_mime:find("javascript", 1, true),
    "the virtual provider serves the compiled universal theme bootstrap once")
  local no_js = assert(engine.build({enabled=true,allow_javascript=false,
    active="Fixture",preferences={},origins={Fixture={commit="test"}}}, root))
  assert(no_js.assets.bypass_csp == false
      and no_js.assets.document_bootstrap_source == no_js.popup_hook,
    "disabling theme JavaScript avoids CSP bypass and injects CSS bootstrap directly")

  -- A manifest may reuse one stylesheet for RootColors and Steam-WebKit. The
  -- WebKit route is browser-only, but the RootColors route must still reach
  -- native popups instead of inheriting that restriction through deduplication.
  local shared_dir = root .. "/SharedPath"
  fs.create_directories(shared_dir)
  local shared_manifest = assert(io.open(shared_dir .. "/skin.json", "w"))
  shared_manifest:write('{"name":"Shared Path","author":"A","description":"D",' ..
    '"RootColors":"shared.css","Steam-WebKit":"shared.css"}')
  shared_manifest:close()
  local shared_css = assert(io.open(shared_dir .. "/shared.css", "w"))
  shared_css:write(":root{--shared-path-marker:#123456}")
  shared_css:close()
  local shared_runtime = assert(engine.build({enabled=true,allow_javascript=true,
    active="SharedPath",preferences={},origins={SharedPath={commit="test"}}}, root))
  assert(shared_runtime.popup_hook:find(json.encode("https://steamloopback.host/lumen-theme-assets/shared.css?lumen-theme=SharedPath%3Atest"), 1, true),
    "a RootColors file reused by Steam-WebKit remains available to native popups")
  fs.remove_all(root)
end

-- Review fixes: manifest path normalization & traversal rejection, ZIP symlink
-- pre-check, CSS injection hardening, HTTPS-only download policy, and
-- stale-config-safe override consume.
do
  -- Legitimate Millennium skin.json relative path conventions normalize cleanly.
  local m_dot = assert(themes.validate_manifest({ name="T", author="A", description="D",
    RootColors="./colors.css", ["Steam-WebKit"]="./src/css/webkit.css" }),
    "RootColors and Steam-WebKit accept leading ./")
  eq(m_dot.RootColors, "colors.css", "leading ./ is stripped from RootColors")
  eq(m_dot["Steam-WebKit"], "src/css/webkit.css", "leading ./ is stripped from Steam-WebKit")

  local m_slash = assert(themes.validate_manifest({ name="T", author="A", description="D",
    RootColors="/colors.css" }), "RootColors accepts leading / relative to theme root")
  eq(m_slash.RootColors, "colors.css", "leading / is stripped to theme-relative path")

  local m_empty = assert(themes.validate_manifest({ name="T", author="A", description="D",
    RootColors="", ["Steam-WebKit"]="" }), "empty string means no asset file")
  eq(m_empty.RootColors, nil, "empty RootColors normalizes to nil")
  eq(m_empty["Steam-WebKit"], nil, "empty Steam-WebKit normalizes to nil")

  local m_win = assert(themes.validate_manifest({ name="T", author="A", description="D",
    RootColors="css\\root.css",
    Patches={{ MatchRegexString=".*", TargetCss="css//main.css?v=2" }},
    Conditions={ Mode={ values={ on={ TargetJs={ src="sub\\good.js" } } } } } }),
    "Windows backslashes and redundant slashes/queries normalize cleanly")
  eq(m_win.RootColors, "css/root.css", "backslashes normalize to forward slashes")
  eq(m_win.Patches[1].TargetCss, "css/main.css", "redundant slashes and query strings normalize")
  eq(m_win.Conditions.Mode.values.on.TargetJs.src, "sub/good.js", "Conditions TargetJs.src normalizes backslashes")

  -- Actual path traversal, drive letters, UNC paths, and control chars remain rejected.
  assert(not themes.validate_manifest({ name="T", author="A", description="D",
    RootColors="../escape.css" }), "RootColors rejects ../ traversal")
  assert(not themes.validate_manifest({ name="T", author="A", description="D",
    RootColors="/../escape.css" }), "RootColors rejects /../ traversal")
  assert(not themes.validate_manifest({ name="T", author="A", description="D",
    RootColors="a/../../etc/passwd" }), "RootColors rejects nested ../../ traversal")
  assert(not themes.validate_manifest({ name="T", author="A", description="D",
    RootColors="C:\\Windows\\win.ini" }), "RootColors rejects Windows drive letters")
  assert(not themes.validate_manifest({ name="T", author="A", description="D",
    ["Steam-WebKit"]="//evil.example/a.css" }), "Steam-WebKit rejects protocol-relative/UNC paths")
  assert(not themes.validate_manifest({ name="T", author="A", description="D",
    RootColors="foo\0bar.css" }), "RootColors rejects NUL bytes")
  assert(not themes.validate_manifest({ name="T", author="A", description="D",
    Conditions={ Mode={ values={ on={ TargetCss={ src="../bad.css" } } } } } }),
    "Conditions TargetCss.src rejects traversal")
  assert(not themes.validate_manifest({ name="T", author="A", description="D",
    Conditions={ Mode={ values={ on={ TargetJs={ src="sub\\..\\bad.js" } } } } } }),
    "Conditions TargetJs.src rejects backslash traversal")

  -- ZIP symlink pre-check before extraction.
  local tmp = "/tmp/lumen-theme-zip-sec-" .. tostring(os.time())
  fs.create_directories(tmp)
  local zpath = tmp .. "/symlink.zip"
  local py_rc = os.execute("python3 -c 'import zipfile; zf=zipfile.ZipFile(\"" .. zpath .. "\",\"w\"); "
    .. "zf.writestr(\"t/skin.json\",\"{\\\"name\\\":\\\"T\\\",\\\"author\\\":\\\"A\\\",\\\"description\\\":\\\"D\\\"}\"); "
    .. "zi=zipfile.ZipInfo(\"t/link\"); zi.create_system=3; zi.external_attr=(0o120777<<16); "
    .. "zf.writestr(zi,\"/etc/passwd\"); zf.close()'")
  if py_rc == true or py_rc == 0 then
    local ok, err = themes.import_zip(zpath, nil, tmp .. "/root")
    assert(not ok and tostring(err):find("symbolic links", 1, true),
      "import_zip rejects symlink entries before extraction: " .. tostring(err))
  end
  fs.remove_all(tmp)

  -- CSS injection hardening for slider and RootColors values.
  local css_root = "/tmp/lumen-theme-css-sec-" .. tostring(os.time())
  local css_dir = css_root .. "/SecTheme"
  fs.create_directories(css_dir)
  local mf = assert(io.open(css_dir .. "/skin.json", "w"))
  mf:write(json.encode({
    name="SecTheme", author="A", description="D",
    RootColors="colors.css",
    Conditions={
      BadVar={ default=4, slider={ cssVariable="--x;body{display:none}", min=0, max=10, unit="px" } },
      BadUnit={ default=4, slider={ cssVariable="--good-var", min=0, max=10, unit="px;body{color:red}" } },
      GoodSlider={ default=8, slider={ cssVariable="--radius", min=0, max=16, unit="px" } },
    },
  }))
  mf:close()
  local cf = assert(io.open(css_dir .. "/colors.css", "w"))
  cf:write(":root{--accent:#112233;--bg:#000000;}")
  cf:close()
  local rt = assert(engine.build({
    enabled=true, allow_javascript=false, active="SecTheme",
    preferences={ SecTheme={ __rootcolors={
      accent="#123;body{display:none}",
      bg="#222222",
    } } },
    origins={ SecTheme={ commit="sec1" } },
  }, css_root))
  assert(not rt.popup_hook:find("display:none", 1, true), "malicious CSS variable/value is stripped")
  assert(not rt.popup_hook:find("color:red", 1, true), "malicious slider unit is stripped")
  assert(rt.popup_hook:find("--radius:8px;", 1, true), "valid slider CSS variable is emitted")
  assert(rt.popup_hook:find("--bg:#222222;", 1, true), "valid RootColors override is emitted")
  fs.remove_all(css_root)

  -- Remote download URL hardening: reject http:// and pass https_only + max_bytes.
  local dl_opts
  local http_bad = {
    get = function(url, opts)
      if url:find("/api/v2/details/", 1, true) then
        return { status=200, body=json.encode({ name="T", skin_data={ name="T", author="A",
          description="D", github={ owner="O", repo_name="R" } } }) }
      end
      dl_opts = opts
      return { status=500, body="" }
    end,
    post = function()
      return { status=200, body=json.encode({ data={ download="http://insecure.invalid/theme.zip", latestHash="h1" } }) }
    end,
  }
  local ok_http, err_http = themes.install_id("zQndv1rI0FXLh3QTRgOL", { http=http_bad })
  assert(not ok_http and tostring(err_http):find("https://", 1, true),
    "install_id rejects non-https download URLs")
  assert(dl_opts == nil, "insecure download URL is rejected before http.get")

  local http_opts_check = {
    get = function(url, opts)
      if url:find("/api/v2/details/", 1, true) then
        return { status=200, body=json.encode({ name="T", skin_data={ name="T", author="A",
          description="D", github={ owner="O", repo_name="R" } } }) }
      end
      dl_opts = opts
      return { status=500, body="" }
    end,
    post = function()
      return { status=200, body=json.encode({ data={ download="https://secure.invalid/theme.zip", latestHash="h1" } }) }
    end,
  }
  themes.install_id("zQndv1rI0FXLh3QTRgOL", { http=http_opts_check })
  assert(dl_opts and dl_opts.https_only == true and dl_opts.max_bytes == 96 * 1024 * 1024,
    "install_id passes https_only=true and max_bytes=96MiB to http.get")

  -- consume_default_override re-reads current themes.json instead of writing stale config.
  local ov_path = "/tmp/lumen-theme-stale-override-" .. tostring(os.time()) .. ".json"
  local f1 = assert(io.open(ov_path, "w"))
  f1:write('{"enabled":true,"active":"OldTheme","force_default_theme":true}')
  f1:close()
  local stale = themes.load_config(ov_path)
  local f2 = assert(io.open(ov_path, "w"))
  f2:write('{"enabled":true,"active":"NewTheme","force_default_theme":true}')
  f2:close()
  assert(themes.consume_default_override(stale, ov_path))
  local after = themes.load_config(ov_path)
  eq(after.force_default_theme, false, "override flag is cleared")
  eq(after.active, "NewTheme", "newer themes.json changes are preserved when consuming override")
  os.remove(ov_path)
end

-- Regression: consecutive A -> B -> C theme switches must swap stylesheets
-- atomically (stage new nodes before removing stale ones, wait for pending
-- <link> loads before dismissing the transition overlay, cancel superseded
-- in-flight swaps via __lumenThemeSwapGen, distinguish same-theme preference
-- rebuilds via build hash, and chain g_PopupManager accessors in the guard).
do
  local root = "/tmp/lumen-theme-atomic-swap-" .. tostring(os.time())
  local dir_a = root .. "/ThemeA"
  fs.create_directories(dir_a)
  local mf = assert(io.open(dir_a .. "/skin.json", "w"))
  mf:write(json.encode({
    name="Theme A", author="A", description="D",
    Patches={{ MatchRegexString="^Steam$", TargetCss="main.css" }},
    RootColors="colors.css",
    ["Steam-WebKit"]="webkit.css",
  }))
  mf:close()
  local f1 = assert(io.open(dir_a .. "/main.css", "w")); f1:write("body{background:#111}"); f1:close()
  local f2 = assert(io.open(dir_a .. "/colors.css", "w")); f2:write(":root{--bg:#111;}"); f2:close()
  local f3 = assert(io.open(dir_a .. "/webkit.css", "w")); f3:write("body{color:#eee}"); f3:close()

  local rt1 = assert(engine.build({
    enabled=true, allow_javascript=true, active="ThemeA",
    preferences={ ThemeA={ __rootcolors={ bg="#111111" } } },
    origins={ ThemeA={ commit="same-commit" } },
  }, root))
  local rt2 = assert(engine.build({
    enabled=true, allow_javascript=true, active="ThemeA",
    preferences={ ThemeA={ __rootcolors={ bg="#222222" } } },
    origins={ ThemeA={ commit="same-commit" } },
  }, root))

  local js1 = rt1.assets.js[1]
  local build1 = js1:match('"build":"(%x+)"')
  local build2 = rt2.assets.js[1]:match('"build":"(%x+)"')
  assert(build1 and build2 and build1 ~= build2,
    "build hash changes when theme preferences change even with the same commit revision")
  assert(js1:find("__lumenThemeSwapGen", 1, true)
      and js1:find("pendingLinks", 1, true)
      and js1:find("commitSwap", 1, true),
    "runtime bootstrap stages new stylesheets and cancels superseded swaps")
  local append_pos = assert(js1:find("(document.head||document.documentElement).appendChild(s)", 1, true))
  local remove_pos = assert(js1:find("staleNodes.forEach(function(n){if(n&&n.parentNode)n.remove();})", 1, true))
  assert(remove_pos < append_pos and js1:find("if(pendingLinks.length===0)", 1, true),
    "stale nodes are removed only inside commitSwap after staging new links")
  assert(rt1.popup_hook:find("__lumenStaleThemeNodes", 1, true)
      and rt1.popup_hook:find("lumenThemeBuild", 1, true),
    "popup hook tracks build hash and defers stale node removal while links load")
  assert(rt1.assets.webkit_early_js:find("staleNodes.forEach", 1, true)
      and rt1.assets.webkit_early_js:find("lumenThemeBuild", 1, true),
    "webkit early bootstrap removes stale nodes only after appending new styles")
  assert(rt1.popup_guard_hook:find("origGet", 1, true)
      and rt1.popup_guard_hook:find("origSet", 1, true),
    "popup prepaint guard chains existing g_PopupManager accessors instead of clobbering popup_hook")
  assert(rt1.popup_hook:find("var pendingLink=hasPendingLink||", 1, true),
    "popup hook keeps stale nodes while any non-stale <link> stylesheet is still loading across repeated patch calls")
  fs.remove_all(root)
end

-- Regression: multi-file @import CSS themes and subdirectory paths with spaces/
-- special characters must keep lumen-theme-runtime.js tiny (a few KB) by serving
-- file-backed popup CSS via shared <link rel="stylesheet"> URLs under
-- https://steamloopback.host/lumen-theme-assets/, while generated :root overrides
-- remain inline <style>.
do
  local root = "/tmp/lumen-theme-link-popup-" .. tostring(os.time())
  local dir = root .. "/HeavyTheme"
  fs.create_directories(dir .. "/sub dir/parts")
  local mf = assert(io.open(dir .. "/skin.json", "w"))
  mf:write(json.encode({
    name="Heavy Theme", author="A", description="D",
    Patches={{ MatchRegexString="^Steam$", TargetCss="sub dir/entry (1)+v2.css" }},
    RootColors="colors.css",
    Conditions={
      Radius={ default=12, slider={ cssVariable="--panel-radius", min=0, max=24, unit="px" } },
    },
  }))
  mf:close()
  local entry = assert(io.open(dir .. "/sub dir/entry (1)+v2.css", "w"))
  entry:write('@import "./parts/big.css";\n.entry-marker{opacity:1}\n')
  entry:close()
  local big = assert(io.open(dir .. "/sub dir/parts/big.css", "w"))
  big:write(string.rep(".heavy-rule-marker{color:#123456;background:#654321;}\n", 4000))
  big:close()
  local colors = assert(io.open(dir .. "/colors.css", "w"))
  colors:write(":root{--accent:#112233;}")
  colors:close()

  local rt = assert(engine.build({
    enabled=true, allow_javascript=true, active="HeavyTheme",
    preferences={ HeavyTheme={ __rootcolors={ accent="#abcdef" }, Radius=14 } },
    origins={ HeavyTheme={ commit="rev42" } },
  }, root))
  assert(#rt.popup_hook < 16384,
    "popup_hook (lumen-theme-runtime.js) stays a few KB instead of bundling megabytes of CSS: got " .. tostring(#rt.popup_hook))
  assert(rt.popup_hook:find(json.encode("https://steamloopback.host/lumen-theme-assets/sub%20dir/entry%20%281%29%2Bv2.css?lumen-theme=HeavyTheme%3Arev42"), 1, true),
    "subdirectory and special-character CSS paths are safely URL-encoded under lumen-theme-assets/")
  assert(rt.popup_hook:find(json.encode("https://steamloopback.host/lumen-theme-assets/colors.css?lumen-theme=HeavyTheme%3Arev42"), 1, true),
    "RootColors file is served as a shared <link> stylesheet")
  assert(not rt.popup_hook:find("heavy-rule-marker", 1, true)
      and not rt.popup_hook:find("entry-marker", 1, true),
    "imported and entry file-backed CSS bodies are not inlined into popup_hook")
  assert(rt.popup_hook:find("--accent:#abcdef;", 1, true)
      and rt.popup_hook:find("--panel-radius:14px;", 1, true),
    "generated :root color and slider overrides still inject inline as <style>")

  -- Fallback when native_preload mount is unavailable still inlines compiled CSS.
  local fallback_rt = assert(engine.build({
    enabled=true, allow_javascript=true, active="HeavyTheme",
    preferences={ HeavyTheme={ __rootcolors={ accent="#abcdef" } } },
    origins={ HeavyTheme={ commit="rev42" } },
  }, root, { native_preload = false }))
  assert(fallback_rt.popup_hook:find("heavy-rule-marker", 1, true),
    "native_preload=false fallback still bundles CSS inline when mount is unavailable")
  fs.remove_all(root)
end

print("test_themes: ok")
