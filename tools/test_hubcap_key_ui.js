// Unit tests for the Hubcap API Key control in Lumen Settings -> slsteam-moon -> Plugin.
// Run: node tools/test_hubcap_key_ui.js
"use strict";

const assert = require("assert");
const fs = require("fs");
const path = require("path");
const vm = require("vm");

const KEY_A = "smm_" + "a".repeat(96);
const KEY_B = "smm_" + "b".repeat(96);
const KEY_C = "smm_" + "c".repeat(96);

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
    this.checked = false;
    this.disabled = false;
    this.value = "";
    this.type = "";
  }
  appendChild(child) {
    child.parentNode = this;
    this.childNodes.push(child);
    return child;
  }
  remove() {
    if (!this.parentNode) return;
    const index = this.parentNode.childNodes.indexOf(this);
    if (index !== -1) this.parentNode.childNodes.splice(index, 1);
    this.parentNode = null;
  }
  set textContent(value) {
    this.childNodes = [];
    this._text = String(value == null ? "" : value);
  }
  get textContent() {
    return (this._text || "")
      + this.childNodes.map((child) => child.textContent).join("");
  }
  set innerHTML(value) { this._html = String(value || ""); }
  addEventListener(type, handler) {
    (this.listeners[type] = this.listeners[type] || []).push(handler);
  }
  dispatch(type, extra = {}) {
    (this.listeners[type] || []).forEach((handler) => handler(Object.assign({
      target: this,
      stopPropagation() {},
      preventDefault() {},
    }, extra)));
  }
  click() {
    if (this.disabled) return;
    this.dispatch("click");
  }
  setAttribute(name, value) {
    this.attributes[name] = String(value);
    this[name] = String(value);
  }
  getAttribute(name) {
    return Object.prototype.hasOwnProperty.call(this.attributes, name)
      ? this.attributes[name]
      : null;
  }
  get classList() {
    const self = this;
    return {
      add(...names) {
        const classes = new Set(self.className.split(/\s+/).filter(Boolean));
        names.forEach((name) => classes.add(name));
        self.className = [...classes].join(" ");
      },
      remove(...names) {
        const removed = new Set(names);
        self.className = self.className.split(/\s+/)
          .filter((name) => name && !removed.has(name)).join(" ");
      },
      contains(name) { return self.className.split(/\s+/).includes(name); },
    };
  }
}

function walk(node, output = []) {
  for (const child of node.childNodes) {
    output.push(child);
    walk(child, output);
  }
  return output;
}
function byClass(node, name) {
  return walk(node).filter((el) => el.className.split(/\s+/).includes(name));
}
function tick() {
  return new Promise((resolve) => setImmediate(resolve));
}

const MENU_DIR = path.join(__dirname, "..", "lua", "menu");
const fragment = (name) => fs.readFileSync(path.join(MENU_DIR, name), "utf8");

