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
    this.listeners = {};
    this.attributes = {};
    this.id = "";
    this.title = "";
    this.type = "";
    this.value = "";
    this.checked = false;
    this.disabled = false;
  }
  appendChild(child) { child.parentNode = this; this.childNodes.push(child); return child; }
  remove() {
    if (!this.parentNode) return;
    const index = this.parentNode.childNodes.indexOf(this);
    if (index !== -1) this.parentNode.childNodes.splice(index, 1);
    this.parentNode = null;
  }
  set textContent(value) { this.childNodes = []; this._text = String(value == null ? "" : value); }
  get textContent() {
    return (this._text || "") + this.childNodes.map((child) => child.textContent).join("");
  }
  set innerHTML(value) { this._html = String(value || ""); }
  get innerHTML() { return this._html || ""; }
  addEventListener(type, handler) { (this.listeners[type] = this.listeners[type] || []).push(handler); }
  setAttribute(name, value) { this.attributes[name] = String(value); }
  getAttribute(name) { return this.attributes[name]; }
  focus() {}
  click() {
    (this.listeners.click || []).forEach((handler) => handler({
      target: this, stopPropagation() {}, preventDefault() {},
    }));
  }
  get classList() {
    const self = this;
    const classes = () => new Set(self.className.split(/\s+/).filter(Boolean));
    return {
      add(...names) { const c = classes(); names.forEach((n) => c.add(n)); self.className = [...c].join(" "); },
      remove(...names) { const c = classes(); names.forEach((n) => c.delete(n)); self.className = [...c].join(" "); },
      toggle(name, on) { if (on) this.add(name); else this.remove(name); },
      contains(name) { return classes().has(name); },
    };
  }
}

function walk(node, output = []) {
  for (const child of node.childNodes) { output.push(child); walk(child, output); }
  return output;
}
const byClass = (node, name) =>
  walk(node).filter((el) => el.className.split(/\s+/).includes(name));
const byId = (node, id) => [node].concat(walk(node)).find((el) => el.id === id) || null;
const tick = () => new Promise((resolve) => setImmediate(resolve));

