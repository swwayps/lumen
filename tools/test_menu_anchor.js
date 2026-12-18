// test_menu_anchor.js — the full-moon menubar button must anchor regardless of
// Steam's UI language. Detection in menu/11-menubar.js must NOT rely on the
// localized labels (View/Friends/Games/Help + translations).
//
// The DOM mock mirrors the REAL Steam shell (captured live via CDP):
//   menubar (row)
//     ├─ wrapper ─ inner ─ [ <logo>, "Steam" (bare text node) ]   ← NOT a leaf
//     ├─ wrapper ─ leaf "Exibir"
//     ├─ wrapper ─ leaf "Amigos"
//     ├─ wrapper ─ leaf "Jogos"
//     └─ wrapper ─ leaf "Ajuda"
// Crucially the "Steam" item is the logo + a bare text node, so NO leaf element
// has textContent "Steam". Each menubar child wrapper's textContent is the
// (localized) label; the first wrapper's text is "Steam" in every locale.
// Run: node tools/test_menu_anchor.js
"use strict";
const fs = require("fs");
const path = require("path");
const vm = require("vm");

const MENU_DIR = path.join(__dirname, "..", "lua", "menu");
const PARTS = [
  "01-core.js", "02-i18n.js", "03-styles.js", "04-overlay-helpers.js",
  "05-config-tab.js", "06-updates-helpers.js", "07-updates-tab.js",
  "08-about-tab.js", "09-overlay.js", "10-auto-fix-status.js", "10-fixes-menu.js", "12-cloud-tab.js",
  "13-sls-check.js", "11-menubar.js",
];
const SOURCE = PARTS.map((p) => fs.readFileSync(path.join(MENU_DIR, p), "utf8")).join("\n");

// ── minimal DOM with text-node support ──────────────────────────────────────
class TextNode { constructor(t) { this.data = t == null ? "" : String(t); } }

class El {
  constructor(tag) {
    this.tagName = (tag || "div").toUpperCase();
    this.childNodes = []; // mix of El and TextNode (mirrors real childNodes)
    this.parentElement = null;
    this.id = "";
    this.title = "";
    this.className = "";
    this.dataset = {};
    this.style = {
      values: {},
      setProperty: (name, value) => { this.style.values[name] = value; },
      removeProperty: (name) => { delete this.style.values[name]; },
      getPropertyValue: (name) => this.style.values[name] || "",
      getPropertyPriority: () => "",
    };
    this.attributes = {};
    this.classList = {
      add: (...names) => { this.className = Array.from(new Set((this.className + " " + names.join(" ")).trim().split(/\s+/))).join(" "); },
      remove: (...names) => { this.className = this.className.split(/\s+/).filter((x) => x && !names.includes(x)).join(" "); },
      contains: (name) => this.className.split(/\s+/).includes(name),
      toggle() {},
    };
    this._listeners = {};
  }
  get children() { return this.childNodes.filter((n) => n instanceof El); }
  appendChild(c) { c.parentElement = this; this.childNodes.push(c); return c; }
  appendText(t) { this.childNodes.push(new TextNode(t)); return this; }
  insertBefore(c, ref) {
    c.parentElement = this;
    const i = this.childNodes.indexOf(ref);
    if (i === -1) this.childNodes.push(c); else this.childNodes.splice(i, 0, c);
    return c;
  }
  remove() {
    if (this.parentElement) {
      const k = this.parentElement.childNodes, i = k.indexOf(this);
      if (i !== -1) k.splice(i, 1);
      this.parentElement = null;
    }
  }
  set textContent(v) { this.childNodes = [new TextNode(v)]; }
  get textContent() {
    return this.childNodes.map((n) => (n instanceof El ? n.textContent : n.data)).join("");
  }
  set innerHTML(v) { /* svg icons — irrelevant */ }
  contains(el) {
    if (el === this) return true;
    for (const c of this.children) if (c.contains(el)) return true;
    return false;
  }
  get nextSibling() {
    if (!this.parentElement) return null;
    const k = this.parentElement.children, i = k.indexOf(this);
    return i >= 0 && i < k.length - 1 ? k[i + 1] : null;
  }
  get lastElementChild() { const c = this.children; return c[c.length - 1] || null; }
  addEventListener(t, fn) { (this._listeners[t] = this._listeners[t] || []).push(fn); }
  removeEventListener() {}
  setAttribute(name, value) { this.attributes[name] = String(value); }
  getAttribute(name) { return this.attributes[name]; }
  getBoundingClientRect() {
    if (this.id === "lumen-moon-btn" && this.classList.contains("lumen-fallback-slot")) {
      const left = Number.parseFloat(this.style.values.left || "4");
      const top = Number.parseFloat(this.style.values.top || "4");
      const width = Number.parseFloat(this.style.values.width || "26");
      const height = Number.parseFloat(this.style.values.height || "26");
      return { x: left, y: top, left, top, right: left + width, bottom: top + height, width, height };
    }
    return { x: 0, y: 0, left: 0, top: 0, right: 24, bottom: 20, width: 24, height: 20 };
  }
  querySelectorAll() { return walk(this); }
}

function walk(node, out) {
  out = out || [];
  for (const c of node.children) { out.push(c); walk(c, out); }
  return out;
}
function findById(node, id) {
  if (node.id === id) return node;
  for (const c of node.children) { const r = findById(c, id); if (r) return r; }
  return null;
}

function buildShell(labels) {
  const root = new El("div");
  const head = new El("div"); root.appendChild(head);
  const body = new El("div"); root.appendChild(body);

  const titlebar = new El("div"); body.appendChild(titlebar);
  const logoLeft = new El("div"); titlebar.appendChild(logoLeft);

  const menubar = new El("div"); titlebar.appendChild(menubar);
  labels.forEach((label, idx) => {
    const wrap = new El("div");
    if (idx === 0) {
      // first item = Steam: logo element + bare "Steam" text node (no leaf)
      const inner = new El("div");
      inner.appendChild(new El("div")); // svg/logo
      inner.appendText(label);          // "Steam" as a text node
      wrap.appendChild(inner);
    } else {
      const leaf = new El("div");
      leaf.textContent = label;
      wrap.appendChild(leaf);
    }
    menubar.appendChild(wrap);
  });

  // Steam keeps a flexible empty titlebar spacer between the root menubar and
  // the account/download/window-control cluster. It is the only stable area
  // that remains clear when a theme covers the Help-side native anchor.
  const spacer = new El("div");
  spacer.getBoundingClientRect = () => ({ x: 286, y: 0, left: 286, top: 0, right: 1186, bottom: 40, width: 900, height: 40 });
  titlebar.appendChild(spacer);

  // account area with a stray "Steam" leaf — must NOT become the menubar
  const account = new El("div"); titlebar.appendChild(account);
  const acct = new El("div"); acct.textContent = "Steam"; account.appendChild(acct);

  // window controls (icon-only, no text)
  const ctrls = new El("div"); titlebar.appendChild(ctrls);
  for (let i = 0; i < 3; i++) ctrls.appendChild(new El("div"));

  return { root, head, body, menubar, spacer, account };
}

function makeDocument(root, head, body) {
  return {
    head, body, documentElement: root,
    querySelectorAll: () => walk(root),
    getElementById: (id) => findById(root, id),
    createElement: (t) => new El(t),
    addEventListener() {}, removeEventListener() {},
  };
}

function runMenu(labels, lang) {
  const { root, head, body, menubar } = buildShell(labels);
  const win = {};
  const ctx = {
    window: win,
    document: makeDocument(root, head, body),
    location: { hostname: "steamloopback.host" },
    navigator: { language: lang || "en" },
    console: { log() {} },
    setTimeout: () => 0,
    clearTimeout: () => {},
    MutationObserver: class { observe() {} disconnect() {} },
  };
  vm.createContext(ctx);
  vm.runInContext(SOURCE, ctx, { filename: "lumen_menu.js" });
  const btn = findById(root, "lumen-moon-btn");
  return { btn, menubar };
}

