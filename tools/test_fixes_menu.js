// test_fixes_menu.js — pure helpers behind the library-page Fixes Menu
// (menu/10-fixes-menu.js): appid extraction from the focused game's asset URLs
// and the gear pick from action-row icon-button candidates. Both must be
// locale- and class-name-independent (Steam's classes are hashed).
// Run: node tools/test_fixes_menu.js
"use strict";
const fs = require("fs");
const path = require("path");
const vm = require("vm");

const MENU_DIR = path.join(__dirname, "..", "lua", "menu");
// Same list, same order as boot.lua's MENU_PARTS: the test must bundle exactly
// what production bundles, or a syntax error in a fragment slips through.
const PARTS = [
  "01-core.js", "02-i18n.js", "03-styles.js", "04-overlay-helpers.js",
  "05-config-tab.js", "06-updates-helpers.js", "07-updates-tab.js",
  "08-about-tab.js", "09-ryuu-account.js", "09-luatools-account.js", "09-overlay.js",
  "10-auto-fix-status.js", "10-fixes-menu.js", "12-cloud-tab.js",
  "13-sls-check.js", "11-menubar.js",
];
const SOURCE = PARTS.map((p) => fs.readFileSync(path.join(MENU_DIR, p), "utf8")).join("\n");
const FIXES_SOURCE = fs.readFileSync(path.join(MENU_DIR, "10-fixes-menu.js"), "utf8");

// Minimal context: the menubar bootstrap calls document.querySelectorAll once;
// return [] so it no-ops. We only need the window-exposed pure helpers.
const win = {};
const ctx = {
  window: win,
  document: {
    querySelectorAll: () => [],
    getElementById: () => null,
    createElement: () => ({ style: {}, classList: { add() {}, remove() {} }, addEventListener() {}, appendChild() {}, querySelector() { return null; } }),
    addEventListener() {}, head: null, documentElement: null, body: null,
  },
  location: { hostname: "steamloopback.host" },
  navigator: { language: "pt-BR" },
  console: { log() {} },
  setTimeout: () => 0,
  clearTimeout: () => {},
  MutationObserver: class { observe() {} disconnect() {} },
};
vm.createContext(ctx);
vm.runInContext(SOURCE, ctx, { filename: "lumen_menu.js" });

let failures = 0;
function eq(name, got, want) {
  if (got === want) { console.log("ok   " + name); }
  else { console.error("FAIL " + name + ": got " + JSON.stringify(got) + " want " + JSON.stringify(want)); failures++; }
}

const appId = win.__lumenFixesAppIdFromImgs;
const pickGear = win.__lumenFixesPickGear;
const routeAllows = win.__lumenFixesRouteAllowsEntry;
const pickActionRowGear = win.__lumenFixesPickActionRowGear;
const resolveName = win.__lumenFixesResolveName;
const allowed = win.__lumenFixesAppAllowed;
const authExpired = win.__lumenFixesAuthExpired;
const groupCategories = win.__lumenFixesGroupCategories;
const defaultCategory = win.__lumenFixesDefaultCategory;
const newestRelease = win.__lumenFixesNewestRelease;
const officialIconKey = win.__lumenFixesOfficialIconKey;
const luaToolsIcon = win.__lumenFixesLuaToolsIcon;
const appliedStates = win.__lumenFixesAppliedStates;
const fallbackReceiptKind = win.__lumenFixesFallbackReceiptKind;
const catalogueFilter = win.__lumenLuaToolsFilterFixGames;
const normalizeCatalogueTag = win.__lumenLuaToolsNormalizeFixTag;
const displayFixTitle = win.__lumenLuaToolsFixDisplayTitle;
const formatFixDate = win.__lumenLuaToolsFormatFixDate;

// ── appid extraction ────────────────────────────────────────────────────────
// Real-shaped library detail page: ONE hero + logo + capsule for the focused
// game (322330), surrounded by shelf header.jpg capsules of OTHER appids.
const REAL = [
  "https://steamloopback.host/assets/322330/abc/library_hero_blur.jpg?c=1",
  "https://steamloopback.host/assets/322330/abc/library_hero.jpg?c=1",
  "https://steamloopback.host/assets/322330/def/logo.png?c=1",
  "https://steamloopback.host/assets/322330/ghi/library_capsule.jpg?c=1",
  "https://steamloopback.host/assets/981700/header.jpg?c=2",
  "https://steamloopback.host/assets/974740/header.jpg?c=3",
];
eq("appid: hero wins over shelf headers", appId(REAL), 322330);
eq("appid: fallback clientassets/libraryhero works", appId([
  "https://steamloopback.host/clientassets/libraryhero/512020/screenshot/ss_004e7dd8.jpg",
  "https://steamloopback.host/assets/981700/header.jpg?c=2",
]), 512020);
eq("appid: logo when no hero", appId([
  "https://steamloopback.host/assets/620/x/logo.png",
  "https://steamloopback.host/assets/440/header.jpg",
]), 620);
eq("appid: capsule when only capsule", appId([
  "https://steamloopback.host/assets/570/x/library_capsule.jpg",
]), 570);
eq("appid: shelf headers only -> null", appId([
  "https://steamloopback.host/assets/981700/header.jpg",
  "https://steamloopback.host/assets/974740/header.jpg",
]), null);
eq("appid: empty -> null", appId([]), null);