function runSuite(options = {}) {
  const ryuuFrag = fs.readFileSync(path.join(__dirname, "..", "lua", "menu", "09-ryuu-account.js"), "utf8");
  const ltFrag = fs.readFileSync(path.join(__dirname, "..", "lua", "menu", "09-luatools-account.js"), "utf8");
  const overlayFrag = fs.readFileSync(path.join(__dirname, "..", "lua", "menu", "09-overlay.js"), "utf8");

  const root = new El("html");
  const body = new El("body");
  root.appendChild(body);
  const calls = [];
  const window = { __lumenCloud: false, __lumenNoPlugin: false };
  const document = {
    body, documentElement: root,
    createElement: (tag) => new El(tag),
    getElementById: (id) => byId(root, id),
    addEventListener() {},
    removeEventListener() {},
  };
  const strings = { reset: "Reset", restart: "Restart", about: { tab: "About", title: "About" } };
  const lang = options.lang || "en";
  const source = [
    "(function(){",
    "var OVERLAY_ID='lumen-settings-overlay';",
    "var I18N={en:" + JSON.stringify(strings) + ",'pt-BR':" + JSON.stringify(strings) + "};",
    "var MOON_SVG='', GU_SVG='', CLOUD_SVG='', ABOUT_SVG='', THEMES_SVG='';",
    "var _guClearBtnRef=null;",
    "function pickLang(){return " + JSON.stringify(lang) + ";}",
    "function injectStyles(){}",
    "function applyAdaptivePalette(){}",
    "function themeStrings(){return {tab:'Themes',title:'Themes'};}",
    "function renderThemes(b){b.textContent='THEMES';}",
    "function requestClose(){}",
    "function closeOverlay(){}",
    "function log(){}",
    "function guStrings(){return {tab:'Game Updates',title:'Game Updates',experimental:'x',experimentalHint:'',clearManifests:'Clear',clearHint:'',clearConfirm:'C',clearFail:'F'};}",
    "function cloudStrings(){return {tab:'Cloud',title:'Cloud'};}",
    "function renderConfig(b){b.textContent='CONFIG';}",
    "function renderGameUpdates(b){return Promise.resolve();}",
    "function reloadGameUpdates(b){return Promise.resolve();}",
    "function revalidateGameUpdates(){}",
    "function guSetTabActive(){}",
    "function renderCloud(b){return Promise.resolve();}",
    "function renderAbout(b){return Promise.resolve();}",
    "function showConfirm(){}",
    "function call(fn,args){return window.__call(fn,args||{});}",
    ryuuFrag,
    ltFrag,
    overlayFrag,
    "window.__ryuuBuildConnectedAccount = ryuuBuildConnectedAccount;",
    "})();",
  ].join("\n");

  const ltStatus = options.ltStatus || { success: true, configured: false };
  let ryuuStatus = options.ryuuStatus || { success: true, configured: false };

  window.__call = (name, args) => {
    calls.push({ name, args });
    if (name === "GetLuaToolsAuthStatus") return Promise.resolve(JSON.stringify(ltStatus));
    if (name === "GetRyuuAuthStatus") return Promise.resolve(JSON.stringify(ryuuStatus));
    if (name === "LoginRyuuWithCode") {
      ryuuStatus = {
        success: true,
        configured: true,
        account: { displayName: "RyuuUser", avatarUrl: "", hasDailyLimit: true },
        quota: { dailyUsage: 2, dailyLimit: 50, downloadsRemaining: 48 },
      };
      return Promise.resolve(JSON.stringify(ryuuStatus));
    }
    if (name === "LogoutRyuu") {
      ryuuStatus = { success: true, configured: false };
      return Promise.resolve(JSON.stringify(ryuuStatus));
    }
    return Promise.resolve(JSON.stringify({ success: true, schema: [], values: {} }));
  };

  vm.runInNewContext(source, {
    window, document, Promise, JSON, Error, Date, Number, String, Math, Array, Object,
    localStorage: { getItem: () => null, setItem() {} },
    sessionStorage: { getItem: () => null, removeItem() {} },
    setTimeout: () => 0,
    clearTimeout() {},
  }, { filename: "accounts-bundle.js" });

  return { root, calls, window };
}