// The menubar does not exist when the script first runs (cold Steam start); it
// must keep retrying and anchor once the menubar appears, even well past 30s.
// Drives a manual setTimeout queue so we control "time".
function runLateMenu(labels, appearAtTick, maxTicks) {
  // shell with an EMPTY title bar — no menubar yet
  const root = new El("div");
  const head = new El("div"); root.appendChild(head);
  const body = new El("div"); root.appendChild(body);
  const titlebar = new El("div"); body.appendChild(titlebar);

  const queue = [];
  const win = {};
  const ctx = {
    window: win,
    document: makeDocument(root, head, body),
    location: { hostname: "steamloopback.host" },
    navigator: { language: "pt-BR" },
    console: { log() {} },
    setTimeout: (fn) => { queue.push(fn); return queue.length; },
    clearTimeout: () => {},
    MutationObserver: class { observe() {} disconnect() {} },
  };
  vm.createContext(ctx);
  vm.runInContext(SOURCE, ctx, { filename: "lumen_menu.js" }); // runs tryAnchor once

  for (let tick = 1; tick <= maxTicks; tick++) {
    if (tick === appearAtTick) {
      // menubar renders into the title bar
      const menubar = new El("div");
      labels.forEach((label, idx) => {
        const wrap = new El("div");
        if (idx === 0) {
          const inner = new El("div");
          inner.appendChild(new El("div"));
          inner.appendText(label);
          wrap.appendChild(inner);
        } else {
          const leaf = new El("div"); leaf.textContent = label; wrap.appendChild(leaf);
        }
        menubar.appendChild(wrap);
      });
      titlebar.appendChild(menubar);
    }
    const fn = queue.shift();
    if (!fn) break;           // gave up scheduling — no more retries
    fn();
    if (findById(root, "lumen-moon-btn")) break;
  }
  return { btn: findById(root, "lumen-moon-btn") };
}

// A theme can replace the complete native menubar after Lumen has anchored.
// The access watchdog must remain recurring even while the button is healthy,
// otherwise that later replacement permanently removes the only entry point.
function runThemeReplacesMenubar(labels) {
  const { root, head, body, menubar } = buildShell(labels);
  const queue = [];
  const win = {};
  const ctx = {
    window: win,
    document: makeDocument(root, head, body),
    location: { hostname: "steamloopback.host" },
    navigator: { language: "en" },
    console: { log() {} },
    setTimeout: (fn, delay) => { queue.push({ fn, delay }); return queue.length; },
    clearTimeout: () => {},
    getComputedStyle: () => ({
      display: "flex", visibility: "visible", opacity: "1",
      backgroundColor: "rgb(20, 20, 20)", getPropertyValue: () => "",
    }),
    MutationObserver: class { observe() {} disconnect() {} },
  };
  vm.createContext(ctx);
  vm.runInContext(SOURCE, ctx, { filename: "lumen_menu.js" });

  // First watchdog pass sees a healthy button. It still has to schedule the
  // next pass before the theme removes the entire observed menubar subtree.
  const firstIndex = queue.findIndex((job) => job.delay === 2000);
  const firstCheck = firstIndex >= 0 ? queue.splice(firstIndex, 1)[0] : null;
  if (firstCheck) firstCheck.fn();
  menubar.remove();
  for (let i = 0; i < 5; i++) {
    const nextIndex = queue.findIndex((job) => job.delay === 2000);
    if (nextIndex < 0) break;
    queue.splice(nextIndex, 1)[0].fn();
  }
  return { btn: findById(root, "lumen-moon-btn") };
}

function runThemeCoversButton(labels) {
  const { root, head, body, spacer } = buildShell(labels);
  root.style.setProperty("--lumen-theme-bg", "stale-custom-theme");
  const queue = [];
  const doc = makeDocument(root, head, body);
  const cover = new El("div");
  doc.elementFromPoint = () => cover;
  const ctx = {
    window: { __lumenThemeApplied: "covering-theme" }, document: doc,
    location: { hostname: "steamloopback.host" },
    navigator: { language: "en" }, console: { log() {} },
    setTimeout: (fn, delay) => { queue.push({ fn, delay }); return queue.length; },
    clearTimeout: () => {},
    getComputedStyle: () => ({
      display: "flex", visibility: "visible", opacity: "1",
      backgroundColor: "rgb(20, 20, 20)", getPropertyValue: () => "",
    }),
    MutationObserver: class { observe() {} disconnect() {} },
  };
  vm.createContext(ctx);
  vm.runInContext(SOURCE, ctx, { filename: "lumen_menu.js" });
  for (let i = 0; i < 1; i++) {
    const index = queue.findIndex((job) => job.delay === 2000);
    if (index < 0) break;
    queue.splice(index, 1)[0].fn();
  }
  const btn = findById(root, "lumen-moon-btn");
  return {
    btn,
    fallback: !!btn && btn.className.indexOf("lumen-fallback") >= 0,
    slotted: !!btn && btn.parentElement && btn.parentElement.id === "lumen-access-layer" &&
      btn.classList.contains("lumen-fallback-slot") &&
      spacer.classList.contains("lumen-fallback-host"),
  };
}

function runDefaultPaletteCleanup(labels) {
  const { root, head, body } = buildShell(labels);
  root.style.setProperty("--lumen-theme-bg", "stale-custom-theme");
  const ctx = {
    window: {}, document: makeDocument(root, head, body),
    location: { hostname: "steamloopback.host" },
    navigator: { language: "en" }, console: { log() {} },
    setTimeout: () => 0, clearTimeout: () => {},
    getComputedStyle: () => ({
      display: "flex", visibility: "visible", opacity: "1",
      backgroundColor: "rgb(20, 20, 20)", getPropertyValue: () => "",
    }),
    MutationObserver: class { observe() {} disconnect() {} },
  };
  vm.createContext(ctx);
  vm.runInContext(SOURCE, ctx, { filename: "lumen_menu.js" });
  return Object.keys(root.style.values).some((name) => name.indexOf("--lumen-theme-") === 0);
}

// Some themes position the account/download cluster with position:fixed over
// Steam's nominally empty flex spacer. The fallback must inspect what is
// actually under its complete 32px box and move left whenever that cluster
// grows, without knowing theme classes or localized text.
function runFallbackAvoidsDynamicControls(labels) {
  const { root, head, body, spacer, account } = buildShell(labels);
  const queue = [];
  const doc = makeDocument(root, head, body);
  const cover = new El("div");
  let accountLeft = 1000;
  account.getBoundingClientRect = () => ({
    x: accountLeft, y: 4, left: accountLeft, top: 4,
    right: 1186, bottom: 36, width: 1186 - accountLeft, height: 32,
  });
  doc.elementFromPoint = (x) => {
    const btn = findById(root, "lumen-moon-btn");
    if (!btn || !btn.classList.contains("lumen-fallback")) return cover;
    if (btn.style.values["pointer-events"] !== "none") return btn;
    return x >= accountLeft ? account : spacer;
  };
  const ctx = {
    window: { __lumenThemeApplied: "moving-controls-theme" }, document: doc,
    location: { hostname: "steamloopback.host" },
    navigator: { language: "en" }, console: { log() {} },
    setTimeout: (fn, delay) => { queue.push({ fn, delay }); return queue.length; },
    clearTimeout: () => {},
    getComputedStyle: () => ({
      display: "flex", visibility: "visible", opacity: "1",
      backgroundColor: "rgb(20, 20, 20)", getPropertyValue: () => "",
    }),
    MutationObserver: class { observe() {} disconnect() {} },
  };
  vm.createContext(ctx);
  vm.runInContext(SOURCE, ctx, { filename: "lumen_menu.js" });
  let index = queue.findIndex((job) => job.delay === 2000);
  queue.splice(index, 1)[0].fn();
  const first = findById(root, "lumen-moon-btn").getBoundingClientRect();

  // A download/account indicator expands left after the fallback is already
  // placed. The next lightweight access check must move it again.
  accountLeft = first.left - 8;
  index = queue.findIndex((job) => job.delay === 2000);
  queue.splice(index, 1)[0].fn();
  const second = findById(root, "lumen-moon-btn").getBoundingClientRect();
  return { first, second, firstLimit: 1000, secondLimit: accountLeft };
}

function runThemeReturnsNativeMenubar(labels) {
  const { root, head, body, menubar } = buildShell(labels);
  const queue = [];
  const win = { __lumenThemeApplied: "covering-theme" };
  const doc = makeDocument(root, head, body);
  const cover = new El("div");
  doc.elementFromPoint = () => cover;
  const ctx = {
    window: win, document: doc,
    location: { hostname: "steamloopback.host" },
    navigator: { language: "en" }, console: { log() {} },
    setTimeout: (fn, delay) => { queue.push({ fn, delay }); return queue.length; },
    clearTimeout: () => {},
    getComputedStyle: () => ({
      display: "flex", visibility: "visible", opacity: "1",
      backgroundColor: "rgb(20, 20, 20)", getPropertyValue: () => "",
    }),
    MutationObserver: class { observe() {} disconnect() {} },
  };
  vm.createContext(ctx);
  vm.runInContext(SOURCE, ctx, { filename: "lumen_menu.js" });
  let index = queue.findIndex((job) => job.delay === 2000);
  queue.splice(index, 1)[0].fn(); // covered -> fallback
  win.__lumenThemeApplied = "";
  doc.elementFromPoint = (x, y) => findById(root, "lumen-moon-btn");
  index = queue.findIndex((job) => job.delay === 2000);
  queue.splice(index, 1)[0].fn(); // theme changed -> restore native anchor
  const btn = findById(root, "lumen-moon-btn");
  return { btn, native: !!btn && menubar.contains(btn) && btn.className.indexOf("lumen-fallback") < 0 };
}