// ── gear pick ───────────────────────────────────────────────────────────────
// gear, info, heart sit left→right; the gear is the smallest x.
const G = { id: "gear" }, I = { id: "info" }, H = { id: "heart" };
eq("gear: leftmost of cluster", pickGear([{ el: H, x: 1216 }, { el: G, x: 1132 }]).el, G);
eq("gear: single candidate", pickGear([{ el: G, x: 1132 }]).el, G);
eq("gear: empty -> null", pickGear([]), null);

// ── route + Downloads-page guards ───────────────────────────────────────────
eq("route: desktop game details allowed", routeAllows("/library/app/2840770"), true);
eq("route: desktop game details with trailing slash allowed", routeAllows("/library/app/2840770/"), true);
eq("route: gamepad game details allowed", routeAllows("/routes/library/app/2840770"), true);
eq("route: Downloads page rejected", routeAllows("/library/downloads"), false);
eq("route: short /downloads route rejected", routeAllows("/downloads"), false);
eq("route: gamepad Downloads page rejected", routeAllows("/routes/library/downloads"), false);
eq("route: Library Home rejected", routeAllows("/library/home"), false);
eq("route: game achievements subpage rejected", routeAllows("/library/app/2840770/achievements"), false);
eq("route: empty/unavailable pathname falls back to DOM guard", routeAllows(""), true);

// Downloads page regression: a lone top-right settings gear (y=95) above an
// "Up Next" queue row that has two icon buttons (y=355) must NEVER fall down
// and anchor inside the Up Next row.
eq("action row: Downloads lone top gear + Up Next pair -> null", pickActionRowGear([
  { el: { id: "dl-gear" }, x: 1230, y: 95, right: 1262 },
  { el: { id: "dl-pause" }, x: 1230, y: 225, right: 1262 },
  { el: { id: "upnext-dl" }, x: 1210, y: 355, right: 1242 },
  { el: { id: "upnext-rm" }, x: 1166, y: 355, right: 1198 },
]), null);
// Scattered unrelated buttons on the topmost row (>64px apart) are not a cluster.
eq("action row: widely separated top buttons -> null", pickActionRowGear([
  { el: { id: "left-ish" }, x: 700, y: 300, right: 732 },
  { el: { id: "far-right" }, x: 1220, y: 300, right: 1252 },
]), null);
// Real game-details action row: tightly clustered gear + info + heart on top.
eq("action row: real game details cluster picks leftmost gear", pickActionRowGear([
  { el: H, x: 1220, y: 300, right: 1252 },
  { el: I, x: 1178, y: 300, right: 1210 },
  { el: G, x: 1136, y: 300, right: 1168 },
  { el: { id: "lower" }, x: 1180, y: 520, right: 1212 },
]).el, G);

// ── banner name ───────────────────────────────────────────────────────────────
// Show a trusted name only; nothing (not "Unknown Game") when not installed.
eq("name: not installed -> empty", resolveName({ isInstalled: false, gameName: "" }, { gameName: "Unknown Game (322330)" }), "");
eq("name: not installed ignores fix name", resolveName({ isInstalled: false }, { gameName: "Darkest Dungeon" }), "");
eq("name: installed uses appmanifest name", resolveName({ isInstalled: true, gameName: "Darkest Dungeon" }, {}), "Darkest Dungeon");
eq("name: installed falls back to real fix name", resolveName({ isInstalled: true, gameName: "" }, { gameName: "Blasphemous 2" }), "Blasphemous 2");
eq("name: installed but only Unknown placeholder -> empty", resolveName({ isInstalled: true, gameName: "" }, { gameName: "Unknown Game (1)" }), "");
eq("name: nullish args -> empty", resolveName(null, null), "");

// ── LuaTools-added gate ───────────────────────────────────────────────────────
// The entry only shows for games present in the fetched added-set.
eq("allowed: appid in set", allowed(322330, { 322330: true, 620: true }), true);
eq("allowed: appid not in set", allowed(440, { 322330: true }), false);
eq("allowed: set null (still loading) -> false", allowed(322330, null), false);
eq("allowed: no appid -> false", allowed(null, { 322330: true }), false);
eq("allowed: empty set -> false", allowed(322330, {}), false);