function createHarness(options = {}) {
  const root = new El("html");
  const body = new El("body");
  root.appendChild(body);
  const calls = [];
  const logs = [];
  let backendKey = options.initialKey != null ? options.initialKey : "";
  let deferGet = !!options.deferGet;
  const pendingGets = [];

  const window = {
    __lumenNoPlugin: !!options.noPlugin,
    __LuaToolsSettings: options.luaToolsCache || {
      schema: [{ key: "general" }],
      values: { general: { hubcapApiKey: backendKey, fastDownload: true } },
    },
  };

  const document = {
    body,
    documentElement: root,
    createElement: (tag) => new El(tag),
    getElementById: (id) => [root].concat(walk(root)).find((el) => el.id === id) || null,
  };

  window.__call = (name, args) => {
    calls.push({ name, args });
    if (name === "LumenGetPluginPrefs") {
      return Promise.resolve(JSON.stringify({
        success: true,
        prefs: { fixes_menu_enabled: true },
      }));
    }
    if (name === "GetSettingsConfig") {
      if (options.getError) return Promise.reject(new Error(options.getError));
      if (options.getResponse !== undefined) {
        return Promise.resolve(
          typeof options.getResponse === "string"
            ? options.getResponse
            : JSON.stringify(options.getResponse),
        );
      }
      const makePayload = () => JSON.stringify({
        success: true,
        schemaVersion: 3,
        schema: [{ key: "general", options: [{ key: "hubcapApiKey", type: "text" }] }],
        values: { general: { hubcapApiKey: backendKey, fastDownload: true } },
      });
      if (deferGet) {
        return new Promise((resolve) => {
          pendingGets.push(() => resolve(makePayload()));
        });
      }
      return Promise.resolve(makePayload());
    }
    if (name === "ApplySettingsChanges") {
      if (options.applyError) return Promise.reject(new Error(options.applyError));
      if (options.applyResponse !== undefined) {
        return Promise.resolve(
          typeof options.applyResponse === "string"
            ? options.applyResponse
            : JSON.stringify(options.applyResponse),
        );
      }
      const parsed = JSON.parse(args.changesJson);
      backendKey = parsed.general.hubcapApiKey;
      return Promise.resolve(JSON.stringify({
        success: true,
        values: { general: { hubcapApiKey: backendKey, fastDownload: true } },
      }));
    }
    return Promise.resolve(JSON.stringify({ success: true }));
  };

  const source = [
    "(function(){",
    fragment("02-i18n.js"),
    "function injectStyles(){}",
    "function addLine(){}",
    "function showConfirm(){}",
    "function log(){ window.__logs.push([].slice.call(arguments).join(' ')); }",
    "function call(fn,args){return window.__call(fn,args||{});}",
    fragment("05-config-tab.js"),
    "window.__renderConfigForTest=renderConfig;",
    "window.__revalidateHubcapKey=revalidateHubcapKey;",
    "})();",
  ].join("\n");

  window.__logs = logs;

  vm.runInNewContext(source, {
    window,
    document,
    navigator: { language: options.language || "en-US" },
    Promise,
    JSON,
    Error,
    Date,
    console: {
      log: (...a) => logs.push(a.join(" ")),
      warn: (...a) => logs.push(a.join(" ")),
      error: (...a) => logs.push(a.join(" ")),
    },
  }, { filename: "hubcap-key-ui.js" });

  function render() {
    window.__renderConfigForTest(body, { schema: [], values: {} });
  }

  return {
    root,
    body,
    window,
    calls,
    logs,
    render,
    setDeferGet: (v) => { deferGet = v; },
    flushGets: () => {
      while (pendingGets.length) pendingGets.shift()();
    },
    getBackendKey: () => backendKey,
    setBackendKey: (v) => { backendKey = v; },
  };
}