// elementFromPoint can temporarily report a popup, animation layer or stale
// themed node over the native Help-side button. Once that native position was
// selected for the current theme session, a transient hit-test must not move
// the button to the fallback slot. A theme change is the reset boundary.
function runNativeAnchorSurvivesTransientCover(labels) {
  const { root, head, body, menubar } = buildShell(labels);
  const queue = [];
  const doc = makeDocument(root, head, body);
  const cover = new El("div");
  doc.elementFromPoint = () => findById(root, "lumen-moon-btn");
  const win = {};
  const ctx = {
    window: win, document: doc,
    location: { hostname: "steamloopback.host" },
    navigator: { language: "en" }, console: { log() {} },
    setTimeout: (fn, delay) => { queue.push({ fn, delay }); return queue.length; },
    clearTimeout: () => {},
    getComputedStyle: () => ({
      display: "flex", visibility: "visible", opacity: "1",
      backgroundColor: "rgb(20, 20, 20)", getPropertyValue: () => "",
    }),
    MutationObserver: class { observe() {} disconnect() {} },
  };
  vm.createContext(ctx);
  vm.runInContext(SOURCE, ctx, { filename: "lumen_menu.js" });
  const original = findById(root, "lumen-moon-btn");
  doc.elementFromPoint = () => cover;
  for (let i = 0; i < 3; i++) {
    const index = queue.findIndex((job) => job.delay === 2000);
    if (index < 0) break;
    queue.splice(index, 1)[0].fn();
  }
  const current = findById(root, "lumen-moon-btn");
  return {
    sameNode: current === original,
    native: !!current && menubar.contains(current) && !current.classList.contains("lumen-fallback"),
  };
}

// Switching directly from one custom theme to another must choose the new
// theme's fallback placement in one reconciliation pass. The old behaviour
// briefly recreated the native Help-side button and moved it again two seconds
// later, which is the visible location jump this test guards against.
function runCustomThemeSwitchKeepsFallback(labels) {
  const { root, head, body } = buildShell(labels);
  const queue = [];
  const win = { __lumenThemeApplied: "theme-a" };
  const doc = makeDocument(root, head, body);
  doc.elementFromPoint = () => findById(root, "lumen-moon-btn");
  const ctx = {
    window: win, document: doc,
    location: { hostname: "steamloopback.host" },
    navigator: { language: "en" }, console: { log() {} },
    setTimeout: (fn, delay) => { queue.push({ fn, delay }); return queue.length; },
    clearTimeout: () => {},
    getComputedStyle: () => ({
      display: "flex", visibility: "visible", opacity: "1",
      backgroundColor: "rgb(20, 20, 20)", getPropertyValue: () => "",
    }),
    MutationObserver: class { observe() {} disconnect() {} },
  };
  vm.createContext(ctx);
  vm.runInContext(SOURCE, ctx, { filename: "lumen_menu.js" });
  win.__lumenThemeApplied = "theme-b";
  const index = queue.findIndex((job) => job.delay === 2000);
  queue.splice(index, 1)[0].fn();
  const btn = findById(root, "lumen-moon-btn");
  return {
    fallback: !!btn && btn.classList.contains("lumen-fallback"),
    theme: btn && btn.dataset.lumenTheme,
  };
}

// The menu bundle is composed before the theme asset bundle. The configured
// theme is therefore the stable session identity; __lumenThemeApplied may only
// appear a little later when the theme script executes. That late marker is
// initial settling, not a user theme switch, and must not relocate the button.
function runConfiguredThemeSettlesWithoutMove(labels) {
  const { root, head, body } = buildShell(labels);
  const queue = [];
  const win = { __lumenConfiguredTheme: "theme-a" };
  const doc = makeDocument(root, head, body);
  doc.elementFromPoint = () => findById(root, "lumen-moon-btn");
  const ctx = {
    window: win, document: doc,
    location: { hostname: "steamloopback.host" },
    navigator: { language: "en" }, console: { log() {} },
    setTimeout: (fn, delay) => { queue.push({ fn, delay }); return queue.length; },
    clearTimeout: () => {},
    getComputedStyle: () => ({
      display: "flex", visibility: "visible", opacity: "1",
      backgroundColor: "rgb(20, 20, 20)", getPropertyValue: () => "",
    }),
    MutationObserver: class { observe() {} disconnect() {} },
  };
  vm.createContext(ctx);
  vm.runInContext(SOURCE, ctx, { filename: "lumen_menu.js" });
  const original = findById(root, "lumen-moon-btn");
  win.__lumenThemeApplied = "theme-a";
  const index = queue.findIndex((job) => job.delay === 2000);
  queue.splice(index, 1)[0].fn();
  const current = findById(root, "lumen-moon-btn");
  return {
    sameNode: current === original,
    fallback: !!current && current.classList.contains("lumen-fallback"),
    theme: current && current.dataset.lumenTheme,
  };
}

function runOwnOverlayCoversButton(labels) {
  const { root, head, body, menubar } = buildShell(labels);
  const queue = [];
  const doc = makeDocument(root, head, body);
  const overlay = new El("div"); overlay.id = "lumen-settings-overlay"; body.appendChild(overlay);
  doc.elementFromPoint = () => overlay;
  const ctx = {
    window: {}, document: doc,
    location: { hostname: "steamloopback.host" },
    navigator: { language: "en" }, console: { log() {} },
    setTimeout: (fn, delay) => { queue.push({ fn, delay }); return queue.length; },
    clearTimeout: () => {},
    getComputedStyle: () => ({
      display: "flex", visibility: "visible", opacity: "1",
      backgroundColor: "rgb(20, 20, 20)", getPropertyValue: () => "",
    }),
    MutationObserver: class { observe() {} disconnect() {} },
  };
  vm.createContext(ctx);
  vm.runInContext(SOURCE, ctx, { filename: "lumen_menu.js" });
  const index = queue.findIndex((job) => job.delay === 2000);
  queue.splice(index, 1)[0].fn();
  const btn = findById(root, "lumen-moon-btn");
  return { native: !!btn && menubar.contains(btn) && !btn.classList.contains("lumen-fallback") };
}

// label order: Steam, View, Friends, Games, Help (localized)
const LANGS = {
  "en":    ["Steam", "View", "Friends", "Games", "Help"],
  "pt-BR": ["Steam", "Exibir", "Amigos", "Jogos", "Ajuda"],
  "ru":    ["Steam", "Вид", "Друзья", "Игры", "Справка"],
  "de":    ["Steam", "Ansicht", "Freunde", "Spiele", "Hilfe"],
  "fr":    ["Steam", "Afficher", "Amis", "Jeux", "Aide"],
  "ja":    ["Steam", "表示", "フレンド", "ゲーム", "ヘルプ"],
  "zh-CN": ["Steam", "查看", "好友", "游戏", "帮助"],
  "ar":    ["Steam", "عرض", "الأصدقاء", "الألعاب", "مساعدة"],
};

let failures = 0;
for (const [lang, labels] of Object.entries(LANGS)) {
  const { btn, menubar } = runMenu(labels, lang);
  if (!btn) {
    console.error(`FAIL [${lang}]: moon button was not anchored`);
    failures++;
  } else if (!menubar.contains(btn)) {
    console.error(`FAIL [${lang}]: moon button anchored outside the menubar`);
    failures++;
  } else {
    console.log(`ok   [${lang}]: moon button anchored in the menubar`);
  }
}

if (failures) {
  console.error(`\n${failures} language(s) failed`);
  process.exit(1);
}
console.log("\nall languages ok");

// ── late-appearing menubar (cold start) ─────────────────────────────────────
// The old code gave up after ~30 retries; a menubar that renders at tick 45
// must still get the button.
const PT = ["Steam", "Exibir", "Amigos", "Jogos", "Ajuda"];
const late = runLateMenu(PT, 45, 200);
if (!late.btn) {
  console.error("FAIL [late]: menubar appeared at tick 45 but button never anchored");
  process.exit(1);
}
console.log("ok   [late]: button anchored after a late-rendering menubar");