// A source refusing the download must be reported as such, never as the generic
// "corrupt archive" failure the user originally hit.
if (typeof authExpired !== "function") {
  console.error("FAIL download auth-failure helper is not exposed");
  failures++;
} else {
  eq("Auth failure: typed 401 state", authExpired({ status: "failed", errorCode: "authentication" }), true);
  eq("Auth failure: typed apply rejection", authExpired({ errorCode: "authentication" }), true);
  eq("Auth failure: ordinary download failure", authExpired({ status: "failed", error: "corrupt" }), false);
  eq("Auth failure: success state", authExpired({ status: "done" }), false);
  eq("Auth failure: nullish", authExpired(null), false);
}

// ── official lua.tools category selector + shared receipt ───────────────────
if (typeof groupCategories !== "function" || typeof defaultCategory !== "function"
    || typeof newestRelease !== "function") {
  console.error("FAIL official category helpers are not exposed");
  failures++;
} else {
  const official = {
    recommended: { id: "v", category: "voices38" },
    fixes: [
      { id: "v", category: "voices38", title: "Voices" },
      { id: "b1", category: "bypass", title: "Bypass 1" },
      { id: "b2", category: "bypass", title: "Bypass 2" },
      { id: "o", category: "online_fix", title: "Online" },
    ],
  };
  const grouped = groupCategories(official.fixes);
  eq("categories: preserve ranked first-seen order", grouped.map((x) => x.key).join(","),
    "voices38,bypass,online_fix");
  eq("categories: keep every fix in a category", grouped[1].fixes.length, 2);
  eq("categories: recommended category is selected by default",
    defaultCategory(official, grouped), "voices38");
  eq("categories: a single category stays a static badge", groupCategories([
    { id: "only", category: "freetp" },
  ]).length, 1);
  const voicesOnly = groupCategories([
    { id: "old", category: "voices38", createdAt: "2026-06-12T00:00:00Z",
      tags: [{ slug: "voices38-crack" }] },
    { id: "new", category: "voices38", createdAt: "2026-06-15T00:00:00Z",
      tags: [{ slug: "steamtools-achievements-fix" }, { slug: "voices38-crack" }] },
    { id: "aux", category: "steamtools-achievements-fix",
      tags: [{ slug: "steamtools-achievements-fix" }] },
  ]);
  eq("categories: achievements metadata never becomes a selectable category",
    voicesOnly.map((x) => x.key).join(","), "voices38");
  eq("categories: auxiliary-only entries are not offered as standalone fixes",
    voicesOnly[0].fixes.length, 2);
  eq("categories: selected category always applies its newest release",
    newestRelease(voicesOnly[0].fixes).id, "new");
  eq("categories: equal timestamps preserve the official API order",
    newestRelease([
      { id: "official-first", createdAt: "2026-06-15T00:00:00Z" },
      { id: "official-second", createdAt: "2026-06-15T00:00:00Z" },
    ]).id, "official-first");
}

// The featured lua.tools action keeps the Steam identity in every state.
// Applied is communicated by the existing green receipt badge, never by
// replacing the primary icon with a checkmark.
if (typeof officialIconKey !== "function") {
  console.error("FAIL official Steam icon helper is not exposed");
  failures++;
} else {
  eq("official card: ready uses LuaTools icon", officialIconKey(false), "luatools");
  eq("official card: applied keeps LuaTools icon", officialIconKey(true), "luatools");
}

