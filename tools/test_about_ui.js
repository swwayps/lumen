// DOM-level contract for the About channel selector. The fragment is executed
// inside its real shared closure with only the transport and i18n stubbed.
// Run: node tools/test_about_ui.js
"use strict";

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
  }
  appendChild(child) { child.parentNode = this; this.childNodes.push(child); return child; }
  remove() {
    if (!this.parentNode) return;
    const i = this.parentNode.childNodes.indexOf(this);
    if (i !== -1) this.parentNode.childNodes.splice(i, 1);
    this.parentNode = null;
  }
  set textContent(value) { this.childNodes = []; this._text = String(value == null ? "" : value); }
  get textContent() {
    return (this._text || "") + this.childNodes.map((c) => c.textContent).join("");
  }
  setAttribute(name, value) { this.attributes[name] = String(value); }
  getAttribute(name) { return this.attributes[name]; }
  addEventListener(type, fn) { (this.listeners[type] = this.listeners[type] || []).push(fn); }
  click() { (this.listeners.click || []).forEach((fn) => fn({ target: this })); }
  get classList() {
    const self = this;
    return {
      add(...names) {
        const set = new Set(self.className.split(/\s+/).filter(Boolean));
        names.forEach((n) => set.add(n)); self.className = [...set].join(" ");
      },
      remove(...names) {
        const drop = new Set(names);
        self.className = self.className.split(/\s+/).filter((n) => n && !drop.has(n)).join(" ");
      },
      contains(name) { return self.className.split(/\s+/).includes(name); },
    };
  }
}

function walk(node, out = []) {
  for (const child of node.childNodes) { out.push(child); walk(child, out); }
  return out;
}
function byClass(node, name) {
  return walk(node).filter((el) => el.className.split(/\s+/).includes(name));
}
function buttons(node) { return walk(node).filter((el) => el.tagName === "BUTTON"); }
function rowNamed(body, name) {
  return byClass(body, "lumen-about-ver").find((row) => row.textContent.includes(name));
}
function tick() { return new Promise((resolve) => setImmediate(resolve)); }