// ── observer-driven anchor (no waiting for the retry timer) ──────────────────
// When injection lands just before the menubar paints, waiting out the 1s retry
// is what delays the button. A document observer must anchor on the mutation
// that renders the menubar, without any timer firing — and must then disconnect.
function runObserverMenu(labels) {
  const root = new El("div");
  const head = new El("div"); root.appendChild(head);
  const body = new El("div"); root.appendChild(body);
  const titlebar = new El("div"); body.appendChild(titlebar);

  const timers = [];
  const observers = [];
  const ctx = {
    window: {},
    document: makeDocument(root, head, body),
    location: { hostname: "steamloopback.host" },
    navigator: { language: "en" },
    console: { log() {} },
    setTimeout: (fn) => { timers.push(fn); return timers.length; },
    clearTimeout: () => {},
    MutationObserver: class {
      constructor(cb) { this.cb = cb; this.disconnected = false; observers.push(this); }
      observe() { this.observing = true; }
      disconnect() { this.disconnected = true; this.observing = false; }
    },
  };
  vm.createContext(ctx);
  vm.runInContext(SOURCE, ctx, { filename: "lumen_menu.js" });

  const docObservers = observers.filter((o) => o.observing);
  const timersBefore = timers.length;

  // The menubar renders; the observer fires for that mutation batch.
  const menubar = new El("div");
  labels.forEach((label, idx) => {
    const wrap = new El("div");
    if (idx === 0) {
      const inner = new El("div");
      inner.appendChild(new El("div"));
      inner.appendText(label);
      wrap.appendChild(inner);
    } else {
      const leaf = new El("div"); leaf.textContent = label; wrap.appendChild(leaf);
    }
    menubar.appendChild(wrap);
  });
  titlebar.appendChild(menubar);

  // Other fragments install their own document observers, so identify the
  // menubar's by behaviour: the one whose callback anchors the button.
  let anchoredBy = null;
  for (const o of docObservers) {
    if (findById(root, "lumen-moon-btn")) break;
    o.cb([], o);
    if (findById(root, "lumen-moon-btn")) { anchoredBy = o; break; }
  }

  return {
    btn: findById(root, "lumen-moon-btn"),
    menubar,
    hadDocObserver: anchoredBy !== null,
    hadPendingTimer: timersBefore > 0,
    docObserverDisconnected: anchoredBy !== null && anchoredBy.disconnected,
  };
}

const obs = runObserverMenu(LANGS.en);
if (!obs.hadDocObserver) {
  console.error("FAIL [observer]: no document observer anchored the button on a mutation");
  process.exit(1);
}
if (!obs.btn || !obs.menubar.contains(obs.btn)) {
  console.error("FAIL [observer]: mutation did not anchor the button in the menubar");
  process.exit(1);
}
// No queued timer callback is ever executed in this scenario, so the anchor can
// only have come from the mutation: the retry timer is still pending.
if (!obs.hadPendingTimer) {
  console.error("FAIL [observer]: the retry timer should still be pending (nothing ran it)");
  process.exit(1);
}
if (!obs.docObserverDisconnected) {
  console.error("FAIL [observer]: document observer kept scanning after anchoring");
  process.exit(1);
}
console.log("ok   [observer]: menubar mutation anchors immediately, then stops scanning");

const replaced = runThemeReplacesMenubar(PT);
if (!replaced.btn) {
  console.error("FAIL [theme replacement]: access button vanished with the native menubar");
  process.exit(1);
}
console.log("ok   [theme replacement]: fallback survives a complete menubar replacement");

const covered = runThemeCoversButton(PT);
if (!covered.fallback) {
  console.error("FAIL [theme cover]: covered button was not promoted to the fixed fallback");
  process.exit(1);
}
console.log("ok   [theme cover]: covered button is promoted to the fixed fallback");
if (!covered.slotted) {
  console.error("FAIL [fallback slot]: fallback overlaps Steam's dynamic download area");
  process.exit(1);
}
console.log("ok   [fallback slot]: fallback uses the empty titlebar spacer");
const collision = runFallbackAvoidsDynamicControls(PT);
if (collision.first.right > collision.firstLimit || collision.second.right > collision.secondLimit ||
    collision.second.left >= collision.first.left) {
  console.error("FAIL [fallback collision]: fallback overlaps a fixed theme/download control");
  process.exit(1);
}
console.log("ok   [fallback collision]: fallback tracks the rightmost truly free titlebar slot");
if (runDefaultPaletteCleanup(PT)) {
  console.error("FAIL [default palette]: browser colors leaked into Lumen without a custom theme");
  process.exit(1);
}
console.log("ok   [default palette]: no adaptive colors without a custom theme");

const restored = runThemeReturnsNativeMenubar(PT);
if (!restored.native) {
  console.error("FAIL [theme restore]: fallback stayed fixed after the native menubar returned");
  process.exit(1);
}
console.log("ok   [theme restore]: theme change restores the native Help-side anchor");

const lockedNative = runNativeAnchorSurvivesTransientCover(PT);
if (!lockedNative.native || !lockedNative.sameNode) {
  console.error("FAIL [anchor lock]: same-theme hit-test moved the native Help-side button");
  process.exit(1);
}
console.log("ok   [anchor lock]: native Help-side position stays locked for the theme session");

const customSwitch = runCustomThemeSwitchKeepsFallback(PT);
if (!customSwitch.fallback || customSwitch.theme !== "theme-b") {
  console.error("FAIL [custom switch]: custom-theme change recreated an intermediate native button");
  process.exit(1);
}
console.log("ok   [custom switch]: custom-theme change selects its fallback without a position jump");

const configuredSettle = runConfiguredThemeSettlesWithoutMove(PT);
if (!configuredSettle.sameNode || !configuredSettle.fallback || configuredSettle.theme !== "theme-a") {
  console.error("FAIL [configured theme]: late applied marker relocated the session button");
  process.exit(1);
}
console.log("ok   [configured theme]: initial theme settling does not relocate the session button");

const ownOverlay = runOwnOverlayCoversButton(PT);
if (!ownOverlay.native) {
  console.error("FAIL [own overlay]: opening Lumen incorrectly promoted its button to fallback");
  process.exit(1);
}
console.log("ok   [own overlay]: Lumen overlay does not trigger its own fallback");

// Custom theme fallback styling must blend cleanly (adaptive palette + rounded
// pill/circle, never the old harsh opaque dark-grey square box), and when a
// full-width custom header covers the spacer, placement must prefer the
// rightmost non-overlapping slot instead of slamming against minLeft.
function runFallbackHeaderOverlayPlacement(labels) {
  const { root, head, body, spacer } = buildShell(labels);
  const doc = makeDocument(root, head, body);
  const fullHeader = new El("div");
  doc.elementFromPoint = () => fullHeader;
  const ctx = {
    window: { __lumenConfiguredTheme: "custom-header-theme" },
    document: doc,
    location: { hostname: "steamloopback.host" },
    navigator: { language: "en" },
    console: { log() {} },
    setTimeout: () => 0,
    clearTimeout: () => {},
    getComputedStyle: () => ({
      display: "flex", visibility: "visible", opacity: "1",
      backgroundColor: "rgb(20, 20, 20)", getPropertyValue: () => "",
    }),
    MutationObserver: class { observe() {} disconnect() {} },
  };
  vm.createContext(ctx);
  vm.runInContext(SOURCE, ctx, { filename: "lumen_menu.js" });
  const btn = findById(root, "lumen-moon-btn");
  const style = findById(root, "lumen-menu-styles");
  const rect = btn && btn.getBoundingClientRect();
  return {
    btn,
    rect,
    spacerRect: spacer.getBoundingClientRect(),
    css: style ? style.textContent : "",
  };
}
const headerFallback = runFallbackHeaderOverlayPlacement(PT);
if (!headerFallback.btn || !headerFallback.btn.classList.contains("lumen-fallback")) {
  console.error("FAIL [fallback style]: custom theme did not render fallback button");
  process.exit(1);
}
if (headerFallback.css.indexOf("rgba(28,31,37,.98)") >= 0 ||
    headerFallback.css.indexOf("border-radius:999px!important") < 0 ||
    headerFallback.css.indexOf("--lumen-theme-raised") < 0) {
  console.error("FAIL [fallback style]: fallback button CSS did not use adaptive rounded styling");
  process.exit(1);
}
if (!headerFallback.rect || headerFallback.rect.left <= headerFallback.spacerRect.left + 8) {
  console.error("FAIL [fallback header]: fallback slammed against minLeft under full-width header overlay");
  process.exit(1);
}
console.log("ok   [fallback header]: adaptive rounded fallback avoids minLeft under custom headers");

// ── Theme-agnostic geometric alignment & collision avoidance tests ──────────
function makeRect(left, top, width, height) {
  return { x: left, y: top, left, top, right: left + width, bottom: top + height, width, height };
}

function rectsOverlap(a, b) {
  return a.left < b.right && a.right > b.left && a.top < b.bottom && a.bottom > b.top;
}