if (typeof luaToolsIcon !== "function") {
  console.error("FAIL LuaTools vector icon helper is not exposed");
  failures++;
} else {
  const icon = luaToolsIcon();
  const officialSteamPath = "M11.979 0C5.678 0 .511 4.86.022 11.037l6.432 2.658c.545-.371 1.203-.59 1.912-.59.063 0 .125.004.188.006l2.861-4.142V8.91c0-2.495 2.028-4.524 4.524-4.524 2.494 0 4.524 2.031 4.524 4.527s-2.03 4.525-4.524 4.525h-.105l-4.076 2.911c0 .052.004.105.004.159 0 1.875-1.515 3.396-3.39 3.396-1.635 0-3.016-1.173-3.331-2.727L.436 15.27C1.862 20.307 6.486 24 11.979 24c6.627 0 11.999-5.373 11.999-12S18.605 0 11.979 0zM7.54 18.21l-1.473-.61c.262.543.714.999 1.314 1.25 1.297.539 2.793-.076 3.332-1.375.263-.63.264-1.319.005-1.949s-.75-1.121-1.377-1.383c-.624-.26-1.29-.249-1.878-.03l1.523.63c.956.4 1.409 1.5 1.009 2.455-.397.957-1.497 1.41-2.454 1.012H7.54zm11.415-9.303c0-1.662-1.353-3.015-3.015-3.015-1.665 0-3.015 1.353-3.015 3.015 0 1.665 1.35 3.015 3.015 3.015 1.663 0 3.015-1.35 3.015-3.015zm-5.273-.005c0-1.252 1.013-2.266 2.265-2.266 1.249 0 2.266 1.014 2.266 2.266 0 1.251-1.017 2.265-2.266 2.265-1.253 0-2.265-1.014-2.265-2.265z";
  eq("official card: LuaTools icon is native SVG", icon.includes("<svg") && !icon.includes("<image"), true);
  eq("official card: LuaTools icon uses the supplied 24px Steam path",
    icon.includes('viewBox="0 0 24 24"') && icon.includes('d="' + officialSteamPath + '"'), true);
  eq("official card: Steam mark is rotated around the icon centre",
    icon.includes('transform="rotate(90 12 12)"'), true);
  eq("official card: monochrome state has a white knockout background",
    icon.includes('<circle cx="12" cy="12" r="12" fill="#fff"'), true);
  eq("official card: every logo layer shares one inset circular edge",
    icon.includes('<clipPath id="lumen-lt-logo-edge"><circle cx="12" cy="12" r="11.5"/></clipPath>') &&
      icon.includes('<g clip-path="url(#lumen-lt-logo-edge)">'), true);
  eq("official card: circular edge requests geometric precision",
    icon.includes('shape-rendering="geometricPrecision"'), true);
  eq("official card: state-coloured rings cover the white edge halo",
    icon.includes('<circle class="lumen-lt-logo-mono lumen-lt-logo-edge" cx="12" cy="12" r="11.55"') &&
      icon.includes('<circle class="lumen-lt-logo-brand lumen-lt-logo-edge" cx="12" cy="12" r="11.55"'), true);
  eq("official card: hover gradient uses the reference magenta-purple",
    icon.includes("#AC4EAD") && icon.includes("#670867"), true);
  eq("official card: monochrome and brand layers are distinct",
    icon.includes("lumen-lt-logo-mono") && icon.includes("lumen-lt-logo-brand"), true);
}
if (typeof appliedStates !== "function") {
  console.error("FAIL shared applied-state helper is not exposed");
  failures++;
} else {
  const states = appliedStates({ fallbackOnlineApplied: true, spacewarApplied: true });
  eq("fallback card reads its persisted receipt", states.fallbackOnline, true);
  eq("Spacewar card reads FakeAppIds state", states.spacewar, true);
  const emptyStates = appliedStates({});
  eq("missing applied flags stay false", emptyStates.fallbackOnline || emptyStates.spacewar, false);
}
eq("fallback apply uses a locale-independent receipt kind",
  typeof fallbackReceiptKind === "function" ? fallbackReceiptKind() : null,
  "online_fix_fallback");

const unfixBody = (FIXES_SOURCE.match(/function fxUnfix\([\s\S]*?\n  }/) || [""])[0];
eq("Unfix never starts a full Steam validation",
  unfixBody.includes("__lumenValidateApp"), false);
eq("dead unauthenticated OnlineFix RPC is not invoked by Fixes Menu",
  FIXES_SOURCE.includes("ResolveOnlineFix"), false);
eq("local Spacewar Simulation RPC remains available in Fixes Menu",
  FIXES_SOURCE.includes("ApplySpaceFix"), true);

// ── Lumen Settings authenticated Fixes catalogue ────────────────────────────
if (typeof catalogueFilter !== "function") {
  console.error("FAIL Fixes catalogue filter helper is not exposed");
  failures++;
} else {
  const games = [
    { appid: 10, name: "Crimson Desert", tags: [
      { name: "DenuvOwO", slug: "denuvowo", color: "#a78bfa" },
      { name: "Generic", slug: "generic", color: "#ec4899" },
    ] },
    { appid: 20, name: "PRAGMATA", tags: [
      { name: "voices38 (crack)", slug: "voices38-crack", color: "#22c55e" },
    ] },
    { appid: 30, name: "UNO", tags: [
      { name: "Online Fix", slug: "online-fix", color: "#3b82f6" },
    ] },
  ];
  eq("settings catalogue: category chip filters by normalized tag",
    catalogueFilter(games, "", "online-fix").map((game) => game.appid).join(","), "30");
  eq("settings catalogue: search and category filters combine",
    catalogueFilter(games, "crimson", "generic").map((game) => game.appid).join(","), "10");
  eq("settings catalogue: search accepts AppID",
    catalogueFilter(games, "20", "").map((game) => game.appid).join(","), "20");
  eq("settings catalogue: malformed game collections stay empty",
    catalogueFilter(null, "", "").length, 0);
}
if (typeof normalizeCatalogueTag !== "function" || typeof displayFixTitle !== "function"
    || typeof formatFixDate !== "function") {
  console.error("FAIL Fixes detail presentation helpers are not exposed");
  failures++;
} else {
  const tag = normalizeCatalogueTag({ name: "Online Fix", slug: "online-fix", color: "#3b82f6" });
  eq("settings catalogue: object tag exposes its name", tag.label, "Online Fix");
  eq("settings catalogue: object tag exposes its slug", tag.key, "online-fix");
  eq("settings catalogue: object tag keeps a safe colour", tag.color, "#3b82f6");
  eq("settings detail: numeric release title gains Build prefix", displayFixTitle("24613230"), "Build 24613230");
  eq("settings detail: descriptive release title stays unchanged", displayFixTitle("Gang Beasts online"), "Gang Beasts online");
  eq("settings detail: release date is formatted in UTC", formatFixDate("1970-01-01T00:00:00.000Z", "en"), "1 Jan 1970");
}

