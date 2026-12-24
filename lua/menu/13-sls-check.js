// LM-FRAGMENT "slsteam-moon not loaded" menubar state + diagnostic modal
// LM-FRAGMENT source fragment of lumen_menu, assembled in order into ONE IIFE
// LM-FRAGMENT by boot.lua (read_menu_js). Not a standalone module. See 01-core.js.

  // ── "slsteam-moon is not loaded" warning ─────────────────────────────────────
  // The moment the moon button anchors in the main client shell (Steam finished
  // loading), ask the backend whether SLSsteam.so is actually mapped into the
  // running Steam client. If it isn't, the menubar pill switches to a persistent
  // red warning state ("slsteam-moon is not loaded" with an amber warning icon).
  // Clicking the pill opens Lumen Settings (with the slsteam-moon options locked)
  // and surfaces this modal explaining how to verify the Steam shortcut and
  // offering a one-click Diagnose button to collect logs for a GitHub Issue.

  var SLS_ISSUES_URL = "https://github.com/swwayps/luatools-moon/issues";

  function slsAck(title, body, okLabel) {
    injectStyles();
    var back = document.createElement("div");
    back.className = "lumen-modal-back";
    var card = document.createElement("div");
    card.className = "lumen-modal";
    var t = document.createElement("div");
    t.className = "mt";
    t.textContent = title || "";
    var b = document.createElement("div");
    b.className = "mb";
    b.style.whiteSpace = "pre-line";
    b.textContent = body || "";
    var row = document.createElement("div");
    row.className = "mrow";
    var close = function () { if (back.parentNode) back.remove(); };
    var ok = document.createElement("button");
    ok.type = "button";
    ok.className = "lumen-mbtn primary";
    ok.textContent = okLabel || "OK";
    ok.addEventListener("click", function (e) { e.stopPropagation(); close(); });
    back.addEventListener("click", function (e) { if (e.target === back) close(); });
    row.appendChild(ok);
    card.appendChild(t); card.appendChild(b); card.appendChild(row);
    back.appendChild(card);
    (document.body || document.documentElement).appendChild(back);
  }

  // Kick off diagnostics: the backend opens a terminal running diagnose.sh.
  function runSlsDiagnose() {
    var S = slsStrings();
    call("RunSlsDiagnose", {})
      .then(function (res) {
        var r = JSON.parse(res);
        if (r && r.success) {
          slsAck(S.openedTitle, S.openedBody, S.ok);
        } else {
          var err = (r && r.error) || "";
          var body = /terminal/i.test(err) ? S.noTerm : (S.fail + err);
          slsAck(S.title, body, S.ok);
        }
      })
      .catch(function (e) {
        slsAck(S.title, S.fail + (e && e.message ? e.message : e), S.ok);
      });
  }

  function triggerSlsWarnModal() {
    call("__lumenSlsWarn", {}).catch(function () {
      showSlsWarn();
    });
  }

  // The warning modal itself: warning title, guidance with the Steam wrapper
  // path + GitHub Issues link, and two buttons — "Close" and "Diagnose".
  function showSlsWarn() {
    if (document.getElementById("lumen-sls-warn")) return;
    var S = slsStrings();
    injectStyles();
    var back = document.createElement("div");
    back.id = "lumen-sls-warn";
    back.className = "lumen-modal-back";
    var card = document.createElement("div");
    card.className = "lumen-modal";

    var t = document.createElement("div");
    t.className = "mt lumen-sls-modal-title";
    if (typeof SLS_WARN_TRIANGLE_SVG === "string") {
      var tIcon = document.createElement("span");
      tIcon.className = "lumen-sls-pill-warn";
      tIcon.setAttribute("aria-hidden", "true");
      tIcon.innerHTML = SLS_WARN_TRIANGLE_SVG;
      t.appendChild(tIcon);
    }
    var tText = document.createElement("span");
    tText.textContent = S.title;
    t.appendChild(tText);

    var b1 = document.createElement("div");
    b1.className = "mb";
    b1.style.marginBottom = "10px";
    b1.textContent = S.body1;

    var b2 = document.createElement("div");
    b2.className = "mb";
    b2.style.marginBottom = "10px";
    var p2a = document.createElement("span");
    p2a.textContent = S.body2Prefix || "Make sure the shortcut you used to launch Steam points to ";
    var pathCode = document.createElement("code");
    pathCode.className = "lumen-sls-path";
    pathCode.textContent = S.wrapperPath || "~/.local/share/SLSsteam/path/steam";
    var p2b = document.createElement("span");
    p2b.textContent = S.body2Suffix || ".";
    b2.appendChild(p2a);
    b2.appendChild(pathCode);
    b2.appendChild(p2b);

    var b3 = document.createElement("div");
    b3.className = "mb";
    var p3a = document.createElement("span");
    p3a.textContent = S.body3Prefix || "If you are still having issues or are not sure how to proceed, please click Diagnose and open an ";
    var issuesLink = document.createElement("a");
    issuesLink.className = "lumen-sls-issue-link";
    issuesLink.href = SLS_ISSUES_URL;
    issuesLink.target = "_blank";
    issuesLink.rel = "noopener noreferrer";
    issuesLink.textContent = S.issuesLinkLabel || "Issue on GitHub";
    issuesLink.addEventListener("click", function (e) {
      if (e && typeof e.preventDefault === "function") e.preventDefault();
      call("__lumenOpenExternalUrl", { url: SLS_ISSUES_URL }).catch(function () {});
    });
    var p3b = document.createElement("span");
    p3b.textContent = S.body3Suffix || " with the generated link.";
    b3.appendChild(p3a);
    b3.appendChild(issuesLink);
    b3.appendChild(p3b);

    var row = document.createElement("div");
    row.className = "mrow";
    var onKey = function (e) {
      if (e && e.key === "Escape") {
        if (typeof e.stopPropagation === "function") e.stopPropagation();
        close();
      }
    };
    var close = function () {
      if (typeof document.removeEventListener === "function") {
        document.removeEventListener("keydown", onKey, true);
      }
      if (back.parentNode) back.remove();
    };
    if (typeof document.addEventListener === "function") {
      document.addEventListener("keydown", onKey, true);
    }

    var closeBtn = document.createElement("button");
    closeBtn.type = "button";
    closeBtn.className = "lumen-mbtn";
    closeBtn.textContent = S.close || "Close";
    closeBtn.addEventListener("click", function (e) { e.stopPropagation(); close(); });

    var diagnoseBtn = document.createElement("button");
    diagnoseBtn.type = "button";
    diagnoseBtn.className = "lumen-mbtn primary";
    diagnoseBtn.textContent = S.diagnose || "Diagnose";
    diagnoseBtn.addEventListener("click", function (e) {
      e.stopPropagation();
      close();
      runSlsDiagnose();
    });

    back.addEventListener("click", function (e) { if (e.target === back) close(); });
    row.appendChild(closeBtn); row.appendChild(diagnoseBtn);
    card.appendChild(t); card.appendChild(b1); card.appendChild(b2); card.appendChild(b3); card.appendChild(row);
    back.appendChild(card);
    (document.body || document.documentElement).appendChild(back);
  }

  // One-shot on menubar anchor: ask the backend whether slsteam-moon is loaded.
  // If not loaded, activate the persistent red warning pill (no popup on boot;
  // clicking the pill opens the diagnostic modal + settings overlay).
  function maybeWarnSlsNotLoaded() {
    if (window.__lumenSlsWarned) return;
    window.__lumenSlsWarned = true;
    call("GetSlsLoaded", {})
      .then(function (res) {
        var r = JSON.parse(res);
        if (r && r.success && r.loaded === false) {
          try { window.__lumenSlsLoaded = false; } catch (e) {}
          if (typeof setMoonPillSlsMissing === "function") {
            setMoonPillSlsMissing(true);
          }
        } else if (r && r.success && r.loaded === true) {
          try { window.__lumenSlsLoaded = true; } catch (e) {}
          if (typeof setMoonPillSlsMissing === "function") {
            setMoonPillSlsMissing(false);
          }
        }
      })
      .catch(function () {
        // Backend unreachable — say nothing (can't confirm a problem).
      });
  }

  // Live-introspectable over CDP like the other window.__lumen* helpers.
  try { window.__lumenShowSlsWarn = showSlsWarn; } catch (e) {}
