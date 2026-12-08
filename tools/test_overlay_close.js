// Run: node tools/test_overlay_close.js
//
// The settings window must disappear the moment the X is clicked, even while a
// tab is mid-load. The sidecar is single-threaded, so the __lumenClose relay can
// sit behind a backend call for as long as that call takes (a fixes-catalogue
// fetch can hold the loop for its full 20s HTTP timeout). A close that waited on
// the relay therefore stayed on screen for the rest of the load, and each extra
// click queued another relay that fired late — reclosing a reopened window.
"use strict";

const assert = require("assert");
const fs = require("fs");
const path = require("path");
const vm = require("vm");

function fragment(name) {
  return fs.readFileSync(path.join(__dirname, "..", "lua", "menu", name), "utf8");
}

// 01-core opens the shared IIFE and owns OVERLAY_ID + call(); 04 has the relays.
// The appended closer exports them so the test can drive them directly.
const source = [
  fragment("01-core.js"),
  fragment("04-overlay-helpers.js"),
  "window.__t = { requestClose: requestClose, requestOpen: requestOpen };",
  "})();",
].join("\n");

function harness(opts) {
  opts = opts || {};
  const relays = [];
  let overlayPresent = opts.initialOpen !== undefined ? opts.initialOpen : true;
  let openCalls = 0;
  let clock = 1000;
  const overlay = { remove() { overlayPresent = false; } };
  const window = {
    __lumenShellTarget: opts.shellTarget,
    __lumenWebviewVisible: opts.webviewVisible,
    opener: opts.opener,
    Millennium: {
      callServerMethod(plugin, fn, args) {
        // A relay that never settles stands in for the blocked sidecar loop, and
        // for the answer being dropped outright on a context recreation.
        const relay = { fn, args };
        relay.promise = new Promise((resolve) => { relay.settle = resolve; });
        relays.push(relay);
        return relay.promise;
      },
    },
  };
  const document = {
    getElementById: () => (overlayPresent ? overlay : null),
    removeEventListener() {},
  };
  const extra = opts.withOpenOverlay
    ? [
        fragment("01-core.js"),
        "function openOverlay() { window.__openCalls = (window.__openCalls || 0) + 1; window.__setOpen(true); }",
        fragment("04-overlay-helpers.js"),
        "window.__t = { requestClose: requestClose, requestOpen: requestOpen };",
        "})();",
      ].join("\n")
    : source;
  window.__setOpen = (v) => { overlayPresent = v; };
  vm.runInNewContext(extra,
    { window, document, Promise, JSON, Error, console, Date: { now: () => clock } },
    { filename: "overlay-close.js" });
  return {
    relays,
    window,
    api: window.__t,
    isOpen: () => overlayPresent,
    openCalls: () => window.__openCalls || openCalls,
    reopen: () => { overlayPresent = true; },
    advance: (ms) => { clock += ms; },
    names: () => relays.map((relay) => relay.fn),
  };
}

const tick = () => new Promise((resolve) => setImmediate(resolve));

async function main() {
  const h = harness();

  h.api.requestClose();
  assert.strictEqual(h.isOpen(), false,
    "the window must be gone synchronously, not when the relay resolves");
  assert.deepStrictEqual(h.relays.map((relay) => relay.fn), ["__lumenClose"],
    "closing still fans out to the other injected contexts");

  h.api.requestClose();
  h.api.requestClose();
  h.api.requestClose();
  assert.strictEqual(h.relays.length, 1,
    "a burst of closes collapses into one fan-out");

  // The first relay is still unsettled — and stays that way, standing in for a
  // dropped answer. Once the coalescing window passes, relays must go out again:
  // gating on the reply instead would wedge the window shut/open for good.
  h.advance(300);
  h.reopen();
  h.api.requestClose();
  assert.strictEqual(h.relays.length, 2,
    "a later close fans out even though the previous relay never answered");
  assert.strictEqual(h.isOpen(), false);

  // Reopening right after closing is the case that broke: the open must reach the
  // sidecar, not be swallowed because an earlier relay is unanswered.
  h.reopen();
  h.api.requestOpen();
  assert.deepStrictEqual(h.names(), ["__lumenClose", "__lumenClose", "__lumenOpen"],
    "an open right after a close is relayed, not dropped");

  // Open cannot be handled locally (it has to target whichever view is on top),
  // but a double-click must not pile up either.
  const o = harness();
  o.api.requestOpen();
  o.api.requestOpen();
  o.api.requestOpen();
  assert.deepStrictEqual(o.names(), ["__lumenOpen"], "a double-click sends one open");
  o.advance(300);
  o.api.requestOpen();
  assert.deepStrictEqual(o.names(), ["__lumenOpen", "__lumenOpen"],
    "a deliberate second open still goes out");

  // Rapid open -> close -> open within RELAY_COALESCE_MS (250ms) must never
  // swallow the reopen.
  const rapid = harness({ initialOpen: false, shellTarget: true, webviewVisible: false, withOpenOverlay: true });
  rapid.api.requestOpen();
  assert.strictEqual(rapid.isOpen(), true,
    "desktop shell opens synchronously when no webview is visible");
  assert.strictEqual(rapid.relays[0].args && rapid.relays[0].args.optimistic, true,
    "optimistic shell open notifies the sidecar");
  rapid.advance(40);
  rapid.api.requestClose();
  assert.strictEqual(rapid.isOpen(), false,
    "close removes the overlay synchronously");
  rapid.advance(40);
  rapid.api.requestOpen();
  assert.strictEqual(rapid.isOpen(), true,
    "immediate reopen within 250ms opens synchronously even while sidecar relays are unsettled");
  assert.deepStrictEqual(rapid.names(), ["__lumenOpen", "__lumenClose", "__lumenOpen"],
    "alternating open/close/open within 250ms never drops the second open");

  // When a Store/Community webview is known to be visible on top, the shell
  // must NOT open locally behind it — wait for the sidecar relay instead.
  const store = harness({
    initialOpen: false, shellTarget: true, webviewVisible: true, withOpenOverlay: true,
    opener: { SteamUIStore: { WindowStore: { SteamUIWindows: [{ m_locationPathname: "/browser/" }] } } },
  });
  store.api.requestOpen();
  assert.strictEqual(store.isOpen(), false,
    "shell does not open optimistically behind a visible Store/Community webview");
  assert.strictEqual(store.openCalls(), 0);
  assert.deepStrictEqual(store.names(), ["__lumenOpen"]);
  assert.strictEqual(Boolean(store.relays[0].args && store.relays[0].args.optimistic), false);

  // When the main window has navigated to a React route (/library/app/...) even
  // while a background Store webview left __lumenWebviewVisible=true, requestOpen()
  // clears the stale flag and opens locally in the Steam shell immediately.
  const library = harness({
    initialOpen: false, shellTarget: true, webviewVisible: true, withOpenOverlay: true,
    opener: { SteamUIStore: { WindowStore: { SteamUIWindows: [{ m_locationPathname: "/library/app/1868140" }] } } },
  });
  library.api.requestOpen();
  assert.strictEqual(library.window.__lumenWebviewVisible, false,
    "React route clears stale __lumenWebviewVisible flag");
  assert.strictEqual(library.isOpen(), true,
    "shell opens overlay immediately on React route despite stale webview flag");
  assert.strictEqual(library.relays[0].args && library.relays[0].args.optimistic, true,
    "optimistic flag is sent when React route opens locally in shell");

  console.log("ok   the X closes the window instantly, and relays never wedge or pile up");
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
