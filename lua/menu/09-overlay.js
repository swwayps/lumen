// LM-FRAGMENT settings window/overlay (openOverlay) + window.__lumen* exposure
// LM-FRAGMENT source fragment of lumen_menu, assembled in order into ONE IIFE
// LM-FRAGMENT by boot.lua (read_menu_js). Not a standalone module. See 01-core.js.

  var _slsConfigCache = null;

  function openOverlay() {
    if (document.getElementById(OVERLAY_ID)) return;
    injectStyles();
    applyAdaptivePalette();
    var S0 = I18N[pickLang()] || I18N.en;

    var overlay = document.createElement("div");
    overlay.id = OVERLAY_ID;
    overlay.addEventListener("click", function (e) {
      if (e.target === overlay) requestClose();
    });

    var win = document.createElement("div");
    win.className = "lumen-win";

    // sidebar
    var side = document.createElement("div");
    side.className = "lumen-side";
    var sTitle = document.createElement("div");
    sTitle.className = "lumen-side-title";
    sTitle.textContent = "Lumen";
    side.appendChild(sTitle);

    function mkTab(label, svg) {
      var t = document.createElement("div");
      t.className = "lumen-tab";
      var i = document.createElement("span");
      i.className = "ico";
      i.innerHTML = svg;
      var l = document.createElement("span");
      l.textContent = label;
      t.appendChild(i); t.appendChild(l);
      side.appendChild(t);
      return t;
    }
    var tabSls = mkTab("slsteam-moon", MOON_SVG);
    var tabGu = mkTab(guStrings().tab, GU_SVG);
    // Cloud Saves tab only when CloudRedirect is installed (window.__lumenCloud,
    // set by boot.lua). Absent -> the tab isn't created and nothing cloud runs.
    var tabCloud = window.__lumenCloud ? mkTab(cloudStrings().tab, CLOUD_SVG) : null;
    var tabFixes = window.__lumenNoPlugin ? null : mkTab(luaToolsStrings().fixesTab, LUA_TOOLS_FIXES_SVG);
    var tabThemes = mkTab(themeStrings().tab, THEMES_SVG);
    var tabAbout = mkTab(((I18N[pickLang()] || I18N.en).about || I18N.en.about).tab, ABOUT_SVG);
    var sideSpacer = document.createElement("div");
    sideSpacer.className = "lumen-side-spacer";
    side.appendChild(sideSpacer);
    var accountEntry = null, accountName = null, accountCopy = null, accountAvatar = null;
    if (!window.__lumenNoPlugin) {
      accountEntry = document.createElement("button");
      accountEntry.type = "button";
      // Start as "checking", not as "sign in". The auth status is a backend call
      // and at boot it waits its turn behind everything else the open kicked off,
      // so claiming "Sign in to lua.tools" first meant a connected account was
      // told it was signed out for a second before the row corrected itself.
      accountEntry.className = "lumen-account-entry checking";
      accountAvatar = document.createElement("span");
      accountAvatar.className = "lumen-account-avatar";
      var accountSpinner = document.createElement("span");
      accountSpinner.className = "lumen-spin";
      accountAvatar.appendChild(accountSpinner);
      var accountText = document.createElement("span");
      accountName = document.createElement("strong");
      accountName.textContent = "lua.tools";
      accountCopy = document.createElement("small");
      accountCopy.textContent = luaToolsStrings().checking;
      accountText.appendChild(accountName); accountText.appendChild(accountCopy);
      accountEntry.appendChild(accountAvatar); accountEntry.appendChild(accountText);
      side.appendChild(accountEntry);
    }

    // content
    var content = document.createElement("div");
    content.className = "lumen-content";
    var ctop = document.createElement("div");
    ctop.className = "lumen-ctop";
    var h = document.createElement("div");
    h.className = "h";
    var accountBack = document.createElement("button");
    accountBack.type = "button";
    accountBack.className = "lumen-account-back";
    accountBack.innerHTML = LUA_TOOLS_BACK_SVG;
    accountBack.title = luaToolsStrings().back;
    accountBack.setAttribute("aria-label", luaToolsStrings().back);
    accountBack.style.display = "none";
    var x = document.createElement("div");
    x.className = "x";
    x.textContent = "\u2715";
    x.addEventListener("click", requestClose);
    var slsBody, guBody, cloudBody, fixesBody, themesBody, aboutBody, accountBody;

    // Reset-to-defaults button: header-right (slsteam-moon tab only). Two-click
    // confirm so it can't fire by accident; on success the backend returns fresh
    // {schema,values} and we re-render the tab in place.
    var resetBtn = document.createElement("div");
    resetBtn.className = "reset";
    resetBtn.textContent = S0.reset || "Reset to defaults";
    var armed = false, armTimer = null;
    var disarm = function () {
      armed = false;
      if (armTimer) { clearTimeout(armTimer); armTimer = null; }
      resetBtn.classList.remove("confirm");
      resetBtn.textContent = S0.reset || "Reset to defaults";
    };
    resetBtn.addEventListener("click", function () {
      if (!armed) {
        armed = true;
        resetBtn.classList.add("confirm");
        resetBtn.textContent = S0.resetConfirm || "Click again to confirm";
        armTimer = setTimeout(disarm, 3000);
        return;
      }
      disarm();
      call("ResetSlsConfig", {})
        .then(function (res) {
          var cfg = JSON.parse(res);
          if (!cfg || !cfg.success) throw new Error((cfg && cfg.error) || "reset failed");
          _slsConfigCache = cfg;
          renderConfig(slsBody, cfg);
        })
        .catch(function (e) {
          slsBody.textContent = "";
          var err = document.createElement("div");
          err.className = "lumen-err";
          err.textContent = (S0.resetFail || "Reset failed: ") + (e && e.message ? e.message : e);
          slsBody.appendChild(err);
        });
    });

    // Native restart: available with or without the optional LuaTools plugin.
    // Confirmation is explicit because Steam and its open windows will close.
    var restartBtn = document.createElement("div");
    restartBtn.className = "reset lumen-restart";
    restartBtn.textContent = S0.restart || "Restart Steam";
    var restartPending = false;
    restartBtn.addEventListener("click", function () {
      if (restartPending) return;
      showConfirm({
        title: S0.restartTitle || "Restart Steam?",
        body: S0.restartBody || "Steam will close and reopen through slsteam-moon. Continue?",
        declineText: S0.restartCancel || "Cancel",
        confirmText: S0.restartConfirm || "Restart Steam",
        onConfirm: function () {
          if (restartPending) return;
          restartPending = true;
          call("RestartSteam", {})
            .then(function (res) {
              var result = typeof res === "string" ? JSON.parse(res) : res;
              if (!result || !result.success) {
                throw new Error((result && result.error) || "restart failed");
              }
            })
            .catch(function (e) {
              restartPending = false;
              showConfirm({
                title: S0.restartFailTitle || "Could not restart Steam",
                body: (S0.restartFail || "Restart failed: ")
                  + (e && e.message ? e.message : e),
                confirmText: (S0.about && S0.about.ok) || "OK",
              });
            });
        },
      });
    });

    // Clear-stored-versions button: header-right (Game Updates tab only). Drops
    // archived manifests EXCEPT installed/pinned ones; two-click confirm.
    var clearBtn = document.createElement("div");
    clearBtn.className = "reset";
    clearBtn.textContent = guStrings().clearManifests;
    clearBtn.title = guStrings().clearHint;
    clearBtn.style.display = "none";
    _guClearBtnRef = clearBtn;
    var carmed = false, carmTimer = null;
    var cdisarm = function () {
      carmed = false;
      if (carmTimer) { clearTimeout(carmTimer); carmTimer = null; }
      clearBtn.classList.remove("confirm");
      clearBtn.textContent = guStrings().clearManifests;
    };
    clearBtn.addEventListener("click", function () {
      if (!carmed) {
        carmed = true;
        clearBtn.classList.add("confirm");
        clearBtn.textContent = guStrings().clearConfirm;
        carmTimer = setTimeout(cdisarm, 3000);
        return;
      }
      cdisarm();
      call("ClearManifests", {})
        .then(function (res) {
          var r = JSON.parse(res);
          if (!r || !r.success) throw new Error((r && r.error) || "clear failed");
          reloadGameUpdates(guBody);
        })
        .catch(function (e) {
          var er = document.createElement("div");
          er.className = "lumen-err";
          er.textContent = guStrings().clearFail + (e && e.message ? e.message : e);
          guBody.appendChild(er);
        });
    });

    ctop.appendChild(accountBack); ctop.appendChild(h); ctop.appendChild(clearBtn); ctop.appendChild(restartBtn); ctop.appendChild(resetBtn); ctop.appendChild(x);

    content.appendChild(ctop);
    function makePanel(name) {
      var panel = document.createElement("div");
      panel.id = "lumen-panel-" + name;
      panel.className = "lumen-body lumen-tab-panel";
      panel.style.display = "none";
      content.appendChild(panel);
      return panel;
    }
    slsBody = makePanel("sls");
    guBody = makePanel("gu");
    cloudBody = tabCloud ? makePanel("cloud") : null;
    fixesBody = tabFixes ? makePanel("fixes") : null;
    themesBody = makePanel("themes");
    aboutBody = makePanel("about");
    accountBody = accountEntry ? makePanel("account") : null;
    win.appendChild(side);
    win.appendChild(content);
    overlay.appendChild(win);
    (document.body || document.documentElement).appendChild(overlay);

    // Each tab owns a persistent panel and initializes at most once. Async
    // responses can therefore finish in the background without clearing or
    // replacing whichever tab the user is currently viewing.
    var initialized = { sls: false, gu: false, cloud: false, fixes: false, themes: false, about: false, account: false };
    var preloadStarted = false;
    var currentTab = "sls";
    var accountPreviousTab = "sls";

    function updateAccountEntry(status) {
      if (!accountEntry) return;
      var configured = !!(status && status.configured);
      var displayName = configured && status.account && status.account.displayName;
      accountName.textContent = displayName || luaToolsStrings().signIn;
      accountCopy.textContent = configured ? luaToolsStrings().connected : luaToolsStrings().unlock;
      accountEntry.classList.remove("checking");
      accountEntry.classList.toggle("connected", configured);
      accountAvatar.textContent = "";
      var avatarUrl = configured && luaToolsSafeAvatar(status.account && status.account.avatarUrl);
      if (avatarUrl) {
        accountAvatar.classList.remove("branded");
        var image = document.createElement("img"); image.src = avatarUrl; image.alt = "";
        accountAvatar.appendChild(image);
      } else {
        // Marks the avatar as wearing the lua.tools badge, which drops its own rim
        // and fill for as long as the badge is the visible layer.
        accountAvatar.classList.add("branded");
        // With no Discord picture to show, the row rests on the lua.tools mark and
        // trades it for the profile glyph on hover: branding at a glance, and the
        // "this is your account" affordance the moment you aim at the row.
        accountAvatar.appendChild(luaToolsLogoImage("lumen-account-avatar-brand"));
        var glyph = document.createElement("span");
        glyph.className = "lumen-account-avatar-glyph";
        glyph.innerHTML = LUA_TOOLS_USER_SVG;
        accountAvatar.appendChild(glyph);
      }
    }

    function invalidateFixes() {
      if (!fixesBody) return;
      // A login/logout changes what the catalogue returns, so drop the session
      // cache too, otherwise the stale pre-auth view would persist across opens.
      if (typeof invalidateLuaToolsFixesCache === "function") invalidateLuaToolsFixesCache();
      initialized.fixes = false;
      fixesBody.textContent = "";
      if (currentTab === "fixes") ensureTab("fixes");
    }

    // Warming the other tabs is only worth anything while the window is open.
    // The sidecar handles one call at a time, and this round of preloads includes
    // a manifest-archive scan (GetGameUpdates) and a version check that reaches
    // the network (GetAboutVersions). Left running after a close, they held the
    // loop for seconds — so reopening right after closing did nothing until they
    // finished, which read as "the button stopped working".
    function overlayLive() {
      return !!document.getElementById(OVERLAY_ID);
    }

    function preloadRemainingTabs() {
      if (preloadStarted) return;
      preloadStarted = true;
      var cloudWarm = cloudBody ? ensureTab("cloud") : Promise.resolve();
      Promise.resolve(cloudWarm).catch(function (e) { log("preload Cloud Saves", e); })
        .then(function () {
          if (!overlayLive()) return;
          ensureTab("gu");
          ensureTab("about");
        });
    }

    function loadSlsConfig() {
      if (_slsConfigCache) {
        var cachedSnap = JSON.stringify(_slsConfigCache.values || {});
        renderConfig(slsBody, _slsConfigCache);
        preloadRemainingTabs();
        return call("GetSlsConfig", {})
          .then(function (res) {
            var config = JSON.parse(res);
            if (!config || !config.success) return _slsConfigCache;
            _slsConfigCache = config;
            if (JSON.stringify(config.values || {}) !== cachedSnap) {
              renderConfig(slsBody, config);
            }
            return config;
          })
          .catch(function () { return _slsConfigCache; });
      }
      slsBody.textContent = "";
      var slsLoading = typeof lumenLoadingState === "function"
        ? lumenLoadingState(S0.loading || "Loading\u2026")
        : (function () {
            var box = document.createElement("div");
            box.className = "lumen-loading-state";
            var sp = document.createElement("span");
            sp.className = "lumen-spin";
            var tx = document.createElement("span");
            tx.textContent = S0.loading || "Loading\u2026";
            box.appendChild(sp); box.appendChild(tx);
            return box;
          })();
      slsBody.appendChild(slsLoading);
      return call("GetSlsConfig", {})
        .then(function (res) {
          var config = JSON.parse(res);
          if (!config || !config.success) throw new Error((config && config.error) || "load failed");
          _slsConfigCache = config;
          renderConfig(slsBody, config);
          // The lightweight default panel is usable before background work is
          // queued. All remaining panels then warm once and retain their DOM.
          preloadRemainingTabs();
          return config;
        })
        .catch(function (e) {
          slsBody.textContent = "";
          var err = document.createElement("div");
          err.className = "lumen-err";
          err.textContent = "Failed to load slsteam-moon config: " + (e && e.message ? e.message : e);
          slsBody.appendChild(err);
        });
    }

    function ensureTab(which) {
      if (initialized[which]) return initialized[which];
      // Nothing gets queued for a window that is already gone. `initialized`
      // stays false, so the tab loads normally on the next open.
      if (!overlayLive()) return Promise.resolve();
      initialized[which] = true;
      var loading;
      if (which === "sls") loading = loadSlsConfig();
      else if (which === "gu") loading = renderGameUpdates(guBody);
      else if (which === "cloud" && cloudBody) loading = renderCloud(cloudBody);
      else if (which === "fixes" && fixesBody) loading = renderLuaToolsFixes(fixesBody);
      else if (which === "themes") loading = renderThemes(themesBody);
      else if (which === "about") loading = renderAbout(aboutBody);
      else if (which === "account" && accountBody) loading = renderLuaToolsAccount(accountBody, {
        onStatus: updateAccountEntry,
        onAuthChanged: invalidateFixes,
      });
      initialized[which] = Promise.resolve(loading);
      return initialized[which];
    }

    // Tab switching: update active state, header title, reset-button visibility,
    // then render the tab's body.
    function selectTab(which) {
      currentTab = which;
      disarm();
      cdisarm();
      tabSls.classList.toggle("active", which === "sls");
      tabGu.classList.toggle("active", which === "gu");
      if (tabCloud) tabCloud.classList.toggle("active", which === "cloud");
      if (tabFixes) tabFixes.classList.toggle("active", which === "fixes");
      tabThemes.classList.toggle("active", which === "themes");
      tabAbout.classList.toggle("active", which === "about");
      if (accountEntry) accountEntry.classList.toggle("active", which === "account");
      guSetTabActive(which === "gu");
      slsBody.style.display = which === "sls" ? "block" : "none";
      guBody.style.display = which === "gu" ? "block" : "none";
      if (cloudBody) cloudBody.style.display = which === "cloud" ? "block" : "none";
      if (fixesBody) fixesBody.style.display = which === "fixes" ? "block" : "none";
      if (themesBody) themesBody.style.display = which === "themes" ? "block" : "none";
      aboutBody.style.display = which === "about" ? "block" : "none";
      if (accountBody) accountBody.style.display = which === "account" ? "block" : "none";
      var warm = !!initialized[which];
      ensureTab(which);
      // The panel keeps its DOM, so coming back to an already-loaded Game
      // Updates tab shows it instantly; confirm the list against disk in the
      // background so a game added meanwhile (LuaTools, the Fixes menu) appears
      // without the user having to reopen the overlay.
      if (which === "gu" && warm) revalidateGameUpdates();
      if (which === "sls" && warm && typeof revalidateHubcapKey === "function") revalidateHubcapKey();
      accountBack.style.display = which === "account" ? "inline-flex" : "none";
      if (which === "gu") {
        h.textContent = "";
        var gt = document.createElement("span");
        gt.textContent = guStrings().title;
        h.appendChild(gt);
        resetBtn.style.display = "none";
        restartBtn.style.display = "none";
      } else if (which === "cloud") {
        h.textContent = cloudStrings().title;
        resetBtn.style.display = "none";
        restartBtn.style.display = "none";
        clearBtn.style.display = "none";
      } else if (which === "fixes") {
        h.textContent = luaToolsStrings().fixesTab;
        resetBtn.style.display = "none";
        restartBtn.style.display = "none";
        clearBtn.style.display = "none";
      } else if (which === "themes") {
        h.textContent = "";
        var tt = document.createElement("span");
        tt.textContent = themeStrings().title;
        var texp = document.createElement("span");
        texp.className = "lumen-exp";
        texp.textContent = themeStrings().experimental;
        h.appendChild(tt);
        h.appendChild(texp);
        resetBtn.style.display = "none";
        restartBtn.style.display = "none";
        clearBtn.style.display = "none";
      } else if (which === "about") {
        h.textContent = ((I18N[pickLang()] || I18N.en).about || I18N.en.about).title;
        resetBtn.style.display = "none";
        restartBtn.style.display = "none";
        clearBtn.style.display = "none";
      } else if (which === "account") {
        h.textContent = "";
        var accountTitle = document.createElement("span");
        accountTitle.className = "lumen-account-title";
        accountTitle.appendChild(luaToolsLogoImage("lumen-account-title-mark"));
        var accountTitleText = document.createElement("span");
        accountTitleText.textContent = luaToolsStrings().accountTitle;
        accountTitle.appendChild(accountTitleText);
        h.appendChild(accountTitle);
        resetBtn.style.display = "none";
        restartBtn.style.display = "none";
        clearBtn.style.display = "none";
      } else {
        h.textContent = "slsteam-moon";
        resetBtn.style.display = "";
        restartBtn.style.display = "";
        clearBtn.style.display = "none";
      }
    }
    tabSls.addEventListener("click", function () { selectTab("sls"); });
    tabGu.addEventListener("click", function () { selectTab("gu"); });
    if (tabCloud) tabCloud.addEventListener("click", function () { selectTab("cloud"); });
    if (tabFixes) tabFixes.addEventListener("click", function () { selectTab("fixes"); });
    tabThemes.addEventListener("click", function () { selectTab("themes"); });
    tabAbout.addEventListener("click", function () { selectTab("about"); });
    if (accountEntry) accountEntry.addEventListener("click", function () {
      if (currentTab !== "account") accountPreviousTab = currentTab;
      selectTab("account");
    });
    accountBack.addEventListener("click", function () { selectTab(accountPreviousTab); });
    var requestedTab = window.__lumenSettingsInitialTab;
    window.__lumenSettingsInitialTab = null;
    // A live theme apply restarts the JS context; sessionStorage survives it and
    // brings the user back to the Themes tab. The account deep-link takes priority.
    var returnTab = null;
    try { returnTab = sessionStorage.getItem("lumen-return-tab"); sessionStorage.removeItem("lumen-return-tab"); } catch (e) {}
    selectTab(requestedTab === "account" && accountBody ? "account"
      : (returnTab === "themes" ? "themes" : "sls"));
    if (accountEntry) {
      if (typeof _luaToolsAuthStatusCache !== "undefined" && _luaToolsAuthStatusCache) {
        updateAccountEntry(_luaToolsAuthStatusCache);
      }
      call("GetLuaToolsAuthStatus", {}).then(luaToolsParse).then(function (status) {
        if (status && status.success && typeof _luaToolsAuthStatusCache !== "undefined") {
          _luaToolsAuthStatusCache = status;
        }
        updateAccountEntry(status);
      }).catch(function () {});
    }

    var onKey = function (e) {
      if (e.key === "Escape") { requestClose(); }
    };
    _escHandler = onKey;
    document.addEventListener("keydown", onKey, true);
    // Gamepad UI: register the window with Steam's own focus navigation so the
    // D-pad walks the tabs and controls instead of the library behind it.
    // Guarded because unit tests load this fragment without 04-overlay-helpers.
    if (typeof setSettingsFocusTrap === "function") {
      setSettingsFocusTrap(overlay, requestClose);
    }
  }

  // ── Post-update changelog modal (strict DOM rendering, zero innerHTML) ──────
  function appendChangelogInline(parent, text) {
    var re = /(`[^`]+`|\*\*[^*]+\*\*)/g;
    var last = 0, m;
    while ((m = re.exec(text)) !== null) {
      if (m.index > last) {
        parent.appendChild(document.createTextNode(text.slice(last, m.index)));
      }
      var token = m[0];
      if (token.charAt(0) === "`") {
        var code = document.createElement("code");
        code.textContent = token.slice(1, -1);
        parent.appendChild(code);
      } else {
        var strong = document.createElement("strong");
        strong.textContent = token.slice(2, -2);
        parent.appendChild(strong);
      }
      last = m.index + token.length;
    }
    if (last < text.length) {
      parent.appendChild(document.createTextNode(text.slice(last)));
    }
  }

  function renderChangelogMarkdown(container, text) {
    var lines = String(text || "").replace(/\r\n?/g, "\n").split("\n");
    var ul = null;
    for (var i = 0; i < lines.length; i++) {
      var trimmed = lines[i].trim();
      if (!trimmed) {
        ul = null;
        continue;
      }
      var hMatch = trimmed.match(/^#{1,3}\s+(.*)$/);
      if (hMatch) {
        ul = null;
        var hEl = document.createElement("div");
        hEl.className = "lumen-cl-h";
        appendChangelogInline(hEl, hMatch[1]);
        container.appendChild(hEl);
        continue;
      }
      var liMatch = trimmed.match(/^[-*]\s+(.*)$/);
      if (liMatch) {
        if (!ul) {
          ul = document.createElement("ul");
          ul.className = "lumen-cl-ul";
          container.appendChild(ul);
        }
        var li = document.createElement("li");
        appendChangelogInline(li, liMatch[1]);
        ul.appendChild(li);
        continue;
      }
      ul = null;
      var p = document.createElement("p");
      p.className = "lumen-cl-p";
      appendChangelogInline(p, trimmed);
      container.appendChild(p);
    }
  }

  function mountChangelogModal(items) {
    if (!Array.isArray(items) || !items.length) return;
    if (document.getElementById("lumen-changelog-modal")) return;
    var S = typeof changelogStrings === "function"
      ? changelogStrings()
      : { title: "What's new", subtitle: "Your Lumen stack was updated.", dismiss: "Got it", noNotes: "Updated to the latest release." };
    if (typeof injectStyles === "function") injectStyles();
    if (typeof applyAdaptivePalette === "function") applyAdaptivePalette();

    var back = document.createElement("div");
    back.id = "lumen-changelog-modal";
    back.className = "lumen-modal-back";
    var card = document.createElement("div");
    card.className = "lumen-modal lumen-cl-modal";
    card.setAttribute("role", "dialog");
    card.setAttribute("aria-modal", "true");

    var title = document.createElement("div");
    title.className = "mt";
    title.textContent = S.title;
    card.appendChild(title);

    if (S.subtitle) {
      var sub = document.createElement("div");
      sub.className = "lumen-cl-sub";
      sub.textContent = S.subtitle;
      card.appendChild(sub);
    }

    var body = document.createElement("div");
    body.className = "lumen-cl-body";
    body.setAttribute("tabindex", "0");

    for (var i = 0; i < items.length; i++) {
      var item = items[i] || {};
      var sec = document.createElement("div");
      sec.className = "lumen-cl-comp";

      var head = document.createElement("div");
      head.className = "lumen-cl-comp-head";
      var name = document.createElement("div");
      name.className = "lumen-cl-comp-name";
      name.textContent = item.name || item.key || "";
      head.appendChild(name);

      var verText = "";
      if (item.from && item.to && item.from !== item.to) {
        verText = item.from + " \u2192 " + item.to;
      } else {
        verText = item.to || item.from || "";
      }
      if (verText) {
        var ver = document.createElement("span");
        ver.className = "lumen-cl-ver";
        ver.textContent = verText;
        head.appendChild(ver);
      }
      sec.appendChild(head);

      var notes = document.createElement("div");
      notes.className = "lumen-cl-notes";
      renderChangelogMarkdown(notes, (item.notes && String(item.notes).trim()) || S.noNotes);
      sec.appendChild(notes);
      body.appendChild(sec);
    }
    card.appendChild(body);

    var row = document.createElement("div");
    row.className = "mrow";
    var closed = false;
    var releaseFocus = null;
    var onKey = function (e) {
      if (e.key === "Escape") {
        if (typeof e.preventDefault === "function") e.preventDefault();
        dismiss();
      }
    };
    function dismiss() {
      if (closed) return;
      closed = true;
      if (releaseFocus) { try { releaseFocus(); } catch (_) {} releaseFocus = null; }
      if (typeof document.removeEventListener === "function") {
        document.removeEventListener("keydown", onKey, true);
      }
      if (back.parentNode) back.remove();
      call("AckPendingChangelog", {}).catch(function () {});
    }

    var ok = document.createElement("button");
    ok.type = "button";
    ok.className = "lumen-mbtn primary focusable";
    ok.textContent = S.dismiss || "Got it";
    ok.addEventListener("click", function (e) {
      if (e && typeof e.stopPropagation === "function") e.stopPropagation();
      dismiss();
    });
    back.addEventListener("click", function (e) { if (e && e.target === back) dismiss(); });
    row.appendChild(ok);
    card.appendChild(row);
    back.appendChild(card);
    (document.body || document.documentElement).appendChild(back);
    if (typeof document.addEventListener === "function") {
      document.addEventListener("keydown", onKey, true);
    }
    if (typeof trapModalFocus === "function") {
      releaseFocus = trapModalFocus(back, dismiss);
    }
  }

  function showChangelogModal(items) {
    if (Array.isArray(items) && items.length) {
      mountChangelogModal(items);
      return;
    }
    call("GetPendingChangelog", { json: JSON.stringify({ lang: pickLang() }) })
      .then(function (res) {
        var r = typeof res === "string" ? JSON.parse(res) : res;
        if (r && r.pending === true && Array.isArray(r.items) && r.items.length) {
          mountChangelogModal(r.items);
        }
      })
      .catch(function () {});
  }

  function maybeShowChangelog() {
    if (window.__lumenChangelogChecked) return;
    window.__lumenChangelogChecked = true;
    var attempts = 0;
    var MAX_CL_ATTEMPTS = 20;
    function scheduleRetry() {
      attempts++;
      if (attempts < MAX_CL_ATTEMPTS) setTimeout(poll, 1000);
    }
    function browserRouteActive() {
      if (window.__lumenWebviewVisible === true) return true;
      if (typeof getMainWindowRoute === "function") {
        var route = getMainWindowRoute();
        if (route && route.isBrowser === true) return true;
      }
      return false;
    }
    function poll() {
      call("GetPendingChangelog", { json: JSON.stringify({ lang: pickLang() }) })
        .then(function (res) {
          var r = typeof res === "string" ? JSON.parse(res) : res;
          if (!r || r.success === false) return;
          if (r.loading === true) {
            scheduleRetry();
            return;
          }
          if (r.pending === true && Array.isArray(r.items) && r.items.length) {
            call("__lumenChangelog", {})
              .then(function (relayRes) {
                var rr = typeof relayRes === "string" ? JSON.parse(relayRes) : relayRes;
                if (rr && rr.ok === false) {
                  scheduleRetry();
                }
              })
              .catch(function () {
                if (!browserRouteActive()) {
                  showChangelogModal(r.items);
                } else {
                  scheduleRetry();
                }
              });
          }
        })
        .catch(function () {});
    }
    poll();
  }

  // Exposed so the sidecar (injector State:broadcast_overlay) can open/close the
  // overlay. The injector decides WHICH context renders it: the active store/
  // community web view if one is on top, otherwise the shell window (where the
  // library/home content itself lives). So this just opens locally on request;
  // the shell is told to open only when no web view is covering its content.
  window.__lumenOpenOverlay = openOverlay;
  window.__lumenCloseOverlay = closeOverlay;
  window.__lumenShowChangelog = showChangelogModal;
  window.__lumenOpenLuaToolsAccount = function () {
    window.__lumenSettingsInitialTab = "account";
    openOverlay();
  };