// 1. Vanilla Steam menubar: in-flow, align-self:center CSS, no sibling overlap;
//    and hidden menubar (display:none) automatically routes to fallback.
function runVanillaAndHiddenMenubarCheck() {
  const { root, head, body, menubar, spacer } = buildShell(PT);
  menubar.getBoundingClientRect = () => makeRect(0, 0, 260, 32);
  spacer.getBoundingClientRect = () => makeRect(260, 0, 1200, 32);
  const ctx = {
    window: { innerWidth: 1920, innerHeight: 1080 },
    document: makeDocument(root, head, body),
    location: { hostname: "steamloopback.host" },
    navigator: { language: "en" },
    console: { log() {} },
    setTimeout: () => 0,
    clearTimeout: () => {},
    getComputedStyle: () => ({
      display: "flex", visibility: "visible", opacity: "1",
      backgroundColor: "rgb(20, 20, 20)", color: "rgb(220, 220, 220)",
      getPropertyValue: () => "",
    }),
    MutationObserver: class { observe() {} disconnect() {} },
  };
  vm.createContext(ctx);
  vm.runInContext(SOURCE, ctx, { filename: "lumen_menu.js" });
  const btn = findById(root, "lumen-moon-btn");
  const style = findById(root, "lumen-menu-styles");

  // Now test hidden menubar (display:none) without any configured theme key.
  const h = buildShell(PT);
  h.menubar.getBoundingClientRect = () => makeRect(0, 0, 0, 0);
  h.spacer.getBoundingClientRect = () => makeRect(0, 0, 1400, 38);
  const ctxHidden = {
    window: { innerWidth: 1920, innerHeight: 1080 },
    document: makeDocument(h.root, h.head, h.body),
    location: { hostname: "steamloopback.host" },
    navigator: { language: "en" },
    console: { log() {} },
    setTimeout: () => 0,
    clearTimeout: () => {},
    getComputedStyle: (el) => ({
      display: el === h.menubar ? "none" : "flex",
      visibility: "visible", opacity: "1",
      backgroundColor: "rgb(20, 20, 20)", color: "rgb(220, 220, 220)",
      getPropertyValue: () => "",
    }),
    MutationObserver: class { observe() {} disconnect() {} },
  };
  vm.createContext(ctxHidden);
  vm.runInContext(SOURCE, ctxHidden, { filename: "lumen_menu.js" });
  const hiddenBtn = findById(h.root, "lumen-moon-btn");
  return {
    vanillaNative: !!btn && menubar.contains(btn) && !btn.classList.contains("lumen-fallback"),
    hasAlignSelf: !!(style && style.textContent.indexOf("align-self:center") >= 0),
    hiddenPromoted: !!hiddenBtn && hiddenBtn.classList.contains("lumen-fallback"),
  };
}
const vanillaCheck = runVanillaAndHiddenMenubarCheck();
if (!vanillaCheck.vanillaNative || !vanillaCheck.hasAlignSelf || !vanillaCheck.hiddenPromoted) {
  console.error("FAIL [vanilla/hidden menubar]:", vanillaCheck);
  process.exit(1);
}
console.log("ok   [vanilla/hidden menubar]: native in-flow centered, hidden menubar auto-promotes");

// 2. Hidden menubar + right-side uniform icon cluster (Minimal-Dark-like geometry)
function runUniformRightClusterTest() {
  const root = new El("div");
  const head = new El("div"); root.appendChild(head);
  const body = new El("div"); root.appendChild(body);
  const headerWrap = new El("div"); body.appendChild(headerWrap);
  headerWrap.getBoundingClientRect = () => makeRect(0, 0, 1920, 38);
  const titlebar = new El("div"); headerWrap.appendChild(titlebar);
  titlebar.getBoundingClientRect = () => makeRect(0, 0, 1920, 38);

  const menubar = new El("div"); titlebar.appendChild(menubar);
  menubar.getBoundingClientRect = () => makeRect(0, 0, 0, 0);
  PT.forEach((label) => { const d = new El("div"); d.textContent = label; menubar.appendChild(d); });

  const spacer = new El("div"); titlebar.appendChild(spacer);
  spacer.getBoundingClientRect = () => makeRect(0, 0, 1510, 38);

  const cluster = new El("div"); titlebar.appendChild(cluster);
  cluster.getBoundingClientRect = () => makeRect(1520, 4, 392, 30);
  const controlRects = [
    makeRect(1520, 5, 28, 28), // bell (centerY = 19)
    makeRect(1554, 4, 126, 30), // avatar (centerY = 19)
    makeRect(1686, 5, 28, 28), // chat (centerY = 19)
    makeRect(1720, 5, 28, 28), // downloads (centerY = 19)
    makeRect(1794, 5, 118, 28), // window controls (centerY = 19)
  ];
  controlRects.forEach((r) => {
    const b = new El("button");
    b.getBoundingClientRect = () => r;
    cluster.appendChild(b);
  });

  const doc = makeDocument(root, head, body);
  doc.elementFromPoint = (x) => (x < 1510 ? spacer : cluster);
  const ctx = {
    window: { innerWidth: 1920, innerHeight: 1080, __lumenConfiguredTheme: "uniform-right-theme" },
    document: doc,
    location: { hostname: "steamloopback.host" },
    navigator: { language: "en" },
    console: { log() {} },
    setTimeout: () => 0,
    clearTimeout: () => {},
    getComputedStyle: (el) => ({
      display: el === menubar ? "none" : "flex",
      visibility: "visible", opacity: "1",
      backgroundColor: "rgb(20, 20, 20)", color: "rgb(220, 220, 220)",
      getPropertyValue: () => "",
    }),
    MutationObserver: class { observe() {} disconnect() {} },
  };
  vm.createContext(ctx);
  vm.runInContext(SOURCE, ctx, { filename: "lumen_menu.js" });
  const btn = findById(root, "lumen-moon-btn");
  const r = btn.getBoundingClientRect();
  const centerY = r.top + r.height / 2;
  const overlaps = controlRects.some((cr) => rectsOverlap(r, cr));
  const gap = 1520 - r.right;
  return { r, centerY, overlaps, gap };
}
const uniform = runUniformRightClusterTest();
if (uniform.overlaps || uniform.centerY !== 19 || uniform.r.height !== 28 || uniform.gap < 4 || uniform.gap > 12) {
  console.error("FAIL [uniform right cluster]:", uniform);
  process.exit(1);
}
console.log("ok   [uniform right cluster]: exact centerY=19, matched 28px height, clean gap, zero overlap");

// 3. Hidden menubar + right-side pill row with top offset (Material-like geometry)
function runOffsetPillRowTest() {
  const root = new El("div");
  const head = new El("div"); root.appendChild(head);
  const body = new El("div"); root.appendChild(body);
  const headerWrap = new El("div"); body.appendChild(headerWrap);
  headerWrap.getBoundingClientRect = () => makeRect(0, 0, 1920, 36);
  const titlebar = new El("div"); headerWrap.appendChild(titlebar);
  titlebar.getBoundingClientRect = () => makeRect(0, 0, 1920, 36);

  const menubar = new El("div"); titlebar.appendChild(menubar);
  menubar.getBoundingClientRect = () => makeRect(0, 0, 0, 0);
  PT.forEach((label) => { const d = new El("div"); d.textContent = label; menubar.appendChild(d); });

  const spacer = new El("div"); titlebar.appendChild(spacer);
  spacer.getBoundingClientRect = () => makeRect(0, 0, 1456, 36);

  const pills = new El("div"); titlebar.appendChild(pills);
  pills.getBoundingClientRect = () => makeRect(1460, 8, 452, 24);
  const pillRects = [
    makeRect(1460, 8, 52, 24),  // news pill (centerY = 20)
    makeRect(1519, 8, 24, 24),  // bell (centerY = 20)
    makeRect(1550, 8, 110, 24), // account pill (centerY = 20)
  ];
  pillRects.forEach((r) => {
    const b = new El("button");
    b.getBoundingClientRect = () => r;
    pills.appendChild(b);
  });

  const doc = makeDocument(root, head, body);
  doc.elementFromPoint = (x) => (x < 1456 ? spacer : pills);
  const ctx = {
    window: { innerWidth: 1920, innerHeight: 1080, __lumenConfiguredTheme: "pill-row-theme" },
    document: doc,
    location: { hostname: "steamloopback.host" },
    navigator: { language: "en" },
    console: { log() {} },
    setTimeout: () => 0,
    clearTimeout: () => {},
    getComputedStyle: (el) => ({
      display: el === menubar ? "none" : "flex",
      visibility: "visible", opacity: "1",
      backgroundColor: "rgb(20, 20, 20)", color: "rgb(220, 220, 220)",
      getPropertyValue: () => "",
    }),
    MutationObserver: class { observe() {} disconnect() {} },
  };
  vm.createContext(ctx);
  vm.runInContext(SOURCE, ctx, { filename: "lumen_menu.js" });
  const btn = findById(root, "lumen-moon-btn");
  const r = btn.getBoundingClientRect();
  const centerY = r.top + r.height / 2;
  const overlaps = pillRects.some((cr) => rectsOverlap(r, cr));
  return { r, centerY, overlaps, gap: 1460 - r.right };
}
const pillRow = runOffsetPillRowTest();
if (pillRow.overlaps || pillRow.centerY !== 20 || pillRow.r.height !== 24 || pillRow.r.top < 2 || pillRow.gap < 4 || pillRow.gap > 12) {
  console.error("FAIL [offset pill row]:", pillRow);
  process.exit(1);
}
console.log("ok   [offset pill row]: exact centerY=20, matched 24px height, no top clip, zero overlap");

