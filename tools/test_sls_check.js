// test_sls_check.js — "slsteam-moon is not loaded" persistent red menubar pill,
// diagnostic modal (Close + Diagnose + GitHub Issues link), and partial
// slsteam-moon settings lock (all slsteam-moon options greyed out except Plugin).
// Run: node tools/test_sls_check.js
"use strict";
const fs = require("fs");
const path = require("path");
const vm = require("vm");

const MENU_DIR = path.join(__dirname, "..", "lua", "menu");
const PARTS = [
  "01-core.js", "02-i18n.js", "03-styles.js", "04-overlay-helpers.js",
  "05-config-tab.js", "06-updates-helpers.js", "07-updates-tab.js",
  "08-about-tab.js", "09-ryuu-account.js", "09-luatools-account.js",
  "09-overlay.js", "10-auto-fix-status.js", "10-fixes-menu.js", "12-cloud-tab.js",
  "13-sls-check.js", "14-themes-tab.js", "11-menubar.js",
];
const SOURCE = PARTS.map((p) => fs.readFileSync(path.join(MENU_DIR, p), "utf8")).join("\n");

// ── minimal DOM ──────────────────────────────────────────────────────────────
class TextNode { constructor(t) { this.data = t == null ? "" : String(t); } }
class El {
  constructor(tag) {
    this.tagName = (tag || "div").toUpperCase();
    this.childNodes = [];
    this.parentElement = null;
    this.id = ""; this.title = ""; this._class = ""; this._html = "";
    this.disabled = false;
    this.style = {
      removeProperty(name) { delete this[name]; },
      setProperty(name, value) { this[name] = value; },
    };
    this.attributes = {};
    this._listeners = {};
    const self = this;
    this.classList = {
      add(c) {
        const set = self._classSet();
        if (set.indexOf(c) === -1) self._setClasses(set.concat(c));
      },
      remove(c) { self._setClasses(self._classSet().filter((x) => x !== c)); },
      toggle(c, on) {
        if (on === undefined) on = !this.contains(c);
        if (on) this.add(c); else this.remove(c);
      },
      contains(c) { return self._classSet().indexOf(c) !== -1; },
    };
  }
  _classSet() { return this._class ? this._class.split(/\s+/).filter(Boolean) : []; }
  _setClasses(a) { this._class = a.join(" "); }
  set className(v) { this._class = v || ""; }
  get className() { return this._class; }
  get children() { return this.childNodes.filter((n) => n instanceof El); }
  get parentNode() { return this.parentElement; }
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
  set innerHTML(v) { this._html = String(v || ""); }
  get innerHTML() { return this._html; }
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
  removeAttribute(name) { delete this.attributes[name]; }
  click() {
    const evt = { target: this, stopPropagation() {}, preventDefault() {} };
    let node = this;
    while (node) {
      (node._listeners["click"] || []).forEach((fn) => fn(evt));
      node = node.parentElement;
    }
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
function byClass(node, cls) {
  return walk(node).filter((e) => e.classList.contains(cls));
}

function buildShell() {
  const root = new El("div");
  const head = new El("div"); root.appendChild(head);
  const body = new El("div"); root.appendChild(body);
  const menubar = new El("div"); body.appendChild(menubar);
  ["Steam", "View", "Friends", "Games", "Help"].forEach((label, idx) => {
    const wrap = new El("div");
    if (idx === 0) {
      const inner = new El("div"); inner.appendChild(new El("div")); inner.appendText(label);
      wrap.appendChild(inner);
    } else {
      const leaf = new El("div"); leaf.textContent = label; wrap.appendChild(leaf);
    }
    menubar.appendChild(wrap);
  });
  return { root, head, body };
}

const flush = () => new Promise((r) => setImmediate(r));

function run(loaded, opts) {
  opts = opts || {};
  const { root, head, body } = buildShell();
  const calls = [];
  const callArgs = [];
  const win = {};
  win.Millennium = {
    callServerMethod(plugin, fn, args) {
      calls.push(fn);
      callArgs.push({ fn, args });
      if (fn === "GetSlsLoaded") return Promise.resolve(JSON.stringify({ success: true, loaded }));
      if (fn === "RunSlsDiagnose") return Promise.resolve(JSON.stringify(opts.diagnoseResult || { success: true, terminal: "konsole" }));
      if (fn === "GetSlsConfig") {
        return Promise.resolve(JSON.stringify({
          success: true,
          slsLoaded: loaded,
          schema: [
            { key: "AutoUpdateApps", type: "bool", default: false, label: "Auto-update apps" },
            { key: "LogLevel", type: "int", default: 2, label: "Log level" },
          ],
          values: { AutoUpdateApps: false, LogLevel: 2 },
        }));
      }
      if (fn === "LumenGetPluginPrefs") {
        return Promise.resolve(JSON.stringify({ success: true, prefs: { fixes_menu_enabled: true } }));
      }
      if (fn === "GetSettingsConfig") {
        return Promise.resolve(JSON.stringify({ success: true, values: { general: { hubcapApiKey: "" } } }));
      }
      if (fn === "__lumenSlsWarn" || fn === "__lumenOpen" || fn === "__lumenClose" || fn === "__lumenOpenExternalUrl") {
        return Promise.resolve('{"ok":true}');
      }
      return Promise.resolve(JSON.stringify({ success: true }));
    },
  };
  const ctx = {
    window: win,
    document: {
      head, body, documentElement: root,
      querySelectorAll: () => walk(root),
      getElementById: (id) => findById(root, id),
      createElement: (t) => new El(t),
      addEventListener() {}, removeEventListener() {},
    },
    location: { hostname: "steamloopback.host" },
    navigator: { language: opts.lang || "en" },
    console: { log() {} },
    setTimeout: () => 0,
    clearTimeout: () => {},
    localStorage: { getItem: () => null, setItem() {} },
    sessionStorage: { getItem: () => null, removeItem() {} },
    MutationObserver: class { observe() {} disconnect() {} },
    Promise,
    JSON,
    Error,
    Number,
    String,
    Math,
    Array,
    Object,
  };
  vm.createContext(ctx);
  vm.runInContext(SOURCE, ctx, { filename: "lumen_menu.js" });
  return { root, calls, callArgs, win };
}

let failures = 0;
function check(name, cond) {
  if (cond) console.log("ok   " + name);
  else { console.error("FAIL " + name); failures++; }
}

(async () => {
  // ── un-injected session (loaded=false) -> persistent red pill, no boot popup ─
  {
    const { root, calls, win } = run(false);
    check("queried GetSlsLoaded on anchor", calls.indexOf("GetSlsLoaded") !== -1);
    await flush();
    const btn = findById(root, "lumen-moon-btn");
    check("menubar button turns red and stays expanded",
      btn && btn.classList.contains("lumen-sls-missing")
        && btn.classList.contains("lumen-auto-fix-active"));
    check("red pill shows warning triangle icon and not-loaded message",
      btn && byClass(btn, "lumen-sls-pill-warn").length === 1
        && byClass(btn, "lumen-sls-pill-warn")[0].innerHTML.includes("<svg")
        && btn.textContent.includes("slsteam-moon is not loaded"));
    check("does NOT open modal automatically on boot",
      calls.indexOf("__lumenSlsWarn") === -1
        && byClass(root, "lumen-modal-back").length === 0);

    // First click on the red pill opens Lumen Settings + broadcasts the modal.
    btn.click();
    await flush();
    check("clicking red pill opens settings and triggers warning modal",
      calls.indexOf("__lumenOpen") !== -1 && calls.indexOf("__lumenSlsWarn") !== -1);
    check("exposes __lumenShowSlsWarn for the injector to fire", typeof win.__lumenShowSlsWarn === "function");
  }

  // ── diagnostic modal content + Diagnose & Close buttons + GitHub Issues link ─
  {
    const { root, calls, callArgs, win } = run(false);
    await flush();
    win.__lumenShowSlsWarn();
    const modal = findById(root, "lumen-sls-warn");
    check("modal renders with slsteam-moon is not loaded title",
      modal && byClass(modal, "mt")[0].textContent.includes("slsteam-moon is not loaded"));
    check("modal mentions Purchase and wrapper shortcut path",
      modal && modal.textContent.includes("Purchase")
        && modal.textContent.includes("~/.local/share/SLSsteam/path/steam"));
    check("modal omits legacy autofix copy",
      modal && !/auto-?fix/i.test(modal.textContent));

    const issueLink = byClass(modal, "lumen-sls-issue-link")[0];
    check("modal includes clickable GitHub Issues link",
      issueLink && issueLink.href === "https://github.com/swwayps/luatools-moon/issues");
    issueLink.click();
    await flush();
    check("clicking Issues link opens GitHub Issues externally",
      callArgs.some((c) => c.fn === "__lumenOpenExternalUrl"
        && c.args && c.args.url === "https://github.com/swwayps/luatools-moon/issues"));

    const btns = byClass(modal, "lumen-mbtn");
    check("modal has two buttons (Close + Diagnose)", btns.length === 2);
    win.__lumenShowSlsWarn();
    check("re-broadcast does not stack modals", byClass(root, "lumen-modal-back").length === 1);

    const closeBtn = btns.find((b) => !b.classList.contains("primary"));
    const diagBtn = btns.find((b) => b.classList.contains("primary"));
    check("Close is the secondary button", closeBtn && closeBtn.textContent === "Close");
    check("Diagnose is the primary button", diagBtn && diagBtn.textContent === "Diagnose");

    diagBtn.click();
    await flush();
    check("clicking Diagnose called RunSlsDiagnose", calls.indexOf("RunSlsDiagnose") !== -1);
    await flush();
    const acks = byClass(root, "mt");
    check("shows the 'Running diagnostics' acknowledgement",
      acks.some((t) => /running diagnostics/i.test(t.textContent)));
  }

  // ── pt-BR copy uses Comprar and Fechar ───────────────────────────────────────
  {
    const { root, win } = run(false, { lang: "pt-BR" });
    await flush();
    const btn = findById(root, "lumen-moon-btn");
    check("pt-BR red pill says slsteam-moon não está carregado",
      btn && btn.textContent.includes("slsteam-moon não está carregado"));
    win.__lumenShowSlsWarn();
    const modal = findById(root, "lumen-sls-warn");
    check("pt-BR modal mentions Comprar and has Fechar + Diagnose",
      modal && modal.textContent.includes("Comprar")
        && byClass(modal, "lumen-mbtn").some((b) => b.textContent === "Fechar")
        && byClass(modal, "lumen-mbtn").some((b) => b.textContent === "Diagnose"));
  }

  // ── Close dismisses without running Diagnose ─────────────────────────────────
  {
    const { root, calls, win } = run(false);
    await flush();
    win.__lumenShowSlsWarn();
    const btns = byClass(root, "lumen-mbtn");
    const closeBtn = btns.find((b) => !b.classList.contains("primary"));
    closeBtn.click();
    await flush();
    check("Close removes the modal", byClass(root, "lumen-modal-back").length === 0);
    check("Close never runs Diagnose", calls.indexOf("RunSlsDiagnose") === -1);
  }

  // ── slsteam-moon tab locks only slsteam-moon options (Plugin stays enabled) ─
  {
    const { root, win } = run(false);
    await flush();
    win.__lumenOpenOverlay();
    await flush(); await flush(); await flush();
    const lockedSection = byClass(root, "lumen-sls-config-section")[0];
    check("slsteam-moon config section is marked locked/greyed out",
      lockedSection && lockedSection.classList.contains("lumen-sls-locked")
        && byClass(root, "lumen-sls-locked-banner").length === 1);
    const lockedInputs = walk(lockedSection).filter((el) => el.tagName === "INPUT" || el.tagName === "SELECT");
    check("all slsteam-moon inputs are disabled when not loaded",
      lockedInputs.length === 2 && lockedInputs.every((el) => el.disabled === true));
    const resetBtn = byClass(root, "reset").find((el) => /reset/i.test(el.textContent));
    check("Reset to defaults header button is disabled when not loaded",
      resetBtn && resetBtn.classList.contains("disabled"));

    const overlay = findById(root, "lumen-settings-overlay");
    const hubcapRow = byClass(overlay, "lumen-hubcap-row")[0];
    const pluginInputs = walk(overlay).filter((el) => el.tagName === "INPUT" && !lockedSection.contains(el));
    check("Plugin section remains outside locked container and enabled",
      hubcapRow && !lockedSection.contains(hubcapRow)
        && pluginInputs.length >= 1 && pluginInputs.every((el) => el.disabled !== true));
  }

  // ── injected session (loaded=true) -> no red pill, no lock, no modal ────────
  {
    const { root, calls, win } = run(true);
    await flush();
    const btn = findById(root, "lumen-moon-btn");
    check("no red pill when slsteam-moon is loaded",
      btn && !btn.classList.contains("lumen-sls-missing"));
    check("no modal when slsteam-moon is loaded", byClass(root, "lumen-modal-back").length === 0);
    check("still queried the backend", calls.indexOf("GetSlsLoaded") !== -1);
    check("never called RunSlsDiagnose", calls.indexOf("RunSlsDiagnose") === -1);

    win.__lumenOpenOverlay();
    await flush(); await flush(); await flush();
    const section = byClass(root, "lumen-sls-config-section")[0];
    check("slsteam-moon config section stays unlocked when loaded",
      section && !section.classList.contains("lumen-sls-locked")
        && byClass(root, "lumen-sls-locked-banner").length === 0);
  }

  if (failures) { console.error("\n" + failures + " check(s) failed"); process.exit(1); }
  console.log("\nall ok");
})();
