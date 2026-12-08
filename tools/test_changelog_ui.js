// DOM-level contract for the post-update Steam-wide Changelog modal.
// Verifies strict DOM rendering (zero innerHTML / XSS-safe), Markdown subset
// parsing, adaptive palette + gamepad focus trap wiring, Escape/button dismiss
// with AckPendingChangelog, and maybeShowChangelog retry on loading:true.
// Run: node tools/test_changelog_ui.js
"use strict";

const fs = require("fs");
const path = require("path");
const vm = require("vm");

class TextNode {
  constructor(text) {
    this.nodeType = 3;
    this.textContent = String(text == null ? "" : text);
    this.parentNode = null;
  }
}

class El {
  constructor(tag) {
    this.tagName = String(tag || "div").toUpperCase();
    this.childNodes = [];
    this.parentNode = null;
    this.className = "";
    this.id = "";
    this.style = {};
    this.attributes = {};
    this.listeners = {};
    this._text = "";
  }
  set innerHTML(_v) {
    throw new Error("FAIL: changelog modal must NEVER use innerHTML");
  }
  appendChild(child) {
    child.parentNode = this;
    this.childNodes.push(child);
    return child;
  }
  remove() {
    if (!this.parentNode) return;
    const i = this.parentNode.childNodes.indexOf(this);
    if (i !== -1) this.parentNode.childNodes.splice(i, 1);
    this.parentNode = null;
  }
  set textContent(value) {
    this.childNodes = [];
    this._text = String(value == null ? "" : value);
  }
  get textContent() {
    return this._text + this.childNodes.map((c) => c.textContent).join("");
  }
  setAttribute(name, value) { this.attributes[name] = String(value); }
  getAttribute(name) { return this.attributes[name]; }
  addEventListener(type, fn) { (this.listeners[type] = this.listeners[type] || []).push(fn); }
  click() { (this.listeners.click || []).forEach((fn) => fn({ target: this, stopPropagation() {} })); }
}

function walk(node, out = []) {
  for (const child of node.childNodes || []) {
    out.push(child);
    if (child.childNodes) walk(child, out);
  }
  return out;
}
function byClass(node, name) {
  return walk(node).filter((el) => el.className && el.className.split(/\s+/).includes(name));
}
function byTag(node, tag) {
  return walk(node).filter((el) => el.tagName === tag.toUpperCase());
}
function tick() { return new Promise((resolve) => setImmediate(resolve)); }

