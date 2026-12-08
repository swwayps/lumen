// Behavioral tests verifying uncached loading states (no false initial UI
// states) and warm-cache instant rendering across Config, Cloud, Account, and
// Fixes tabs. Run: node tools/test_loading_states_ui.js
"use strict";

const assert = require("assert");
const fs = require("fs");
const path = require("path");
const vm = require("vm");

class El {
  constructor(tag) {
    this.tagName = String(tag || "div").toUpperCase();
    this.childNodes = [];
    this.parentNode = null;
    this.className = "";
    this.style = {};
    this.attributes = {};
    this.listeners = {};
    this.checked = false;
    this.disabled = false;
    this.value = "";
    this.type = "";
  }
  appendChild(child) { child.parentNode = this; this.childNodes.push(child); return child; }
  remove() {
    if (!this.parentNode) return;
    const i = this.parentNode.childNodes.indexOf(this);
    if (i !== -1) this.parentNode.childNodes.splice(i, 1);
    this.parentNode = null;
  }
  set textContent(v) { this.childNodes = []; this._text = String(v == null ? "" : v); }
  get textContent() { return (this._text || "") + this.childNodes.map((c) => c.textContent).join(""); }
  set innerHTML(v) { this._html = String(v || ""); }
  setAttribute(n, v) { this.attributes[n] = String(v); }
  getAttribute(n) { return this.attributes[n]; }
  addEventListener(type, fn) { (this.listeners[type] = this.listeners[type] || []).push(fn); }
  get classList() {
    const self = this;
    const set = () => new Set(self.className.split(/\s+/).filter(Boolean));
    return {
      add(...ns) { const s = set(); ns.forEach((n) => s.add(n)); self.className = [...s].join(" "); },
      remove(...ns) { const s = set(); ns.forEach((n) => s.delete(n)); self.className = [...s].join(" "); },
      toggle(n, on) { if (on) this.add(n); else this.remove(n); },
      contains(n) { return set().has(n); },
    };
  }
}

function walk(node, out = []) {
  for (const child of node.childNodes) { out.push(child); walk(child, out); }
  return out;
}
const byClass = (node, cls) => walk(node).filter((e) => e.className.split(/\s+/).includes(cls));
const byTag = (node, tag) => walk(node).filter((e) => e.tagName === tag.toUpperCase());
const tick = () => new Promise((r) => setImmediate(r));

async function testConfigPluginToggle() {
  const src = fs.readFileSync(path.join(__dirname, "..", "lua", "menu", "05-config-tab.js"), "utf8");
  let resolvePrefs = null;
  const win = {
    __call(fn) {
      if (fn === "LumenGetPluginPrefs") {
        return new Promise((resolve) => { resolvePrefs = resolve; });
      }
      return Promise.resolve(JSON.stringify({ success: true }));
    },
  };
  const doc = { createElement: (t) => new El(t), getElementById: () => null };
  const bundle = [
    "(function(){",
    "var I18N = { en: { note: 'note', keys: {}, plugin: { title: 'Plugin', fixesLabel: 'Fixes menu', fixesDesc: 'desc' } } };",
    "function pickLang(){ return 'en'; }",
    "function log(){}",
    "function showConfirm(){}",
    "function call(fn,args){ return window.__call(fn,args||{}); }",
    src,
    "window.__cfg = { renderConfig: renderConfig };",
    "})();",
  ].join("\n");
  vm.runInNewContext(bundle, { window: win, document: doc, Promise, JSON, Math, Number, String });

  // 1) Uncached: must render spinner placeholder, NOT a fake checked toggle!
  const body = new El("div");
  win.__cfg.renderConfig(body, { schema: [], values: {} });
  assert.strictEqual(byTag(body, "input").length, 0,
    "uncached plugin toggle must not render a fake checkbox before LumenGetPluginPrefs resolves");
  const ctrlLoading = byClass(body, "lumen-ctrl-loading");
  assert.strictEqual(ctrlLoading.length, 1,
    "uncached plugin toggle must render .lumen-ctrl-loading");
  assert.strictEqual(byClass(ctrlLoading[0], "lumen-spin").length, 1,
    "uncached plugin toggle must render spinner while loading");

  // Resolve with fixes_menu_enabled: false -> real unchecked toggle appears.
  resolvePrefs(JSON.stringify({ success: true, prefs: { fixes_menu_enabled: false } }));
  await tick(); await tick();
  const inputs = byTag(body, "input");
  assert.strictEqual(inputs.length, 1, "resolved plugin toggle must mount real checkbox");
  assert.strictEqual(inputs[0].checked, false, "resolved plugin toggle must reflect real stored value (false)");
  assert.strictEqual(byClass(body, "lumen-ctrl-loading").length, 0, "spinner must clear after resolution");

  // 2) Warm cache: re-rendering into a fresh panel renders the real toggle immediately!
  const body2 = new El("div");
  win.__cfg.renderConfig(body2, { schema: [], values: {} });
  const inputs2 = byTag(body2, "input");
  assert.strictEqual(inputs2.length, 1, "warm-cached plugin toggle must render immediately");
  assert.strictEqual(inputs2[0].checked, false, "warm-cached plugin toggle must preserve cached value");
  assert.strictEqual(byClass(body2, "lumen-ctrl-loading").length, 0, "warm-cached plugin toggle must not flash spinner");
}