// 4. Transparent/collapsed menubar + left brand + centered nav + right window controls
//    (SpaceTheme-like geometry): must anchor beside right window controls, NOT float
//    orphaned in the empty gap between left brand and centered nav!
function runCenteredNavLayoutTest() {
  const root = new El("div");
  const head = new El("div"); root.appendChild(head);
  const body = new El("div"); root.appendChild(body);
  const headerWrap = new El("div"); body.appendChild(headerWrap);
  headerWrap.getBoundingClientRect = () => makeRect(0, 0, 1920, 46);

  const titlebar = new El("div"); headerWrap.appendChild(titlebar);
  titlebar.getBoundingClientRect = () => makeRect(0, 0, 1920, 46);

  // Menubar: item 0 (brand) visible at 16..128; items 1..4 transparent text at 128..323
  const menubar = new El("div"); titlebar.appendChild(menubar);
  menubar.getBoundingClientRect = () => makeRect(0, 0, 323, 46);
  const transparentItems = new Set();
  const brandItem = new El("div");
  brandItem.textContent = "Steam";
  brandItem.getBoundingClientRect = () => makeRect(16, 0, 112, 46);
  menubar.appendChild(brandItem);
  ["View", "Friends", "Games", "Help"].forEach((label, i) => {
    const item = new El("div");
    item.textContent = label;
    item.getBoundingClientRect = () => makeRect(128 + i * 48, 0, 48, 46);
    transparentItems.add(item);
    menubar.appendChild(item);
  });

  const spacer = new El("div"); titlebar.appendChild(spacer);
  spacer.getBoundingClientRect = () => makeRect(323, 0, 1498, 46);

  // Account cluster moved to bottom of window (off-band)
  const account = new El("div"); titlebar.appendChild(account);
  account.getBoundingClientRect = () => makeRect(16, 946, 283, 90);

  // Window controls on right, overflowing left to 1794 with height 32 (centerY = 16)
  const winCtrlWrap = new El("div"); titlebar.appendChild(winCtrlWrap);
  winCtrlWrap.getBoundingClientRect = () => makeRect(1821, 0, 99, 46);
  const winBtns = [
    makeRect(1794, 0, 42, 32),
    makeRect(1836, 0, 42, 32),
    makeRect(1878, 0, 42, 32),
  ];
  winBtns.forEach((r) => {
    const b = new El("button");
    b.getBoundingClientRect = () => r;
    winCtrlWrap.appendChild(b);
  });

  // Absolutely positioned centered SuperNav as sibling of titlebar inside headerWrap
  const nav = new El("div"); headerWrap.appendChild(nav);
  nav.getBoundingClientRect = () => makeRect(671, 0, 578, 46);
  const navLinks = [
    makeRect(671, 0, 120, 46),
    makeRect(800, 0, 140, 46),
    makeRect(950, 0, 150, 46),
    makeRect(1110, 0, 139, 46),
  ];
  navLinks.forEach((r, idx) => {
    const a = new El("a");
    a.textContent = ["STORE", "LIBRARY", "COMMUNITY", "USER"][idx];
    a.getBoundingClientRect = () => r;
    nav.appendChild(a);
  });

  const allObstacles = [makeRect(16, 0, 112, 46), ...navLinks, ...winBtns];
  const doc = makeDocument(root, head, body);
  doc.elementFromPoint = (x) => {
    if (x < 323) return menubar;
    if (x >= 671 && x <= 1249) return nav;
    if (x >= 1794) return winCtrlWrap;
    return spacer;
  };
  const ctx = {
    window: { innerWidth: 1920, innerHeight: 1080, __lumenConfiguredTheme: "centered-nav-theme" },
    document: doc,
    location: { hostname: "steamloopback.host" },
    navigator: { language: "en" },
    console: { log() {} },
    setTimeout: () => 0,
    clearTimeout: () => {},
    getComputedStyle: (el) => ({
      display: "flex", visibility: "visible", opacity: "1",
      backgroundColor: "rgba(0, 0, 0, 0)",
      color: transparentItems.has(el) ? "rgba(0, 0, 0, 0)" : "rgb(200, 200, 220)",
      getPropertyValue: () => "",
    }),
    MutationObserver: class { observe() {} disconnect() {} },
  };
  vm.createContext(ctx);
  vm.runInContext(SOURCE, ctx, { filename: "lumen_menu.js" });
  const btn = findById(root, "lumen-moon-btn");
  const r = btn.getBoundingClientRect();
  const centerY = r.top + r.height / 2;
  const overlaps = allObstacles.some((ob) => rectsOverlap(r, ob));
  const gapToWinCtrls = 1794 - r.right;
  const orphanedInLeftGap = r.left >= 128 && r.right <= 671;
  return { r, centerY, overlaps, gapToWinCtrls, orphanedInLeftGap };
}
const centeredNav = runCenteredNavLayoutTest();
if (centeredNav.overlaps || centeredNav.orphanedInLeftGap || centeredNav.centerY !== 16 ||
    centeredNav.r.top < 2 || centeredNav.gapToWinCtrls < 4 || centeredNav.gapToWinCtrls > 12) {
  console.error("FAIL [centered nav layout]:", centeredNav);
  process.exit(1);
}
console.log("ok   [centered nav layout]: anchored beside right controls (not orphaned), centerY=16, zero overlap");

// 5. Resize & theme-switch relocation without leaks or polling storms
function runResizeAndThemeCleanupTest() {
  const root = new El("div");
  const head = new El("div"); root.appendChild(head);
  const body = new El("div"); root.appendChild(body);
  const titlebar = new El("div"); body.appendChild(titlebar);

  let width = 1600;
  let rightClusterLeft = 1360;
  titlebar.getBoundingClientRect = () => makeRect(0, 0, width, 40);
  const menubar = new El("div"); titlebar.appendChild(menubar);
  menubar.getBoundingClientRect = () => makeRect(0, 0, 240, 40);
  PT.forEach((label) => { const d = new El("div"); d.textContent = label; menubar.appendChild(d); });

  const spacer = new El("div"); titlebar.appendChild(spacer);
  spacer.getBoundingClientRect = () => makeRect(240, 0, rightClusterLeft - 240, 40);

  const rightGroup = new El("div"); titlebar.appendChild(rightGroup);
  rightGroup.getBoundingClientRect = () => makeRect(rightClusterLeft, 6, width - rightClusterLeft, 28);
  const rightBtn = new El("button");
  rightBtn.getBoundingClientRect = () => makeRect(rightClusterLeft, 6, 28, 28);
  rightGroup.appendChild(rightBtn);

  const listeners = { resize: [] };
  const observers = [];
  const resizeObservers = [];
  const timers = [];
  let nextTimerId = 1;
  const win = {
    get innerWidth() { return width; },
    innerHeight: 900,
    __lumenThemeApplied: "theme-x",
    addEventListener(type, fn) { (listeners[type] = listeners[type] || []).push(fn); },
    removeEventListener(type, fn) {
      listeners[type] = (listeners[type] || []).filter((f) => f !== fn);
    },
  };
  const doc = makeDocument(root, head, body);
  doc.elementFromPoint = (x) => (x < rightClusterLeft ? spacer : rightGroup);
  const ctx = {
    window: win,
    document: doc,
    location: { hostname: "steamloopback.host" },
    navigator: { language: "en" },
    console: { log() {} },
    setTimeout: (fn, delay) => { const id = nextTimerId++; timers.push({ id, fn, delay, cleared: false }); return id; },
    clearTimeout: (id) => { const t = timers.find((x) => x.id === id); if (t) t.cleared = true; },
    getComputedStyle: () => ({
      display: "flex", visibility: "visible", opacity: "1",
      backgroundColor: "rgb(20, 20, 20)", color: "rgb(220, 220, 220)",
      getPropertyValue: () => "",
    }),
    MutationObserver: class {
      constructor(cb) { this.cb = cb; this.disconnected = false; observers.push(this); }
      observe() { this.observing = true; }
      disconnect() { this.disconnected = true; this.observing = false; }
    },
    ResizeObserver: class {
      constructor(cb) { this.cb = cb; this.disconnected = false; resizeObservers.push(this); }
      observe() { this.observing = true; }
      disconnect() { this.disconnected = true; this.observing = false; }
    },
  };
  vm.createContext(ctx);
  vm.runInContext(SOURCE, ctx, { filename: "lumen_menu.js" });

  const initialRect = findById(root, "lumen-moon-btn").getBoundingClientRect();
  const resizeListenersBefore = listeners.resize.length;

  // Fire a burst of 5 resize events as window narrows from 1600 -> 1100
  width = 1100;
  rightClusterLeft = 880;
  const timersBeforeBurst = timers.filter((t) => !t.cleared && t.delay === 180).length;
  for (let i = 0; i < 5; i++) listeners.resize.forEach((fn) => fn());
  const scheduledByBurst = timers.filter((t) => !t.cleared && t.delay === 180).length - timersBeforeBurst;

  // Run the single coalesced reposition timer
  const repositionJob = timers.find((t) => !t.cleared && t.delay === 180);
  if (repositionJob) { repositionJob.cleared = true; repositionJob.fn(); }
  const afterResizeRect = findById(root, "lumen-moon-btn").getBoundingClientRect();

  // Switch back to default theme -> must remove resize listener and disconnect fallback ResizeObserver
  win.__lumenThemeApplied = "";
  const watchdog = timers.find((t) => !t.cleared && t.delay === 2000);
  if (watchdog) { watchdog.cleared = true; watchdog.fn(); }
  const resizeListenersAfterRestore = listeners.resize.length;
  const activeResizeObserversAfterRestore = resizeObservers.filter((o) => !o.disconnected).length;

  return {
    initialRect,
    afterResizeRect,
    resizeListenersBefore,
    scheduledByBurst,
    resizeListenersAfterRestore,
    activeResizeObserversAfterRestore,
  };
}
const resizeCheck = runResizeAndThemeCleanupTest();
if (resizeCheck.resizeListenersBefore !== 1 ||
    resizeCheck.scheduledByBurst !== 1 ||
    resizeCheck.afterResizeRect.right > 880 ||
    resizeCheck.afterResizeRect.left >= resizeCheck.initialRect.left ||
    resizeCheck.resizeListenersAfterRestore !== 0 ||
    resizeCheck.activeResizeObserversAfterRestore !== 0) {
  console.error("FAIL [resize/theme cleanup]:", resizeCheck);
  process.exit(1);
}
console.log("ok   [resize/theme cleanup]: coalesced resize relocation + zero listener/observer leaks");