async function main() {
  // 1. Connected Ryuu card: free quota vs paid (unlimited) + pt-BR
  {
    const { window } = runSuite({ lang: "en" });
    let loggedOut = 0;
    const freeView = window.__ryuuBuildConnectedAccount({
      account: { displayName: "FreePlayer", avatarUrl: "", hasDailyLimit: true },
      quota: { dailyUsage: 5, dailyLimit: 50, downloadsRemaining: 45 },
    }, { onLogout: () => { loggedOut += 1; } });
    assert.match(freeView.node.textContent, /FreePlayer/);
    assert.match(freeView.node.textContent, /Connected/);
    assert.match(freeView.node.textContent, /45 of 50 downloads left today/);
    assert.match(freeView.node.textContent, /Sign out of Ryuu/);
    freeView.logout.click();
    assert.strictEqual(loggedOut, 1);

    const paidView = window.__ryuuBuildConnectedAccount({
      account: { displayName: "ProPlayer", avatarUrl: "", hasDailyLimit: false },
    }, { onLogout() {} });
    assert.match(paidView.node.textContent, /ProPlayer/);
    assert.doesNotMatch(paidView.node.textContent, /50 downloads/);
  }

  // 2. PT-BR connected card
  {
    const { window } = runSuite({ lang: "pt-BR" });
    const ptView = window.__ryuuBuildConnectedAccount({
      account: { displayName: "Jogador", avatarUrl: "", hasDailyLimit: true },
      quota: { dailyUsage: 50, dailyLimit: 50, downloadsRemaining: 0 },
    }, { onLogout() {} });
    assert.match(ptView.node.textContent, /Conectado/);
    assert.match(ptView.node.textContent, /Limite diário atingido \(50\/50\)/);
    assert.match(ptView.node.textContent, /Sair do Ryuu/);
  }

  // 3. Unified Accounts sidebar entry & switcher + Auth Code sign-in
  {
    const { root, calls, window } = runSuite({
      lang: "en",
      ltStatus: { success: true, configured: true, account: { displayName: "SWay", avatarUrl: "" } },
      ryuuStatus: { success: true, configured: false },
    });
    window.__lumenOpenOverlay();
    for (let i = 0; i < 6; i++) await tick();

    const entry = byClass(root, "lumen-account-entry")[0];
    assert.ok(entry.classList.contains("connected"), "sidebar entry reflects connected state");
    assert.match(entry.textContent, /SWay/);
    assert.match(entry.textContent, /Connected/);
    assert.doesNotMatch(entry.textContent, /Connected ·/, "sidebar status says Connected without provider suffix");

    // Open Accounts directly on Ryuu via deep link
    window.__lumenOpenRyuuAccount();
    for (let i = 0; i < 6; i++) await tick();

    const tabs = byClass(root, "lumen-accounts-tab");
    assert.strictEqual(tabs.length, 2, "unified Accounts view exposes lua.tools and Ryuu tabs");
    const ryuuTab = tabs.find((t) => t.getAttribute("data-provider") === "ryuu");
    assert.ok(ryuuTab && ryuuTab.classList.contains("active"), "Ryuu tab is active after deep link");

    // Ryuu brand mark uses the frameless Syne R SVG (no enclosing <rect>)
    const ryuuMarks = byClass(root, "lumen-ryuu-mark");
    assert.ok(ryuuMarks.length >= 2, "Ryuu mark is rendered in switcher and header");
    for (const mark of ryuuMarks) {
      assert.ok(mark.innerHTML.includes("<path "), "Ryuu mark renders the glyph path");
      assert.ok(!mark.innerHTML.includes("<rect"), "Ryuu mark has no enclosing frame");
    }

    // Intro paragraphs are omitted from signed-out login panels
    assert.strictEqual(byClass(root, "lumen-account-intro").length, 0,
      "signed-out login panels omit the introductory paragraph");

    const codeInput = byClass(root, "lumen-ryuu-code-input")[0];
    assert.ok(codeInput, "Ryuu auth code input is rendered");
    codeInput.value = "  MyMixedCaseAuthCode_99 ";
    (codeInput.listeners.input || []).forEach((fn) => fn());
    assert.strictEqual(codeInput.value, "MyMixedCaseAuthCode_99", "auth code strips whitespace and preserves case");

    const codeSection = walk(root).find((el) => el.getAttribute && el.getAttribute("data-method") === "code"
      && walk(el).includes(codeInput));
    const submitBtn = walk(codeSection).find((el) => el.tagName === "BUTTON");
    submitBtn.click();
    for (let i = 0; i < 8; i++) await tick();

    assert.ok(calls.some((c) => c.name === "LoginRyuuWithCode" && c.args.code === "MyMixedCaseAuthCode_99"),
      "submitting Ryuu code invokes LoginRyuuWithCode with exact code");
    assert.ok(ryuuTab.classList.contains("connected"), "Ryuu tab dot turns connected after login");
    assert.match(entry.textContent, /SWay/, "sidebar keeps account display name");
    assert.match(entry.textContent, /Connected/, "sidebar stays clean Connected when linked");
  }

  // 4. Signed-out sidebar keeps original lua.tools copy
  {
    const { root, window } = runSuite({
      lang: "en",
      ltStatus: { success: true, configured: false },
      ryuuStatus: { success: true, configured: false },
    });
    window.__lumenOpenOverlay();
    for (let i = 0; i < 6; i++) await tick();

    const entry = byClass(root, "lumen-account-entry")[0];
    assert.ok(!entry.classList.contains("connected"), "signed-out sidebar is not marked connected");
    assert.match(entry.textContent, /Sign in to lua\.tools/);
    assert.match(entry.textContent, /Unlock Fixes and Luie/);
    assert.doesNotMatch(entry.textContent, /lua\.tools & Ryuu/);
  }

  console.log("ok   Ryuu account UI, quota states, and unified Accounts switcher work cleanly");
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