async function testAccountAndFixesLoading() {
  const src = fs.readFileSync(path.join(__dirname, "..", "lua", "menu", "09-luatools-account.js"), "utf8");
  let resolveAuth = null;
  let resolveFixes = null;
  const win = {
    __call(fn) {
      if (fn === "GetLuaToolsAuthStatus") return new Promise((r) => { resolveAuth = r; });
      if (fn === "GetLuaToolsFixesCatalogue") return new Promise((r) => { resolveFixes = r; });
      return Promise.resolve(JSON.stringify({ success: true }));
    },
  };
  const doc = { createElement: (t) => new El(t), getElementById: () => null };
  const bundle = [
    "(function(){",
    "var OVERLAY_ID = 'lumen-settings-overlay';",
    "function pickLang(){ return 'en'; }",
    "function call(fn,args){ return window.__call(fn,args||{}); }",
    src,
    "window.__lt = { renderAccount: renderLuaToolsAccount, renderFixes: renderLuaToolsFixes };",
    "})();",
  ].join("\n");
  vm.runInNewContext(bundle, {
    window: win, document: doc, Promise, JSON, Math, Number, String, Array, Date, Intl,
    setTimeout: () => 0, clearTimeout() {},
  });

  // Account uncached -> animated loading state (never signed-out cards)
  const accPanel = new El("div");
  win.__lt.renderAccount(accPanel, {});
  assert.strictEqual(byClass(accPanel, "lumen-loading-state").length, 1,
    "uncached Account tab must show animated loading state");
  assert.strictEqual(byClass(accPanel, "lumen-spin").length, 1,
    "uncached Account tab must include spinner");
  assert.strictEqual(byClass(accPanel, "lumen-account-login-grid").length, 0,
    "uncached Account tab must not flash signed-out login cards");

  resolveAuth(JSON.stringify({
    success: true, configured: true, account: { displayName: "SWay", avatarUrl: "" },
  }));
  await tick(); await tick();
  assert.strictEqual(byClass(accPanel, "lumen-account-connected-view").length, 1,
    "Account tab must transition to connected view once resolved");

  // Account warm cache -> instant render with zero spinner
  const accPanel2 = new El("div");
  win.__lt.renderAccount(accPanel2, {});
  assert.strictEqual(byClass(accPanel2, "lumen-account-connected-view").length, 1,
    "warm-cached Account tab must render connected view immediately");
  assert.strictEqual(byClass(accPanel2, "lumen-spin").length, 0,
    "warm-cached Account tab must not flash spinner");

  // Fixes uncached -> animated loading state (never empty/login gate)
  const fxPanel = new El("div");
  win.__lt.renderFixes(fxPanel);
  assert.strictEqual(byClass(fxPanel, "lumen-loading-state").length, 1,
    "uncached Fixes tab must show animated loading state");
  assert.strictEqual(byClass(fxPanel, "lumen-fixes-login-gate").length, 0,
    "uncached Fixes tab must not flash login gate before RPC resolves");
  await tick();
  resolveFixes(JSON.stringify({ success: true, games: [{ appid: 400, name: "Portal", fixCount: 1, tags: [] }], tags: [] }));
  await tick(); await tick();
  assert.strictEqual(byClass(fxPanel, "lumen-fixes-game").length, 1,
    "Fixes tab must render catalogue once resolved");
}

async function testCloudLoading() {
  const src = fs.readFileSync(path.join(__dirname, "..", "lua", "menu", "12-cloud-tab.js"), "utf8");
  let resolveStatus = null;
  const win = {
    __call(fn) {
      if (fn === "LumenCloudStatus") return new Promise((r) => { resolveStatus = r; });
      return Promise.resolve(JSON.stringify({ success: true, apps: [], accounts: [] }));
    },
  };
  const doc = { createElement: (t) => new El(t) };
  const bundle = [
    "(function(){",
    "function cloudStrings(){ return { loading: 'Loading…', intro: 'intro', provider: 'Provider',",
    "  providerNone: 'None', providerFolder: 'Folder', providerGdrive: 'Drive', providerOnedrive: 'OneDrive',",
    "  providerR2: 'R2', providerS3: 'S3', providerLuaCloud: 'LuaCloud', localNote: 'local',",
    "  appsTitle: 'Games', appsSearch: 'Search', appsLoading: 'Loading games…', appsNone: 'None',",
    "  pendingTitle: 'Pending', cancelChanges: 'Cancel', saveRestart: 'Save', loadFail: 'Fail: ' }; }",
    "function call(fn,args){ return window.__call(fn,args||{}); }",
    src,
    "window.__cloud = { renderCloud: renderCloud };",
    "})();",
  ].join("\n");
  vm.runInNewContext(bundle, {
    window: win, document: doc, Promise, JSON, Math, Number, String, Array, Date,
    setTimeout: () => 0, clearTimeout() {},
  });

  const panel = new El("div");
  win.__cloud.renderCloud(panel);
  assert.strictEqual(byClass(panel, "lumen-loading-state").length, 1,
    "uncached Cloud tab must render animated loading state");
  assert.strictEqual(byClass(panel, "lumen-spin").length, 1,
    "uncached Cloud tab must render spinner");
  assert.strictEqual(byTag(panel, "select").length, 0,
    "uncached Cloud tab must not flash default provider select before status arrives");

  resolveStatus(JSON.stringify({ success: true, provider: "local", providers: {}, sync_activity: false }));
  await tick(); await tick();
  assert.ok(byTag(panel, "select").length >= 1,
    "Cloud tab must render provider controls once status resolves");
}

async function main() {
  await testConfigPluginToggle();
  await testAccountAndFixesLoading();
  await testCloudLoading();
  console.log("test_loading_states_ui: ok");
}

main().catch((err) => { console.error("FAIL:", err.message); process.exit(1); });