// Regression (Fix 2a): inline style mutations (e.g. --mX/--mY on pointermove)
// inside headerRoot must NOT be observed by fallbackMutationObserver and must
// NOT trigger placeFallbackButton / collectHeaderControls.
function runStyleMutationNoThrashTest() {
  const { root, head, body, menubar, spacer } = buildShell(["Steam", "View", "Friends", "Games", "Help"]);
  const titlebar = menubar.parentElement;
  titlebar.getBoundingClientRect = () => ({ x: 0, y: 0, left: 0, top: 0, right: 1600, bottom: 40, width: 1600, height: 40 });
  menubar.getBoundingClientRect = () => ({ x: 10, y: 8, left: 10, top: 8, right: 260, bottom: 32, width: 250, height: 24 });
  spacer.getBoundingClientRect = () => ({ x: 270, y: 0, left: 270, top: 0, right: 1200, bottom: 40, width: 930, height: 40 });

  const headerChild = new El("button");
  headerChild.textContent = "Store";
  let childRectCalls = 0;
  headerChild.getBoundingClientRect = () => {
    childRectCalls++;
    return { x: 1220, y: 8, left: 1220, top: 8, right: 1300, bottom: 32, width: 80, height: 24 };
  };
  titlebar.appendChild(headerChild);

  const timers = [];
  const mutationObservations = [];
  const resizeObservedTargets = [];
  const doc = {
    head, body, documentElement: root,
    createElement: (t) => new El(t),
    getElementById: (id) => findById(root, id),
    querySelectorAll: () => walk(root),
    addEventListener() {}, removeEventListener() {},
    elementFromPoint: () => spacer,
  };
  const win = {
    innerWidth: 1600, innerHeight: 900,
    __lumenThemeApplied: "CustomTheme",
    addEventListener() {}, removeEventListener() {},
    Millennium: { callServerMethod: () => Promise.resolve("{}") },
  };
  const ctx = {
    window: win, document: doc,
    location: { hostname: "steamloopback.host" },
    console: { log() {}, warn() {}, error() {} },
    setTimeout(fn, delay) { const job = { fn, delay, cleared: false }; timers.push(job); return job; },
    clearTimeout(job) { if (job) job.cleared = true; },
    Date, Promise, Array, Set, Number, Math, String, RegExp, Object, JSON,
    getComputedStyle: () => ({
      display: "flex", visibility: "visible", opacity: "1",
      backgroundColor: "rgb(20, 20, 20)", color: "rgb(220, 220, 220)",
      getPropertyValue: () => "",
    }),
    MutationObserver: class {
      constructor(cb) { this.cb = cb; }
      observe(target, opts) { mutationObservations.push({ target, opts, cb: this.cb }); }
      disconnect() {}
    },
    ResizeObserver: class {
      constructor(cb) { this.cb = cb; }
      observe(target) { resizeObservedTargets.push(target); }
      disconnect() {}
    },
  };
  vm.createContext(ctx);
  vm.runInContext(SOURCE, ctx, { filename: "lumen_menu.js" });

  const fallbackObs = mutationObservations.find((o) => o.target === titlebar);
  if (!fallbackObs || !fallbackObs.opts || !Array.isArray(fallbackObs.opts.attributeFilter)) {
    throw new Error("fallbackMutationObserver did not observe headerRoot with attributeFilter");
  }
  if (fallbackObs.opts.attributeFilter.includes("style")) {
    throw new Error("fallbackMutationObserver must NOT include 'style' in attributeFilter");
  }
  if (!resizeObservedTargets.includes(titlebar)) {
    throw new Error("fallbackResizeObserver must observe headerRoot");
  }

  // Simulate pointermove updating --mX / --mY inline styles inside headerRoot.
  // Because "style" is excluded from attributeFilter, only matching attributes
  // would invoke the callback.
  const rectCallsBefore = childRectCalls;
  const timersBefore = timers.filter((t) => !t.cleared && t.delay === 180).length;
  for (let i = 0; i < 60; i++) {
    headerChild.style.setProperty("--mX", i + "px");
    headerChild.style.setProperty("--mY", (i * 2) + "px");
    if (fallbackObs.opts.attributeFilter.includes("style")) {
      fallbackObs.cb([{ type: "attributes", attributeName: "style", target: headerChild }]);
    }
  }
  const timersAfter = timers.filter((t) => !t.cleared && t.delay === 180).length;
  if (timersAfter !== timersBefore || childRectCalls !== rectCallsBefore) {
    throw new Error("inline style mutations triggered reposition or layout reads");
  }
}
runStyleMutationNoThrashTest();
console.log("ok   [fix2 style mutation]: inline style updates never trigger fallback relayout");