async function main() {
  const overlaySrc = fs.readFileSync(path.join(__dirname, "..", "lua", "menu", "09-overlay.js"), "utf8");
  const i18nSrc = fs.readFileSync(path.join(__dirname, "..", "lua", "menu", "02-i18n.js"), "utf8");

  const calls = [];
  const docListeners = {};
  let paletteApplied = 0;
  let stylesInjected = 0;
  let trapped = 0;
  let trapReleased = 0;
  let scheduledTimers = [];

  const body = new El("body");
  const document = {
    body,
    documentElement: new El("html"),
    createElement: (tag) => new El(tag),
    createTextNode: (text) => new TextNode(text),
    getElementById: (id) => walk(body).find((n) => n.id === id) || null,
    addEventListener: (type, fn) => { (docListeners[type] = docListeners[type] || []).push(fn); },
    removeEventListener: (type, fn) => {
      docListeners[type] = (docListeners[type] || []).filter((f) => f !== fn);
    },
  };

  let pendingResponses = [
    { success: true, pending: false, loading: true },
    {
      success: true,
      pending: true,
      items: [
        {
          key: "lumen",
          name: "Lumen",
          from: "v2.7",
          to: "v2.8",
          notes: "### Novidades\n- Suporte a **temas** com `applyAdaptivePalette()`\n* Bloqueia <img src=x onerror=alert(1)> e <script>evil()</script>\nTexto simples.",
        },
      ],
    },
  ];
  let pollIndex = 0;

  let relayResponses = [
    { ok: false, target: "uncertain" },
    { ok: true, target: "webview" },
  ];
  let relayIndex = 0;

  const window = {};
  const source = [
    "(function(){",
    "var navigator = { language: 'pt-BR' };",
    "var OVERLAY_ID = 'lumen-overlay';",
    "function injectStyles(){ __hooks.styles(); }",
    "function applyAdaptivePalette(){ __hooks.palette(); }",
    "function closeOverlay(){}",
    "function trapModalFocus(back, onBack){ return __hooks.trap(back, onBack); }",
    "function call(fn, args){ return __hooks.call(fn, args || {}); }",
    i18nSrc,
    overlaySrc,
    "window.__clTest = { showChangelogModal: showChangelogModal, maybeShowChangelog: maybeShowChangelog };",
    "})();",
  ].join("\n");

  vm.runInNewContext(source, {
    window,
    document,
    console,
    Promise,
    JSON,
    setTimeout: (fn, ms) => { scheduledTimers.push({ fn, ms }); return scheduledTimers.length; },
    clearTimeout: () => {},
    __hooks: {
      styles: () => { stylesInjected++; },
      palette: () => { paletteApplied++; },
      trap: () => {
        trapped++;
        return () => { trapReleased++; };
      },
      call: (fn, args) => {
        calls.push({ fn, args });
        if (fn === "GetPendingChangelog") {
          const resp = pendingResponses[Math.min(pollIndex, pendingResponses.length - 1)];
          pollIndex++;
          return Promise.resolve(JSON.stringify(resp));
        }
        if (fn === "__lumenChangelog") {
          const resp = relayResponses[Math.min(relayIndex, relayResponses.length - 1)];
          relayIndex++;
          return Promise.resolve(JSON.stringify(resp));
        }
        if (fn === "AckPendingChangelog") {
          return Promise.resolve(JSON.stringify({ success: true }));
        }
        return Promise.resolve(JSON.stringify({ success: true }));
      },
    },
  }, { filename: "changelog-ui-test.js" });

  // 1. maybeShowChangelog retries on loading:true, retries when __lumenChangelog
  //    defers (uncertain Store webview), and stops once __lumenChangelog succeeds.
  window.__clTest.maybeShowChangelog();
  await tick(); await tick();
  if (calls.filter((c) => c.fn === "__lumenChangelog").length !== 0 || scheduledTimers.length !== 1) {
    throw new Error("maybeShowChangelog must retry when loading:true without broadcasting yet");
  }
  scheduledTimers.shift().fn();
  await tick(); await tick(); await tick();
  if (calls.filter((c) => c.fn === "__lumenChangelog").length !== 1 || scheduledTimers.length !== 1) {
    throw new Error("maybeShowChangelog must retry when __lumenChangelog defers (ok:false)");
  }
  if (byClass(body, "lumen-cl-modal").length !== 0) {
    throw new Error("maybeShowChangelog must NOT mount behind Store when relay defers");
  }
  scheduledTimers.shift().fn();
  await tick(); await tick(); await tick();
  if (calls.filter((c) => c.fn === "__lumenChangelog").length !== 2 || scheduledTimers.length !== 0) {
    throw new Error("maybeShowChangelog must stop retrying once __lumenChangelog succeeds");
  }

  // 2. window.__lumenShowChangelog() fetches & mounts safely with zero innerHTML.
  window.__lumenShowChangelog();
  await tick(); await tick();

  if (stylesInjected < 1 || paletteApplied < 1) {
    throw new Error("Changelog modal must call injectStyles() and applyAdaptivePalette() before mount");
  }
  if (trapped !== 1) {
    throw new Error("Changelog modal must wire trapModalFocus for gamepad support");
  }
  const modal = byClass(body, "lumen-cl-modal")[0];
  if (!modal) throw new Error("Changelog modal did not mount");
  if (!modal.textContent.includes("Novidades da atualização")) {
    throw new Error("Changelog modal must localize title in pt-BR");
  }
  const verPill = byClass(modal, "lumen-cl-ver")[0];
  if (!verPill || verPill.textContent !== "v2.7 \u2192 v2.8") {
    throw new Error("Changelog modal must show version arrow pill (v2.7 → v2.8)");
  }
  const scrollBody = byClass(modal, "lumen-cl-body")[0];
  if (!scrollBody || scrollBody.getAttribute("tabindex") !== "0") {
    throw new Error("Scrollable changelog body must set tabindex=0");
  }

  // Verify Markdown subset elements & zero XSS DOM injection.
  const headings = byClass(modal, "lumen-cl-h");
  const bullets = byTag(modal, "li");
  const strongs = byTag(modal, "strong");
  const codes = byTag(modal, "code");
  const imgs = byTag(modal, "img");
  const scripts = byTag(modal, "script");
  if (headings.length !== 1 || headings[0].textContent !== "Novidades") {
    throw new Error("Markdown ### heading was not parsed");
  }
  if (bullets.length !== 2) {
    throw new Error("Markdown - and * bullets were not parsed");
  }
  if (strongs.length !== 1 || strongs[0].textContent !== "temas") {
    throw new Error("Markdown **bold** was not parsed");
  }
  if (codes.length !== 1 || codes[0].textContent !== "applyAdaptivePalette()") {
    throw new Error("Markdown `code` was not parsed");
  }
  if (imgs.length !== 0 || scripts.length !== 0) {
    throw new Error("XSS HTML tags must never be parsed as DOM elements");
  }
  if (!bullets[1].textContent.includes("<img src=x onerror=alert(1)>")) {
    throw new Error("Untrusted HTML must be preserved as literal text");
  }

  // 3. Dismiss via Escape releases focus trap, removes modal, and calls AckPendingChangelog once.
  const escHandlers = (docListeners.keydown || []).slice();
  escHandlers.forEach((fn) => fn({ key: "Escape", preventDefault() {} }));
  await tick();
  if (byClass(body, "lumen-cl-modal").length !== 0) {
    throw new Error("Pressing Escape must close the changelog modal");
  }
  if (trapReleased !== 1) {
    throw new Error("Dismissing changelog modal must release focus trap");
  }
  if (calls.filter((c) => c.fn === "AckPendingChangelog").length !== 1) {
    throw new Error("Dismissing changelog modal must call AckPendingChangelog exactly once");
  }

  console.log("test_changelog_ui: ok");
}

main().catch((err) => { console.error("FAIL:", err.message); process.exit(1); });