async function main() {
  // 1. Loading state before GetSettingsConfig resolves (no fake empty input flash)
  {
    const h = createHarness({ initialKey: KEY_A, deferGet: true });
    h.render();
    const hubcapRow = byClass(h.body, "lumen-hubcap-row")[0];
    assert.ok(hubcapRow, "hubcap row rendered");
    assert.strictEqual(byClass(hubcapRow, "lumen-hubcap-loading").length, 1, "loading indicator visible");
    assert.strictEqual(byClass(hubcapRow, "lumen-spin").length, 1, "spinner visible while loading");
    assert.strictEqual(byClass(h.body, "lumen-hubcap-input").length, 0,
      "input must NOT be mounted before GetSettingsConfig resolves");

    h.flushGets();
    await tick();

    assert.strictEqual(byClass(h.body, "lumen-hubcap-loading").length, 0, "loading indicator cleared");
    const input = byClass(h.body, "lumen-hubcap-input")[0];
    assert.ok(input, "input mounted after load");
    assert.strictEqual(input.type, "password", "key masked by default");
    assert.strictEqual(input.value, KEY_A, "existing key populated");
    assert.strictEqual(input.autocomplete, "off", "autocomplete disabled");
    assert.strictEqual(input.spellcheck, false, "spellcheck disabled");

    // Show / Hide toggle
    const toggle = byClass(h.body, "lumen-hubcap-toggle")[0];
    assert.strictEqual(toggle.textContent, "Show");
    assert.strictEqual(toggle.getAttribute("aria-pressed"), "false");
    toggle.click();
    assert.strictEqual(input.type, "text", "key revealed on Show click");
    assert.strictEqual(toggle.textContent, "Hide");
    assert.strictEqual(toggle.getAttribute("aria-pressed"), "true");
    toggle.click();
    assert.strictEqual(input.type, "password", "key masked again on Hide click");
    assert.strictEqual(toggle.textContent, "Show");
    assert.strictEqual(toggle.getAttribute("aria-pressed"), "false");
  }

  // 2. Validation, whitespace trimming, saving, cache invalidation, and no secret logging
  {
    const h = createHarness({ initialKey: "" });
    h.render();
    await tick();

    const input = byClass(h.body, "lumen-hubcap-input")[0];
    const save = byClass(h.body, "lumen-hubcap-save")[0];
    const clear = byClass(h.body, "lumen-hubcap-clear")[0];
    const status = byClass(h.body, "lumen-hubcap-status")[0];

    assert.strictEqual(clear.style.display, "none", "clear button hidden when no key is set");

    // Invalid format rejected client-side without calling ApplySettingsChanges
    input.value = "not-a-valid-key";
    input.dispatch("input");
    save.click();
    await tick();
    assert.strictEqual(
      h.calls.filter((c) => c.name === "ApplySettingsChanges").length,
      0,
      "invalid format must not call ApplySettingsChanges",
    );
    assert.ok(status.classList.contains("err"), "error status shown for invalid format");

    // Valid key with surrounding whitespace is trimmed and persisted
    input.value = "  " + KEY_B + " \n";
    input.dispatch("input");
    save.click();
    await tick();
    await tick();

    const applyCalls = h.calls.filter((c) => c.name === "ApplySettingsChanges");
    assert.strictEqual(applyCalls.length, 1, "ApplySettingsChanges called once");
    assert.deepStrictEqual(
      JSON.parse(applyCalls[0].args.changesJson),
      { general: { hubcapApiKey: KEY_B } },
      "trimmed key sent through ApplySettingsChanges",
    );
    assert.strictEqual(h.getBackendKey(), KEY_B, "backend key updated");
    assert.strictEqual(input.value, KEY_B, "input reflects trimmed key");
    assert.strictEqual(clear.style.display, "", "clear button shown once key is saved");
    assert.ok(status.classList.contains("ok"), "saved status shown");
    assert.strictEqual(status.textContent, "Saved");
    assert.strictEqual(h.window.__LuaToolsSettings.schema, null,
      "local LuaTools settings cache invalidated");
    assert.strictEqual(
      Object.prototype.hasOwnProperty.call(h.window.__LuaToolsSettings.values.general, "hubcapApiKey"),
      false,
      "stale cached hubcapApiKey deleted locally",
    );
    assert.strictEqual(
      h.logs.some((line) => line.includes(KEY_B)),
      false,
      "Hubcap API key must NEVER be logged",
    );

    // Clear button clears key and resets masking
    const toggle = byClass(h.body, "lumen-hubcap-toggle")[0];
    toggle.click();
    assert.strictEqual(input.type, "text");
    clear.click();
    await tick();
    await tick();

    assert.strictEqual(h.getBackendKey(), "", "backend key cleared");
    assert.strictEqual(input.value, "", "input cleared");
    assert.strictEqual(input.type, "password", "masking reset after clear");
    assert.strictEqual(clear.style.display, "none", "clear button hidden after clear");
    assert.strictEqual(status.textContent, "Cleared");
  }

  // 3. Bidirectional sync: external luatools-moon changes reflected on tab re-entry and reopen
  {
    const h = createHarness({ initialKey: KEY_A });
    h.render();
    await tick();

    const input = byClass(h.body, "lumen-hubcap-input")[0];
    assert.strictEqual(input.value, KEY_A);

    // Simulate external change inside LuaTools Settings
    h.setBackendKey(KEY_C);
    await h.window.__revalidateHubcapKey();
    await tick();
    assert.strictEqual(input.value, KEY_C, "tab re-entry reflects external LuaTools key change");

    // Unsaved local edits are NOT clobbered by background revalidation
    input.value = KEY_B;
    input.dispatch("input");
    h.setBackendKey(KEY_A);
    await h.window.__revalidateHubcapKey();
    await tick();
    assert.strictEqual(input.value, KEY_B, "dirty local draft preserved during revalidation");

    // Reopening the overlay (fresh renderConfig) always loads the live backend value
    h.render();
    await tick();
    assert.strictEqual(
      byClass(h.body, "lumen-hubcap-input")[0].value,
      KEY_A,
      "reopening tab reflects external LuaTools change",
    );
  }

  // 4. Graceful handling when no-plugin mode, RPC unavailable, or ApplySettingsChanges fails
  {
    const noPlugin = createHarness({ noPlugin: true });
    noPlugin.render();
    await tick();
    assert.strictEqual(byClass(noPlugin.body, "lumen-hubcap-row").length, 0,
      "row hidden in no-plugin mode");
    assert.strictEqual(
      noPlugin.calls.filter((c) => c.name === "GetSettingsConfig").length,
      0,
      "GetSettingsConfig not called in no-plugin mode",
    );

    const unavailable = createHarness({ getResponse: { error: "unknown method" } });
    unavailable.render();
    await tick();
    assert.strictEqual(byClass(unavailable.body, "lumen-hubcap-input").length, 0,
      "no fake empty input when plugin RPC is unavailable");
    assert.ok(
      byClass(unavailable.body, "lumen-hubcap-status")[0].textContent.includes("Unavailable"),
      "unavailable status shown cleanly",
    );

    const rejected = createHarness({ getError: "transport error" });
    rejected.render();
    await tick();
    assert.strictEqual(byClass(rejected.body, "lumen-hubcap-input").length, 0,
      "no fake empty input when GetSettingsConfig rejects");

    const applyFail = createHarness({
      initialKey: "",
      applyResponse: { success: false, error: "disk full" },
    });
    applyFail.render();
    await tick();
    const input = byClass(applyFail.body, "lumen-hubcap-input")[0];
    const save = byClass(applyFail.body, "lumen-hubcap-save")[0];
    const status = byClass(applyFail.body, "lumen-hubcap-status")[0];
    input.value = KEY_A;
    input.dispatch("input");
    save.click();
    await tick();
    await tick();
    assert.ok(status.classList.contains("err"), "error class shown on save failure");
    assert.strictEqual(status.textContent, "disk full");
    assert.strictEqual(save.disabled, false, "save button re-enabled after failure");
  }

  // 5. pt-BR localization
  {
    const pt = createHarness({ initialKey: KEY_A, language: "pt-BR" });
    pt.render();
    await tick();
    const row = byClass(pt.body, "lumen-hubcap-row")[0];
    assert.ok(row.textContent.includes("Chave de API Hubcap"), "pt-BR label rendered");
    assert.strictEqual(byClass(pt.body, "lumen-hubcap-toggle")[0].textContent, "Mostrar");
    assert.strictEqual(byClass(pt.body, "lumen-hubcap-save")[0].textContent, "Salvar");
    assert.strictEqual(byClass(pt.body, "lumen-hubcap-clear")[0].textContent, "Limpar");
  }

  console.log("test_hubcap_key_ui: ALL PASS");
}

main().catch((err) => {
  console.error("FAIL:", err && err.stack ? err.stack : err);
  process.exit(1);
});