// Regression (Fix 2b): watchdog fast-path skips collectHeaderControls and 9-point
// probing when #lumen-moon-btn is healthy and hit-tests to itself (or a child),
// yet still recovers immediately when occluded or detached.
function runWatchdogFastPathTest() {
  const { root, head, body, menubar, spacer } = buildShell(["Steam", "View", "Friends", "Games", "Help"]);
  const titlebar = menubar.parentElement;
  titlebar.getBoundingClientRect = () => ({ x: 0, y: 0, left: 0, top: 0, right: 1600, bottom: 40, width: 1600, height: 40 });
  menubar.getBoundingClientRect = () => ({ x: 10, y: 8, left: 10, top: 8, right: 260, bottom: 32, width: 250, height: 24 });
  spacer.getBoundingClientRect = () => ({ x: 270, y: 0, left: 270, top: 0, right: 1200, bottom: 40, width: 930, height: 40 });

  let controlRectReads = 0;
  const rightBtn = new El("button");
  rightBtn.textContent = "Downloads";
  rightBtn.getBoundingClientRect = () => {
    controlRectReads++;
    return { x: 1220, y: 8, left: 1220, top: 8, right: 1320, bottom: 32, width: 100, height: 24 };
  };
  titlebar.appendChild(rightBtn);

  const occluder = new El("div");
  let occluded = false;
  let efpCalls = 0;
  let btnRef = null;
  let btnChild = null;
  const timers = [];

  const doc = {
    head, body, documentElement: root,
    createElement: (t) => new El(t),
    getElementById: (id) => findById(root, id),
    querySelectorAll: () => walk(root),
    addEventListener() {}, removeEventListener() {},
    elementFromPoint: (x, y) => {
      efpCalls++;
      if (btnRef && btnRef.style.getPropertyValue("pointer-events") !== "none") {
        const r = btnRef.getBoundingClientRect();
        if (x >= r.left && x <= r.right && y >= r.top && y <= r.bottom) {
          return occluded ? occluder : (btnChild || btnRef);
        }
      }
      return spacer;
    },
  };
  const win = {
    innerWidth: 1600, innerHeight: 900,
    __lumenThemeApplied: "CustomTheme",
    addEventListener() {}, removeEventListener() {},
    Millennium: { callServerMethod: () => Promise.resolve("{}") },
  };
  const ctx = {
    window: win, document: doc,
    location: { hostname: "steamloopback.host" },
    console: { log() {}, warn() {}, error() {} },
    setTimeout(fn, delay) { const job = { fn, delay, cleared: false }; timers.push(job); return job; },
    clearTimeout(job) { if (job) job.cleared = true; },
    Date, Promise, Array, Set, Number, Math, String, RegExp, Object, JSON,
    getComputedStyle: () => ({
      display: "flex", visibility: "visible", opacity: "1",
      backgroundColor: "rgb(20, 20, 20)", color: "rgb(220, 220, 220)",
      getPropertyValue: () => "",
    }),
    MutationObserver: class { observe() {} disconnect() {} },
    ResizeObserver: class { observe() {} disconnect() {} },
  };
  vm.createContext(ctx);
  vm.runInContext(SOURCE, ctx, { filename: "lumen_menu.js" });

  btnRef = findById(root, "lumen-moon-btn");
  if (!btnRef) throw new Error("fallback button not created");
  btnChild = new El("svg");
  btnRef.appendChild(btnChild);

  // 1. Healthy watchdog tick: fast-path hits btnChild (descendant of btn),
  //    executes at most 1 elementFromPoint and 0 header control layout scans.
  const efpBeforeHealthy = efpCalls;
  const readsBeforeHealthy = controlRectReads;
  const tick1 = timers.find((t) => !t.cleared && t.delay === 2000);
  if (!tick1) throw new Error("watchdog timer not scheduled");
  tick1.cleared = true;
  tick1.fn();
  if (efpCalls - efpBeforeHealthy !== 1) {
    throw new Error("healthy watchdog should run exactly 1 center elementFromPoint, got " + (efpCalls - efpBeforeHealthy));
  }
  if (controlRectReads !== readsBeforeHealthy) {
    throw new Error("healthy watchdog must skip collectHeaderControls, got " + (controlRectReads - readsBeforeHealthy) + " reads");
  }

  // 2. Occluded button: center hit-test returns occluder -> watchdog must drop
  //    out of fast-path and run full recovery (re-probing / re-creating button).
  occluded = true;
  const readsBeforeOccluded = controlRectReads;
  const tick2 = timers.find((t) => !t.cleared && t.delay === 2000);
  if (!tick2) throw new Error("second watchdog timer not scheduled");
  tick2.cleared = true;
  tick2.fn();
  const recoveredBtn = findById(root, "lumen-moon-btn");
  if (!recoveredBtn || controlRectReads <= readsBeforeOccluded) {
    throw new Error("occluded button did not trigger full watchdog recovery");
  }

  // 3. Detached button: watchdog immediately re-anchors it.
  occluded = false;
  recoveredBtn.remove();
  btnRef = null;
  const tick3 = timers.find((t) => !t.cleared && t.delay === 2000);
  if (!tick3) throw new Error("third watchdog timer not scheduled");
  tick3.cleared = true;
  tick3.fn();
  if (!findById(root, "lumen-moon-btn")) {
    throw new Error("detached button was not recovered by watchdog");
  }
}
runWatchdogFastPathTest();
console.log("ok   [fix2 watchdog fast-path]: skips full scan when healthy, recovers on occlusion/detachment");

// Regression: Pass 1b fallback scan must not mutate btn.style on every step
// (avoids N synchronous Blink RecalcStyle + Layout loops), and an open Steam
// modal (.FullModalOverlay / .ModalPosition) must not trigger watchdog rebuilds.
function runFallbackNoLayoutThrashAndModalTest() {
  const { root, head, body, menubar, spacer } = buildShell(["Steam", "View", "Friends", "Games", "Help"]);
  const titlebar = menubar.parentElement;
  titlebar.getBoundingClientRect = () => ({ x: 0, y: 0, left: 0, top: 0, right: 1600, bottom: 46, width: 1600, height: 46 });
  menubar.getBoundingClientRect = () => ({ x: 10, y: 8, left: 10, top: 8, right: 260, bottom: 32, width: 250, height: 24 });
  spacer.getBoundingClientRect = () => ({ x: 0, y: 0, left: 0, top: 0, right: 1600, bottom: 46, width: 1600, height: 46 });

  const customHeaderCover = new El("div");
  const modalOverlay = new El("div");
  modalOverlay.classList.add("FullModalOverlay");
  const modalInner = new El("div");
  modalInner.classList.add("ModalPosition");
  modalOverlay.appendChild(modalInner);

  let modalOpen = false;
  let styleWritesDuringScan = 0;
  let efpCallsDuringScan = 0;
  let trackingBtn = null;
  const timers = [];

  const doc = {
    head, body, documentElement: root,
    createElement: (t) => {
      const el = new El(t);
      const origSet = el.style.setProperty.bind(el.style);
      el.style.setProperty = (p, v, pr) => {
        if (el.id === "lumen-moon-btn" || el === trackingBtn) styleWritesDuringScan++;
        return origSet(p, v, pr);
      };
      return el;
    },
    getElementById: (id) => findById(root, id),
    querySelectorAll: () => walk(root),
    addEventListener() {}, removeEventListener() {},
    elementFromPoint: (x, y) => {
      efpCallsDuringScan++;
      if (modalOpen) return modalInner;
      // Cover the entire header bar so Pass 1 + Pass 1b exhaust all ~120+ steps.
      return customHeaderCover;
    },
  };
  const win = {
    innerWidth: 1600, innerHeight: 900,
    __lumenThemeApplied: "Adwaita-for-Steam",
    addEventListener() {}, removeEventListener() {},
    Millennium: { callServerMethod: () => Promise.resolve("{}") },
  };
  const ctx = {
    window: win, document: doc,
    location: { hostname: "steamloopback.host" },
    console: { log() {}, warn() {}, error() {} },
    setTimeout(fn, delay) { const job = { fn, delay, cleared: false }; timers.push(job); return job; },
    clearTimeout(job) { if (job) job.cleared = true; },
    Date, Promise, Array, Set, Number, Math, String, RegExp, Object, JSON,
    getComputedStyle: () => ({
      display: "flex", visibility: "visible", opacity: "1",
      backgroundColor: "rgb(20, 20, 20)", color: "rgb(220, 220, 220)",
      getPropertyValue: () => "",
    }),
    MutationObserver: class { observe() {} disconnect() {} },
    ResizeObserver: class { observe() {} disconnect() {} },
  };
  vm.createContext(ctx);
  vm.runInContext(SOURCE, ctx, { filename: "lumen_menu.js" });

  trackingBtn = findById(root, "lumen-moon-btn");
  if (!trackingBtn) throw new Error("fallback button not created");
  // Even after a full Pass 1 + Pass 1b scan across 1600px (~190 steps), style
  // writes must be O(1) (pointer-events toggle + single final placement), NOT O(N).
  if (styleWritesDuringScan > 12) {
    throw new Error("Pass 1b scan thrashed btn.style (" + styleWritesDuringScan + " writes across " + efpCallsDuringScan + " probes)");
  }

  // Now open a Steam modal over the header and run the 2s watchdog tick.
  modalOpen = true;
  const btnBefore = trackingBtn;
  const writesBeforeModalTick = styleWritesDuringScan;
  const efpBeforeModalTick = efpCallsDuringScan;
  const tick = timers.find((t) => !t.cleared && t.delay === 2000);
  if (!tick) throw new Error("watchdog timer not scheduled");
  tick.cleared = true;
  tick.fn();
  if (findById(root, "lumen-moon-btn") !== btnBefore) {
    throw new Error("watchdog destroyed/recreated button while Steam modal was open");
  }
  if (styleWritesDuringScan !== writesBeforeModalTick) {
    throw new Error("watchdog mutated btn.style while Steam modal was open (" + (styleWritesDuringScan - writesBeforeModalTick) + " writes)");
  }
  if (efpCallsDuringScan - efpBeforeModalTick !== 1) {
    throw new Error("watchdog should stop after 1 modal hit-test, got " + (efpCallsDuringScan - efpBeforeModalTick));
  }
}
runFallbackNoLayoutThrashAndModalTest();
console.log("ok   [fix3 no-thrash/modal]: Pass 1b stays O(1) style writes & modals never trigger rebuilds");

console.log("\nall ok");