async function main() {
  const fragment = fs.readFileSync(
    path.join(__dirname, "..", "lua", "menu", "08-about-tab.js"), "utf8");
  const styles = fs.readFileSync(
    path.join(__dirname, "..", "lua", "menu", "03-styles.js"), "utf8");
  if (!styles.includes(".lumen-channel-card-control{flex:0 0 160px;width:160px;")
      || !styles.includes(".lumen-channel-card-control .lumen-channel{position:relative;width:100%;height:40px;")
      || !styles.includes(".lumen-channel-card-control .lumen-channel::before{content:'';position:absolute;")
      || !styles.includes(".lumen-channel-card-control .lumen-channel[data-channel=beta]::before{")
      || !styles.includes(".lumen-channel-card-control .lumen-channel-option{position:relative;z-index:1;")
      || !styles.includes("flex:1 1 50%;height:100%;min-width:0;")) {
    throw new Error("Global selector must use a balanced, full-height segmented control");
  }
  if (!styles.includes(".lumen-channel.single-only::before")
      || !styles.includes("width:calc(100% - 8px);transform:none;")) {
    throw new Error("Stable-only channel selector must stretch pill to full width");
  }
  if (!styles.includes(".lumen-about-btn.danger{background:#c93b3b;border-color:#c93b3b;color:#fff;}")
      || !styles.includes("min-width:103px;width:auto;")) {
    throw new Error("About buttons must support flexible width and WCAG AA danger variant");
  }
  const calls = [];
  const saveResolvers = [];
  let versionLoads = 0;
  let serverChannel = "stable";
  const stableComponents = [
    { key: "slsteam_moon", name: "slsteam-moon", installed: "v2.7", latest: "v2.7",
      state: "current", channel: "stable", betaAvailable: true,
      channelStates: { stable: "current", beta: "update" } },
    { key: "plugin", name: "LuaTools plugin", installed: "v2.7", latest: "v2.7",
      state: "current", channel: "stable", betaAvailable: false,
      channelStates: { stable: "current", beta: "current" } },
    { key: "lumen", name: "Lumen", installed: "v2.7", latest: "beta",
      state: "current", channel: "stable", betaAvailable: true,
      channelStates: { stable: "current", beta: "update" } },
  ];
  function componentsFor(channel) {
    return stableComponents.map((component) => {
      const effective = channel === "beta" && component.betaAvailable ? "beta" : "stable";
      return Object.assign({}, component, {
        channel: effective,
        state: component.channelStates[effective],
      });
    });
  }

  const body = new El("div");
  const document = {
    body: new El("body"), documentElement: new El("html"),
    createElement: (tag) => new El(tag),
  };
  let confirmCalls = [];
  let uninstallReply = { success: true, launched: true, terminal: "kitty" };
  const window = {
    __call(fn, args) {
      calls.push({ fn, args });
      if (fn === "GetAboutVersions") {
        versionLoads += 1;
        return Promise.resolve(JSON.stringify({
          success: true,
          betaAvailable: true,
          channel: serverChannel,
          components: componentsFor(serverChannel),
        }));
      }
      if (fn === "SetAboutChannel") {
        const requested = JSON.parse(args.json).channel;
        return new Promise((resolve) => {
          saveResolvers.push(() => {
            serverChannel = requested;
            resolve(JSON.stringify({ success: true }));
          });
        });
      }
      if (fn === "UpdateAll") return Promise.resolve(JSON.stringify({ success: true }));
      if (fn === "UninstallAll") return Promise.resolve(JSON.stringify(uninstallReply));
      return Promise.reject(new Error("unexpected RPC " + fn));
    },
    __showConfirm(opts) {
      confirmCalls.push(opts);
    },
  };
  const I18N = { en: { about: {
    intro: "versions", installed: "installed", latest: "latest", unknown: "unknown",
    upToDate: "up to date", updateAvailable: "update available", stable: "Stable",
    beta: "Beta", channelSaveFail: "Could not save channel: ", updateTitle: "Updates",
    channelTitle: "Update channel", channelDesc: "Choose between Stable releases and Beta test builds for slsteam-moon, Lumen, and LuaTools.",
    channelDescStableOnly: "For now, only the Stable channel is available. :)",
    updateDesc: "Update components", updateBtn: "Update All", updateOpenedTitle: "Updating",
    updateOpenedBody: "Opened", updateNoTerm: "No terminal", updateFail: "Failed: ",
    uninstallTitle: "Uninstall", uninstallDesc: "Remove Lumen", uninstallBtn: "Uninstall",
    uninstallConfirmTitle: "Uninstall Lumen?", uninstallConfirmBody: "Steam will close.",
    uninstallConfirmBtn: "Uninstall", uninstallCancelBtn: "Cancel",
    uninstallOpenedTitle: "Uninstalling", uninstallOpenedBody: "Terminal opened",
    uninstallNoTerm: "No terminal found. Run uninstall.sh", uninstallFail: "Uninstall failed: ",
    ok: "OK",
  } } };

  const source = [
    "(function(){",
    "var I18N = " + JSON.stringify(I18N) + ";",
    "function pickLang(){return 'en';}",
    "function log(){}",
    "function showConfirm(opts){return window.__showConfirm(opts);}",
    "function call(fn,args){return window.__call(fn,args||{});}",
    fragment,
    "window.__aboutTest={renderAbout:renderAbout};",
    "})();",
  ].join("\n");
  vm.runInNewContext(source, {
    window, document, console, Promise, JSON,
    setTimeout, clearTimeout,
  }, { filename: "about-fragment.js" });

  window.__aboutTest.renderAbout(body);
  await tick(); await tick();

  if (byClass(body, "lumen-about-intro").length !== 0) {
    throw new Error("About tab must omit the legacy intro paragraph");
  }
  const topCredit = body.childNodes[0];
  if (!topCredit || !topCredit.classList.contains("lumen-about-credit")
      || topCredit.textContent !== "by SWay") {
    throw new Error("About tab must place 'by SWay' in the top description slot");
  }

  const sls = rowNamed(body, "slsteam-moon");
  const plugin = rowNamed(body, "LuaTools plugin");
  const lumen = rowNamed(body, "Lumen");
  if (!sls || !plugin || !lumen) throw new Error("component rows were not rendered");
  if (rowNamed(body, "cloudredirect-moon")) {
    throw new Error("cloudredirect-moon must stay hidden when CloudRedirect is not installed");
  }

  for (const row of [sls, plugin, lumen]) {
    const indicator = byClass(row, "lumen-channel")[0];
    if (!indicator || !indicator.classList.contains("single")
        || buttons(indicator).length !== 0
        || !indicator.textContent.includes("Stable")) {
      throw new Error("Each component must render a non-interactive Stable indicator");
    }
  }

  const cards = byClass(body, "lumen-about-act");
  if (cards.length !== 3
      || !cards[0].textContent.includes("Update channel")
      || !cards[1].textContent.includes("Updates")
      || !cards[2].textContent.includes("Uninstall")) {
    throw new Error("About actions must render Update channel, Updates, and Uninstall in order");
  }

  const selectors = byClass(body, "lumen-channel").filter(
    (el) => !el.classList.contains("single"));
  if (selectors.length !== 1) {
    throw new Error("About must render exactly one interactive channel selector");
  }
  const selector = selectors[0];
  const options = selector && buttons(selector);
  if (!options || options.length !== 2) {
    throw new Error("Global channel selector must render Stable and Beta");
  }
  if (selector.getAttribute("aria-label") !== "Update channel"
      || selector.getAttribute("data-channel") !== "stable") {
    throw new Error("channel selector must expose its purpose and visual state");
  }
  if (options[0].getAttribute("aria-pressed") !== "true"
      || options[1].getAttribute("aria-pressed") !== "false") {
    throw new Error("channel selector must expose its active state with aria-pressed");
  }

  options[1].click();
  if (selector.getAttribute("data-channel") !== "beta") {
    throw new Error("Beta click must move the segmented control indicator immediately");
  }
  const indicatorText = (row) => byClass(row, "lumen-channel")[0].textContent;
  if (!indicatorText(sls).includes("Beta")
      || !indicatorText(plugin).includes("Stable")
      || !indicatorText(lumen).includes("Beta")) {
    throw new Error("Beta click must update effective channel indicators immediately");
  }
  const stateText = (row) => byClass(row, "lumen-about-state")[0].textContent;
  if (!stateText(sls).includes("update available")
      || !stateText(plugin).includes("up to date")
      || !stateText(lumen).includes("update available")) {
    throw new Error("Beta click must update availability pills immediately");
  }
  await tick();
  const save = calls.find((c) => c.fn === "SetAboutChannel");
  const saved = save && JSON.parse(save.args.json);
  if (!saved || saved.channel !== "beta" || Object.prototype.hasOwnProperty.call(saved, "key")) {
    throw new Error("choosing Beta must persist one global channel");
  }

  const update = byClass(cards[1], "lumen-about-btn")[0];
  update.click();
  await tick();
  if (calls.some((c) => c.fn === "UpdateAll")) {
    throw new Error("Update All must wait for an in-flight channel save");
  }

  saveResolvers[0]();
  await tick(); await tick();
  if (!calls.some((c) => c.fn === "UpdateAll")) {
    throw new Error("Update All must run after the channel save completes");
  }
  if (versionLoads < 2) {
    throw new Error("saving the global channel must refresh effective component channels");
  }

  if (!indicatorText(sls).includes("Beta")
      || !indicatorText(plugin).includes("Stable")
      || !indicatorText(lumen).includes("Beta")) {
    throw new Error("component indicators must show effective channels after fallback");
  }

  options[0].click();
  if (!indicatorText(sls).includes("Stable")
      || !indicatorText(plugin).includes("Stable")
      || !indicatorText(lumen).includes("Stable")
      || !stateText(sls).includes("up to date")
      || !stateText(plugin).includes("up to date")
      || !stateText(lumen).includes("up to date")) {
    throw new Error("Stable click must restore indicators and pills immediately");
  }
  await tick();
  const saves = calls.filter((c) => c.fn === "SetAboutChannel");
  if (saves.length !== 2 || JSON.parse(saves[1].args.json).channel !== "stable") {
    throw new Error("returning to Stable must persist the global channel");
  }
  saveResolvers[1]();
  await tick(); await tick();

  // Feature 3: Red Uninstall card -> confirm modal -> UninstallAll + fallback modal.
  const uninstallBtn = byClass(cards[2], "lumen-about-btn")[0];
  if (!uninstallBtn || !uninstallBtn.classList.contains("danger")) {
    throw new Error("Uninstall button must use the red danger variant");
  }
  uninstallBtn.click();
  if (confirmCalls.length !== 1 || calls.some((c) => c.fn === "UninstallAll")) {
    throw new Error("Clicking Uninstall must open showConfirm before calling UninstallAll");
  }
  document.body.childNodes = [];
  confirmCalls[0].onConfirm();
  await tick(); await tick();
  if (!calls.some((c) => c.fn === "UninstallAll")) {
    throw new Error("Confirming Uninstall must call UninstallAll");
  }
  if (!document.body.textContent.includes("Terminal opened")) {
    throw new Error("Launched UninstallAll must show opened terminal modal");
  }

  // Fallback modal when no terminal emulator is found (launched: false, command: ...).
  document.body.childNodes = [];
  uninstallReply = { success: false, launched: false, command: "curl -fsSL https://raw.githubusercontent.com/swwayps/luatools-moon/main/uninstall.sh | bash" };
  uninstallBtn.click();
  confirmCalls[confirmCalls.length - 1].onConfirm();
  await tick(); await tick();
  if (!document.body.textContent.includes("uninstall.sh")) {
    throw new Error("UninstallAll fallback without terminal must display manual command modal");
  }

  // Feature 2: Stable-only selector when betaAvailable === false (pt-BR).
  {
    const i18nSource = fs.readFileSync(
      path.join(__dirname, "..", "lua", "menu", "02-i18n.js"), "utf8");
    const ptCalls = [];
    const ptBody = new El("div");
    const ptDoc = {
      body: new El("body"), documentElement: new El("html"),
      createElement: (tag) => new El(tag),
    };
    const ptWin = {
      __call(fn, args) {
        ptCalls.push({ fn, args });
        if (fn === "GetAboutVersions") {
          return Promise.resolve(JSON.stringify({
            success: true,
            betaAvailable: false,
            channel: "stable",
            components: [
              { key: "slsteam_moon", name: "slsteam-moon", installed: "v2.8", latest: "v2.8", state: "current", channel: "stable", betaAvailable: false },
              { key: "plugin", name: "LuaTools plugin", installed: "v2.8", latest: "v2.8", state: "current", channel: "stable", betaAvailable: false },
              { key: "lumen", name: "Lumen", installed: "v2.8", latest: "v2.8", state: "current", channel: "stable", betaAvailable: false },
            ],
          }));
        }
        return Promise.resolve(JSON.stringify({ success: true }));
      },
    };
    const ptSource = [
      "(function(){",
      "var navigator = { language: 'pt-BR' };",
      i18nSource,
      "function log(){}",
      "function showConfirm(){}",
      "function call(fn,args){return window.__call(fn,args||{});}",
      fragment,
      "window.__aboutTest={renderAbout:renderAbout};",
      "})();",
    ].join("\n");
    vm.runInNewContext(ptSource, {
      window: ptWin, document: ptDoc, console, Promise, JSON,
      setTimeout, clearTimeout,
    }, { filename: "about-pt-br.js" });
    ptWin.__aboutTest.renderAbout(ptBody);
    // Before GetAboutVersions resolves (uncached), selector must render a
    // loading state (spinner + .is-loading), NEVER a fake Stable-only state.
    const preSel = byClass(ptBody, "lumen-channel").filter((el) => !el.classList.contains("single"))[0];
    if (!preSel || !preSel.classList.contains("is-loading") || preSel.classList.contains("single-only")) {
      throw new Error("Uncached channel selector must start in loading state, not single-only");
    }
    if (byClass(preSel, "lumen-spin").length !== 1) {
      throw new Error("Uncached channel selector must render a loading spinner");
    }
    if (ptBody.textContent.includes("No momento, só existe o canal Stable. :)")) {
      throw new Error("Uncached About tab must not flash Stable-only copy before RPC resolves");
    }
    if (byClass(ptBody, "lumen-skel").length === 0) {
      throw new Error("Uncached About version rows must show skeleton placeholders while loading");
    }
    await tick(); await tick();
    const sel = byClass(ptBody, "lumen-channel").filter((el) => !el.classList.contains("single"))[0];
    const opts = buttons(sel);
    if (sel.classList.contains("is-loading")
        || !sel.classList.contains("single-only")
        || opts[1].style.display !== "none"
        || !opts[0].disabled || !opts[1].disabled) {
      throw new Error("Stable-only selector must clear .is-loading, set .single-only, hide Beta, and disable buttons");
    }
    if (!ptBody.textContent.includes("No momento, só existe o canal Stable. :)")) {
      throw new Error("Stable-only selector must display exact pt-BR copy");
    }
    opts[0].click();
    opts[1].click();
    await tick();
    if (ptCalls.some((c) => c.fn === "SetAboutChannel")) {
      throw new Error("Stable-only selector must not invoke SetAboutChannel on click");
    }
  }

  // Feature 4: Uncached Stable+Beta loading -> resolved -> warm-cache instant render
  // AND uncached RPC failure -> error/retry state (never false Stable-only).
  {
    let pendingResolve = null;
    let pendingReject = null;
    let fetchCount = 0;
    const doc4 = {
      body: new El("body"), documentElement: new El("html"),
      createElement: (tag) => new El(tag),
    };
    const win4 = {
      __call(fn) {
        if (fn === "GetAboutVersions") {
          fetchCount += 1;
          return new Promise((resolve, reject) => {
            pendingResolve = resolve;
            pendingReject = reject;
          });
        }
        return Promise.resolve(JSON.stringify({ success: true }));
      },
    };
    const src4 = [
      "(function(){",
      "var I18N = " + JSON.stringify(I18N) + ";",
      "function pickLang(){return 'en';}",
      "function log(){}",
      "function showConfirm(){}",
      "function call(fn,args){return window.__call(fn,args||{});}",
      fragment,
      "window.__aboutTest={renderAbout:renderAbout};",
      "})();",
    ].join("\n");
    vm.runInNewContext(src4, {
      window: win4, document: doc4, console, Promise, JSON,
      setTimeout, clearTimeout,
    }, { filename: "about-loading-cache.js" });

    // 1) Uncached initial load fails -> error/retry state, NOT Stable-only.
    const errBody = new El("div");
    win4.__aboutTest.renderAbout(errBody);
    const errSel = byClass(errBody, "lumen-channel").filter((el) => !el.classList.contains("single"))[0];
    if (!errSel || !errSel.classList.contains("is-loading")) {
      throw new Error("Deferred uncached About tab must start in loading state");
    }
    pendingReject(new Error("network offline"));
    await tick(); await tick();
    if (!errSel.classList.contains("is-error")
        || errSel.classList.contains("single-only")
        || errBody.textContent.includes("For now, only the Stable channel")) {
      throw new Error("Failed uncached GetAboutVersions must show error/retry state, not Stable-only");
    }
    const retryBtn = byClass(errSel, "lumen-channel-retry")[0];
    if (!retryBtn) throw new Error("Failed uncached channel selector must offer a Retry button");

    // 2) Clicking Retry re-enters loading and resolves cleanly to Stable+Beta.
    retryBtn.click();
    if (!errSel.classList.contains("is-loading") || errSel.classList.contains("is-error")) {
      throw new Error("Clicking Retry must re-enter loading state");
    }
    pendingResolve(JSON.stringify({
      success: true,
      betaAvailable: true,
      channel: "beta",
      components: componentsFor("beta"),
    }));
    await tick(); await tick();
    if (errSel.classList.contains("is-loading")
        || errSel.classList.contains("single-only")
        || errSel.getAttribute("data-channel") !== "beta") {
      throw new Error("Resolved About tab must transition cleanly to Stable+Beta");
    }

    // 3) Warm cache: re-rendering into a fresh panel renders immediately with zero flicker.
    const cachedBody = new El("div");
    win4.__aboutTest.renderAbout(cachedBody);
    const cachedSel = byClass(cachedBody, "lumen-channel").filter((el) => !el.classList.contains("single"))[0];
    if (!cachedSel || cachedSel.classList.contains("is-loading")
        || cachedSel.getAttribute("data-channel") !== "beta"
        || byClass(cachedBody, "lumen-spin").length !== 0) {
      throw new Error("Warm-cached About tab must render immediately without flashing a spinner");
    }
    if (fetchCount < 3) {
      throw new Error("Warm-cached About tab should still revalidate in the background");
    }
  }

  // Feature 5: cloudredirect-moon renders right after Lumen only when installed.
  {
    const crBody = new El("div");
    const crDoc = {
      body: new El("body"), documentElement: new El("html"),
      createElement: (tag) => new El(tag),
    };
    const crWin = {
      __lumenCloud: true,
      __call(fn) {
        if (fn === "GetAboutVersions") {
          return Promise.resolve(JSON.stringify({
            success: true,
            betaAvailable: false,
            channel: "stable",
            components: [
              { key: "slsteam_moon", name: "slsteam-moon", installed: "v3.2", latest: "v3.2", state: "current", channel: "stable", betaAvailable: false },
              { key: "plugin", name: "LuaTools plugin", installed: "v3.2", latest: "v3.2", state: "current", channel: "stable", betaAvailable: false },
              { key: "lumen", name: "Lumen", installed: "v3.2", latest: "v3.2", state: "current", channel: "stable", betaAvailable: false },
              { key: "cloudredirect", name: "cloudredirect-moon", installed: "v2.6.7", latest: "v2.6.7",
                installedBuild: "18/12/2026", latestBuild: "18/12/2026",
                installedAsset: "#50be5b066f8e", latestAsset: "#50be5b066f8e",
                state: "current", channel: "stable", betaAvailable: false },
            ],
          }));
        }
        return Promise.resolve(JSON.stringify({ success: true }));
      },
    };
    const crSource = [
      "(function(){",
      "var I18N = " + JSON.stringify(I18N) + ";",
      "function pickLang(){return 'en';}",
      "function log(){}",
      "function showConfirm(){}",
      "function call(fn,args){return window.__call(fn,args||{});}",
      fragment,
      "window.__aboutTest={renderAbout:renderAbout};",
      "})();",
    ].join("\n");
    vm.runInNewContext(crSource, {
      window: crWin, document: crDoc, console, Promise, JSON,
      setTimeout, clearTimeout,
    }, { filename: "about-cloudredirect.js" });
    crWin.__aboutTest.renderAbout(crBody);
    await tick(); await tick();

    const rows = byClass(crBody, "lumen-about-ver");
    const names = rows.map((r) => byClass(r, "nm")[0].textContent);
    if (names.join(",") !== "slsteam-moon,LuaTools plugin,Lumen,cloudredirect-moon") {
      throw new Error("Expected cloudredirect-moon immediately after Lumen, got: " + names.join(","));
    }
    if (!rows[3].textContent.includes("v2.6.7") || !rows[3].textContent.includes("up to date")) {
      throw new Error("cloudredirect-moon row must display its version and status");
    }
  }

  console.log("test_about_ui: ok");
}

main().catch((err) => { console.error("FAIL:", err.message); process.exit(1); });