eq("official card: content starts at the top instead of floating in empty space",
  SOURCE.includes("min-height:266px;padding:22px 20px;justify-content:flex-start;"), true);

// ── adaptive theme inheritance (without ever opening Lumen Settings) ────────
{
  class InlineStyle {
    constructor() { this.values = {}; }
    setProperty(name, value) { this.values[name] = String(value); }
    removeProperty(name) { delete this.values[name]; }
    getPropertyValue(name) { return this.values[name] || ""; }
  }
  const elementsById = new Map();
  const headChildren = [];
  const headObservers = [];
  function makeEl(tag) {
    const classes = new Set();
    const el = {
      tagName: String(tag || "div").toUpperCase(),
      nodeType: 1,
      id: "",
      dataset: {},
      style: new InlineStyle(),
      children: [],
      textContent: "",
      innerHTML: "",
      classList: {
        add(...names) { names.forEach((n) => classes.add(n)); },
        remove(...names) { names.forEach((n) => classes.delete(n)); },
        contains(n) { return classes.has(n); },
      },
      setAttribute() {},
      getAttribute(name) { return name === "data-lumen-theme-asset" ? (el.dataset.lumenThemeAsset || null) : null; },
      addEventListener() {},
      appendChild(child) {
        child.parentNode = el;
        el.children.push(child);
        if (child.id) elementsById.set(child.id, child);
        return child;
      },
      insertBefore(child) {
        return el.appendChild(child);
      },
      replaceChild(next) {
        return el.appendChild(next);
      },
      get firstChild() { return el.children[0] || null; },
      get lastChild() { return el.children[el.children.length - 1] || { textContent: "" }; },
      remove() {
        if (el.id) elementsById.delete(el.id);
      },
      querySelector() { return null; },
      querySelectorAll() { return []; },
    };
    return el;
  }
  const root = makeEl("html");
  const head = makeEl("head");
  const origHeadAppend = head.appendChild.bind(head);
  head.appendChild = (child) => {
    headChildren.push(child);
    return origHeadAppend(child);
  };
  const body = makeEl("body");
  const heroImg = { src: "https://steamloopback.host/assets/322330/abc/library_hero.jpg" };
  const themeWin = {
    __lumenThemeApplied: "custom-dark",
    __lumenThemePaletteSeed: {
      theme: "custom-dark",
      revision: "rev-1",
      colors: [
        { name: "background", value: "#12151c" },
        { name: "panel", value: "#1c222d" },
        { name: "text", value: "#eef2f6" },
        { name: "accent", value: "#ff6b35" },
      ],
    },
    innerWidth: 1280,
    innerHeight: 720,
  };
  const themeDoc = {
    documentElement: root,
    head,
    body,
    getElementById: (id) => elementsById.get(id) || null,
    createElement: makeEl,
    querySelector: (sel) => (sel.includes("library_hero") ? heroImg : null),
    querySelectorAll: (sel) => (sel === "img" ? [heroImg] : []),
    addEventListener() {},
    removeEventListener() {},
  };
  const themeCtx = {
    window: themeWin,
    document: themeDoc,
    location: { hostname: "steamloopback.host" },
    navigator: { language: "en-US" },
    console: { log() {} },
    setTimeout: () => 0,
    clearTimeout: () => {},
    setInterval: () => 0,
    getComputedStyle(el) {
      if (el === root) {
        return { getPropertyValue: (name) => root.style.getPropertyValue(name) };
      }
      return { backgroundColor: "rgba(0,0,0,0)", color: "rgba(0,0,0,0)", getPropertyValue: () => "" };
    },
    MutationObserver: class {
      constructor(cb) { this.cb = cb; }
      observe(target) { if (target === head) headObservers.push(this.cb); }
      disconnect() {}
    },
  };
  vm.createContext(themeCtx);
  vm.runInContext(SOURCE, themeCtx, { filename: "lumen_menu.js" });

  // Open Fixes Menu directly without ever opening Lumen Settings (openOverlay).
  themeWin.__lumenOpenFixesMenu();
  const fxStyle = elementsById.get("lumen-fixes-styles");
  const fxCss = fxStyle ? fxStyle.textContent : "";

  eq("fixes theme: stylesheet injected on Fixes Menu open", !!fxCss, true);
  eq("fixes theme: window uses --lumen-theme-panel and --lumen-theme-border",
    fxCss.includes("background:var(--lumen-theme-panel,#23262d)")
      && fxCss.includes("border:1px solid var(--lumen-theme-border"), true);
  eq("fixes theme: tiles and hover states consume adaptive surface/accent/danger tokens",
    fxCss.includes("background:var(--lumen-theme-side,rgba(255,255,255,.04))")
      && fxCss.includes("background:var(--lumen-theme-raised,rgba(255,255,255,.07))")
      && fxCss.includes("border-color:var(--lumen-theme-accent,#1a9fff)")
      && fxCss.includes("border-color:var(--lumen-theme-danger,#ec5c5c)"), true);
  eq("fixes theme: buttons, badges, inputs and status copy consume adaptive tokens",
    fxCss.includes("color:var(--lumen-theme-accent-text,#fff)")
      && fxCss.includes("color:var(--lumen-theme-warn,#f3ca62)")
      && fxCss.includes("color:var(--lumen-theme-success,#9bdc7c)")
      && fxCss.includes("background:var(--lumen-theme-bg,#1a1d23)"), true);
  eq("fixes theme: no un-themed static dark panel/input/menu hex backgrounds remain",
    !/(?:background:#23262d|background:#20242b|background:#2b3038|background:#1a1d23|color:#dcdedf)/.test(fxCss), true);
  eq("fixes theme: palette syncs before Lumen Settings is ever opened",
    root.style.getPropertyValue("--lumen-theme-panel") === "rgb(28,34,45)"
      && root.style.getPropertyValue("--lumen-theme-accent") === "rgb(255,107,53)", true);
  eq("fixes theme: semantic status tokens are populated on :root",
    !!root.style.getPropertyValue("--lumen-theme-danger")
      && !!root.style.getPropertyValue("--lumen-theme-warn")
      && !!root.style.getPropertyValue("--lumen-theme-success"), true);

  // Switch dynamically to a light Steam theme and trigger head theme-asset mutation.
  themeWin.__lumenThemeApplied = "custom-light";
  themeWin.__lumenThemePaletteSeed = {
    theme: "custom-light",
    revision: "rev-2",
    colors: [
      { name: "background", value: "#fafafa" },
      { name: "panel", value: "#eeeeee" },
      { name: "text", value: "#202020" },
      { name: "accent", value: "#2563eb" },
    ],
  };
  const themeLink = makeEl("link");
  themeLink.id = "lumen-theme-custom-light-css-0";
  themeLink.dataset.lumenThemeAsset = "css:theme.css";
  headObservers.forEach((cb) => cb([{ addedNodes: [themeLink], removedNodes: [] }]));
  const lightPanel = root.style.getPropertyValue("--lumen-theme-panel");
  const lightText = root.style.getPropertyValue("--lumen-theme-text");
  eq("fixes theme: dynamically refreshes palette when active Steam theme changes to light",
    lightPanel === "rgb(238,238,238)" && lightText === "rgb(32,32,32)", true);

  // Disable custom themes -> adaptive tokens clear cleanly to default Steam fallbacks.
  themeWin.__lumenThemeApplied = "";
  themeWin.__lumenFixesSyncTheme();
  eq("fixes theme: disabling custom theme clears all --lumen-theme-* tokens",
    !Object.keys(root.style.values).some((k) => k.startsWith("--lumen-theme-")), true);
}

// ── live Fixes Menu DOM + RPC behavior (signed in, signed out, legacy unfix) ──
async function runFixesMenuRenderTests() {
  function createHarness(rpcHandler) {
    const elementsById = new Map();
    const rpcCalls = [];
    let accountOpened = 0;

    function walk(node, pred, out) {
      if (!node || !node.children) return out;
      for (const ch of node.children) {
        if (pred(ch)) out.push(ch);
        walk(ch, pred, out);
      }
      return out;
    }

    function makeEl(tag) {
      const classes = new Set();
      const listeners = {};
      const attrs = {};
      let rawHtml = "";
      const el = {
        tagName: String(tag || "div").toUpperCase(),
        nodeType: 1,
        id: "",
        dataset: {},
        style: {
          setProperty() {},
          removeProperty() {},
          getPropertyValue() { return ""; },
        },
        children: [],
        textContent: "",
        get innerHTML() { return rawHtml; },
        set innerHTML(v) {
          rawHtml = String(v || "");
          el.children = [];
          for (const m of rawHtml.matchAll(/id="([^"]+)"/g)) {
            const stub = makeEl("div");
            stub.id = m[1];
            el.appendChild(stub);
          }
        },
        parentNode: null,
        get className() { return [...classes].join(" "); },
        set className(v) {
          classes.clear();
          String(v || "").split(/\s+/).filter(Boolean).forEach((n) => classes.add(n));
        },
        classList: {
          add(...names) { names.forEach((n) => classes.add(n)); },
          remove(...names) { names.forEach((n) => classes.delete(n)); },
          contains(n) { return classes.has(n); },
        },
        setAttribute(k, v) { attrs[k] = String(v); },
        getAttribute(k) { return k in attrs ? attrs[k] : null; },
        addEventListener(ev, fn) {
          if (!listeners[ev]) listeners[ev] = [];
          listeners[ev].push(fn);
        },
        click() {
          const ev = { target: el, preventDefault() {}, stopPropagation() {} };
          (listeners.click || []).forEach((fn) => fn(ev));
        },
        appendChild(child) {
          child.parentNode = el;
          el.children.push(child);
          if (child.id) elementsById.set(child.id, child);
          return child;
        },
        insertBefore(child, ref) {
          child.parentNode = el;
          const idx = ref ? el.children.indexOf(ref) : -1;
          if (idx >= 0) el.children.splice(idx, 0, child);
          else el.children.push(child);
          if (child.id) elementsById.set(child.id, child);
          return child;
        },
        replaceChild(next, prev) {
          next.parentNode = el;
          const idx = el.children.indexOf(prev);
          if (idx >= 0) el.children.splice(idx, 1, next);
          else el.children.push(next);
          if (prev && prev.id) elementsById.delete(prev.id);
          if (next.id) elementsById.set(next.id, next);
          return prev;
        },
        get firstChild() { return el.children[0] || null; },
        get lastChild() { return el.children[el.children.length - 1] || { textContent: "" }; },
        remove() {
          if (el.id) elementsById.delete(el.id);
          if (el.parentNode) {
            const idx = el.parentNode.children.indexOf(el);
            if (idx >= 0) el.parentNode.children.splice(idx, 1);
            el.parentNode = null;
          }
        },
        querySelector(sel) {
          return el.querySelectorAll(sel)[0] || null;
        },
        querySelectorAll(sel) {
          if (sel.startsWith(".")) {
            const cls = sel.slice(1);
            return walk(el, (n) => n.classList.contains(cls), []);
          }
          if (sel.startsWith("#")) {
            const id = sel.slice(1);
            return walk(el, (n) => n.id === id, []);
          }
          const tagU = sel.toUpperCase();
          return walk(el, (n) => n.tagName === tagU, []);
        },
      };
      return el;
    }

    const root = makeEl("html");
    const head = makeEl("head");
    const body = makeEl("body");
    const heroImg = { src: "https://steamloopback.host/assets/322330/abc/library_hero.jpg" };
    const hWin = {
      innerWidth: 1280,
      innerHeight: 720,
      __lumenOpenLuaToolsAccount() { accountOpened += 1; },
      Millennium: {
        callServerMethod(_plugin, fn, args) {
          rpcCalls.push({ fn, args });
          return Promise.resolve(JSON.stringify(rpcHandler(fn, args) || { success: true }));
        },
      },
    };
    const hDoc = {
      documentElement: root,
      head,
      body,
      getElementById: (id) => elementsById.get(id) || null,
      createElement: makeEl,
      querySelector: (sel) => (sel.includes("library_hero") ? heroImg : null),
      querySelectorAll: (sel) => (sel === "img" ? [heroImg] : []),
      addEventListener() {},
      removeEventListener() {},
    };
    const hCtx = {
      window: hWin,
      document: hDoc,
      location: { hostname: "steamloopback.host" },
      navigator: { language: "en-US" },
      console: { log() {} },
      setTimeout: () => 0,
      clearTimeout: () => {},
      setInterval: () => 0,
      getComputedStyle: () => ({ backgroundColor: "rgba(0,0,0,0)", color: "rgba(0,0,0,0)", getPropertyValue: () => "" }),
      MutationObserver: class { observe() {} disconnect() {} },
    };
    vm.createContext(hCtx);
    vm.runInContext(SOURCE, hCtx, { filename: "lumen_menu.js" });
    hWin.__lumenOpenLuaToolsAccount = () => { accountOpened += 1; };
    return {
      open: () => hWin.__lumenOpenFixesMenu(),
      body,
      rpcCalls,
      getAccountOpened: () => accountOpened,
      tiles: () => body.querySelectorAll(".lumen-fx-tile"),
      tileLabels: () => body.querySelectorAll(".lumen-fx-tile").map((t) => {
        const tl = t.querySelector(".tl");
        return tl ? tl.textContent : "";
      }),
    };
  }

  const flush = () => new Promise((r) => setImmediate(r));

  // 1) Signed in: LuaTools Fixes + Spacewar Simulation + Unfix, no ResolveOnlineFix.
  const signedIn = createHarness((fn) => {
    if (fn === "LumenFixesContext") {
      return { success: true, isInstalled: true, installPath: "/games/DST", gameName: "DST", runsUnderProton: true };
    }
    if (fn === "CheckForFixes") {
      return {
        success: true,
        luaToolsFixes: {
          authConfigured: true,
          recommended: { id: "fix-1", category: "online_fix" },
          fixes: [{ id: "fix-1", category: "online_fix", title: "Online Fix v2", hasFix: true }],
        },
      };
    }
    if (fn === "StartLuaToolsFix") return { success: true };
    return { success: true };
  });
  signedIn.open();
  await flush();
  eq("signed-in menu: renders LuaTools Fixes, Spacewar Simulation, and Unfix (no no-auth Online Fix)",
    signedIn.tileLabels().join("|"), "LuaTools Fixes|Spacewar Simulation|Unfix");
  eq("signed-in menu: never calls ResolveOnlineFix",
    signedIn.rpcCalls.some((c) => c.fn === "ResolveOnlineFix"), false);
  signedIn.tiles()[0].click();
  await flush();
  eq("signed-in menu: clicking LuaTools Fixes invokes StartLuaToolsFix",
    signedIn.rpcCalls.some((c) => c.fn === "StartLuaToolsFix" && c.args.fixId === "fix-1"), true);

  // 2) Signed out (with empty fixes + legacy online_fix_fallback receipt installed):
  //    clean login prompt + Spacewar Simulation + Unfix still works for legacy receipt cleanup.
  const signedOut = createHarness((fn) => {
    if (fn === "LumenFixesContext") {
      return { success: true, isInstalled: true, installPath: "/games/DST", gameName: "DST", runsUnderProton: true };
    }
    if (fn === "CheckForFixes") {
      return {
        success: true,
        fallbackOnlineApplied: true,
        luaToolsFixes: { authConfigured: false, fixes: [] },
      };
    }
    if (fn === "UnFixGame") return { success: true };
    return { success: true };
  });
  signedOut.open();
  await flush();
  eq("signed-out menu: renders LuaTools Fixes, Spacewar Simulation, and Unfix (no no-auth Online Fix)",
    signedOut.tileLabels().join("|"), "LuaTools Fixes|Spacewar Simulation|Unfix");
  eq("signed-out menu: never calls ResolveOnlineFix",
    signedOut.rpcCalls.some((c) => c.fn === "ResolveOnlineFix"), false);
  const officialTile = signedOut.tiles()[0];
  const badge = officialTile.querySelector(".lumen-fx-badge");
  eq("signed-out menu: LuaTools Fixes shows Needs auth badge and stays clickable",
    !officialTile.classList.contains("off") && !!badge && badge.lastChild.textContent === "Needs auth", true);

  // Click Unfix while signed out with legacy online_fix_fallback receipt -> confirm -> UnFixGame.
  signedOut.tiles()[2].click();
  const confirmBtns = signedOut.body.querySelectorAll(".lumen-mbtn");
  eq("signed-out legacy unfix: confirmation modal opens", confirmBtns.length, 2);
  confirmBtns[1].click();
  await flush();
  eq("signed-out legacy unfix: confirming calls UnFixGame with installPath",
    signedOut.rpcCalls.some((c) => c.fn === "UnFixGame" && c.args.appid === 322330 && c.args.installPath === "/games/DST"), true);

  // Reopen signed-out menu and click LuaTools Fixes -> opens account login.
  signedOut.open();
  await flush();
  signedOut.tiles()[0].click();
  eq("signed-out menu: clicking LuaTools Fixes opens lua.tools account login",
    signedOut.getAccountOpened(), 1);

  // 3) Manifest-pinned fix on an installed game on a different build:
  //    StartLuaToolsFix defers extraction, queues auto-apply, and prompts
  //    Steam file validation instead of polling extraction immediately.
  const deferred = createHarness((fn) => {
    if (fn === "LumenFixesContext") {
      return { success: true, isInstalled: true, installPath: "/games/Avatar", gameName: "Avatar", runsUnderProton: true };
    }
    if (fn === "CheckForFixes") {
      return {
        success: true,
        luaToolsFixes: {
          authConfigured: true,
          recommended: { id: "fix-pin", category: "bypass" },
          fixes: [{ id: "fix-pin", category: "bypass", title: "voices38", hasFix: true, hasManifest: true }],
        },
      };
    }
    if (fn === "StartLuaToolsFix") {
      return { success: true, deferred: true, needsValidation: true, autoApplyQueued: true, fixId: "fix-pin" };
    }
    if (fn === "__lumenValidateApp") return { success: true };
    return { success: true };
  });
  deferred.open();
  await flush();
  deferred.tiles()[0].click();
  await flush();
  const footBtns = deferred.body.querySelectorAll(".lumen-fx-btn");
  eq("deferred build-pin fix: shows Not now + Validate now actions without polling",
    footBtns.length === 2
      && footBtns[0].textContent === "Not now"
      && footBtns[1].textContent === "Validate now"
      && !deferred.rpcCalls.some((c) => c.fn === "GetApplyFixStatus"), true);
  footBtns[1].click();
  await flush();
  eq("deferred build-pin fix: clicking Validate now invokes __lumenValidateApp",
    deferred.rpcCalls.some((c) => c.fn === "__lumenValidateApp" && c.args.appid === 322330), true);
}

runFixesMenuRenderTests().then(() => {
  if (failures) { console.error("\n" + failures + " failed"); process.exit(1); }
  console.log("\nall ok");
}).catch((err) => {
  console.error(err);
  process.exit(1);
});
