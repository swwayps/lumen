"use strict";
const fs = require("fs");
const source = fs.readFileSync("lua/menu/14-themes-tab.js", "utf8");

function check(condition, message) {
  if (!condition) { console.error("FAIL: " + message); process.exit(1); }
}

check(source.includes('reload:true'),
  "every applyThemeConfig transaction explicitly stages a reload build");
check(source.includes('if(cfg.active){applyThemeConfig({enabled:on},body)'),
  "Enable themes reloads when a previously selected theme exists");
const busy = source.indexOf("showThemeApplying(body)");
const transaction = source.indexOf('themeCall("LumenThemesSetConfig",transaction)');
check(busy >= 0 && transaction >= 0 && busy < transaction,
  "theme switching blocks the UI before the potentially slow theme build starts");
check(source.includes('classList.add("lumen-theme-busy")'),
  "theme switching exposes an immediate visible busy state");
check(source.includes("if(themeApplying)return Promise.resolve()"),
  "applyThemeConfig serializes overlapping theme switch clicks");

// Behavioral test: rapid overlapping applyThemeConfig calls only issue one
// LumenThemesSetConfig transaction, and a failed/rejected reload releases the lock.
const vm = require("vm");
(async function () {
  const calls = [];
  let resolveSetConfig;
  const body = { textContent: "", appendChild() {} };
  const overlay = { classList: { add() {}, remove() {} } };
  const ctx = {
    document: {
      createElement: () => ({ className: "", textContent: "", appendChild() {} }),
      getElementById: (id) => (id === "lumen-overlay" ? overlay : null),
    },
    sessionStorage: { setItem() {} },
    OVERLAY_ID: "lumen-overlay",
    pickLang: () => "en",
    call: (fn, args) => {
      calls.push({ fn, args });
      if (fn === "LumenThemesSetConfig") {
        return new Promise((resolve) => { resolveSetConfig = resolve; });
      }
      if (fn === "__lumenRestartJSContext") {
        return Promise.resolve(JSON.stringify({ ok: false }));
      }
      return Promise.resolve(JSON.stringify({ success: true }));
    },
    Promise,
    JSON,
    Object,
  };
  vm.createContext(ctx);
  vm.runInContext(source, ctx, { filename: "14-themes-tab.js" });

  const p1 = ctx.applyThemeConfig({ active: "Material-Theme" }, body);
  const p2 = ctx.applyThemeConfig({ active: "Steam" }, body);
  await p2;
  check(calls.length === 1 && calls[0].fn === "LumenThemesSetConfig",
    "overlapping second applyThemeConfig is ignored while first switch is in flight");
  resolveSetConfig(JSON.stringify({ success: true }));
  await p1;
  check(calls.length === 2 && calls[1].fn === "__lumenRestartJSContext",
    "first switch completes with __lumenRestartJSContext");

  // Because __lumenRestartJSContext returned ok:false, the lock must release so a retry works.
  const p3 = ctx.applyThemeConfig({ active: "Steam" }, body);
  check(calls.length === 3 && calls[2].fn === "LumenThemesSetConfig",
    "failed reload releases themeApplying lock for subsequent switches");
  resolveSetConfig(JSON.stringify({ success: true }));
  await p3;

  console.log("test_theme_transition: ok");
})().catch((err) => {
  console.error(err);
  process.exit(1);
});
