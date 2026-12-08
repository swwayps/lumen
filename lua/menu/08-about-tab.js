// LM-FRAGMENT About tab (renderAbout): versions + Reload All + Update All
// LM-FRAGMENT source fragment of lumen_menu, assembled in order into ONE IIFE
// LM-FRAGMENT by boot.lua (read_menu_js). Not a standalone module. See 01-core.js.

  // Session cache for GetAboutVersions so reopening the About tab renders
  // immediately without flashing spinners, then revalidates quietly in the
  // background.
  var _aboutVersionsCache = null;

  // The About tab: shows the installed vs latest release of each of the three
  // stack components (slsteam-moon / Lumen / LuaTools plugin) and an "Update
  // All" that opens a terminal running the installer. Versions come from
  // GetAboutVersions (releases are canonical; the installer stamps the tag).
  function renderAbout(body) {
    var S = (I18N[pickLang()] || I18N.en).about || I18N.en.about;
    body.textContent = "";

    var intro = document.createElement("div");
    intro.className = "lumen-about-intro";
    intro.textContent = S.intro;
    body.appendChild(intro);

    // ── versions list ────────────────────────────────────────────────────────
    // Render the three component rows INSTANTLY (names are known client-side),
    // each showing a loading spinner where the version line and the state pill
    // go. The single GetAboutVersions RPC (installed from versions.json + latest
    // from the releases API) fills them in when it resolves — nothing waits on
    // the network to draw the list.
    var list = document.createElement("div");
    body.appendChild(list);

    // Serialize preference writes. Update All waits for this chain so a quick
    // channel change followed by an immediate update cannot use stale values.
    var pendingChannelSave = Promise.resolve();
    function saveChannel(channel) {
      var job = pendingChannelSave.catch(function () {}).then(function () {
        return call("SetAboutChannel", {
          json: JSON.stringify({ channel: channel }),
        });
      }).then(function (res) {
        var data = typeof res === "string" ? JSON.parse(res) : res;
        if (!data || !data.success) {
          throw new Error((data && data.error) || "save failed");
        }
        return data;
      });
      pendingChannelSave = job.catch(function () {});
      return job;
    }

    var COMPS = [
      { key: "slsteam_moon", name: "slsteam-moon" },
      { key: "plugin", name: "LuaTools plugin" },
      { key: "lumen", name: "Lumen" },
    ];
    // A --noplugin install ships no LuaTools plugin, so drop its row (boot.lua
    // sets window.__lumenNoPlugin, and GetAboutVersions omits it too).
    if (window.__lumenNoPlugin) {
      COMPS = COMPS.filter(function (c) { return c.key !== "plugin"; });
    }
    var rowsByKey = {};
    COMPS.forEach(function (c) {
      var row = versionRow(c.name, S);
      rowsByKey[c.key] = row;
      list.appendChild(row.el);
    });

    function applyVersionsData(data) {
      var got = {};
      (data.components || []).forEach(function (c) { got[c.key] = c; });
      COMPS.forEach(function (c) {
        var row = rowsByKey[c.key];
        if (!row) return;
        if (got[c.key]) row.fill(got[c.key]);
        else row.fail();
      });
      var betaAvailable = typeof data.betaAvailable === "boolean"
        ? data.betaAvailable
        : (data.components || []).some(function (c) { return !!(c && c.betaAvailable); });
      channelCard.fill(data.channel, betaAvailable);
    }

    function loadVersions(opts) {
      var background = !!(opts && opts.background);
      return call("GetAboutVersions", {}).then(function (res) {
        var data = typeof res === "string" ? JSON.parse(res) : res;
        if (!data || !data.success) throw new Error((data && data.error) || "load failed");
        _aboutVersionsCache = data;
        applyVersionsData(data);
        return data;
      })
      .catch(function (e) {
        log("GetAboutVersions", e);
        if (background && _aboutVersionsCache) return;
        COMPS.forEach(function (c) { if (rowsByKey[c.key]) rowsByKey[c.key].fail(); });
        channelCard.fail();
      });
    }

    function retryVersions() {
      COMPS.forEach(function (c) {
        if (rowsByKey[c.key] && typeof rowsByKey[c.key].setLoading === "function") {
          rowsByKey[c.key].setLoading();
        }
      });
      return loadVersions();
    }

    function previewChannel(channel) {
      COMPS.forEach(function (c) {
        if (rowsByKey[c.key]) rowsByKey[c.key].preview(channel);
      });
    }

    // ── actions ──────────────────────────────────────────────────────────────
    var actions = document.createElement("div");
    actions.className = "lumen-about-actions";

    var channelCard = channelAction(S, saveChannel, loadVersions, previewChannel, retryVersions);
    actions.appendChild(channelCard.el);

    actions.appendChild(actionRow(S.uninstallTitle, S.uninstallDesc, S.uninstallBtn, {
      btnClass: "danger",
      onConfirmed: function (btn) {
        showConfirm({
          title: S.uninstallConfirmTitle || S.uninstallTitle,
          body: S.uninstallConfirmBody || S.uninstallDesc,
          declineText: S.uninstallCancelBtn || "Cancel",
          confirmText: S.uninstallConfirmBtn || S.uninstallBtn,
          onConfirm: function () {
            btn.classList.add("busy");
            call("UninstallAll", {})
              .then(function (res) {
                btn.classList.remove("busy");
                var r = typeof res === "string" ? JSON.parse(res) : res;
                if (r && r.launched) {
                  aboutModal(S.uninstallOpenedTitle, S.uninstallOpenedBody, S.ok);
                } else if (r && r.command) {
                  aboutModal(S.uninstallTitle, S.uninstallNoTerm, S.ok);
                } else {
                  var msg = r && r.error ? String(r.error) : "";
                  if (msg.indexOf("No terminal") !== -1) {
                    aboutModal(S.uninstallTitle, S.uninstallNoTerm, S.ok);
                  } else {
                    aboutModal(S.uninstallTitle, S.uninstallFail + msg, S.ok);
                  }
                }
              })
              .catch(function (e) {
                btn.classList.remove("busy");
                log("UninstallAll", e);
                aboutModal(S.uninstallTitle, S.uninstallFail + (e && e.message ? e.message : e), S.ok);
              });
          },
        });
      },
    }));

    actions.appendChild(actionRow(S.updateTitle, S.updateDesc, S.updateBtn, {
      onConfirmed: function (btn) {
        btn.classList.add("busy");
        pendingChannelSave.then(function () { return call("UpdateAll", {}); })
          .then(function (res) {
            btn.classList.remove("busy");
            var r = typeof res === "string" ? JSON.parse(res) : res;
            if (r && r.success) {
              aboutModal(S.updateOpenedTitle, S.updateOpenedBody, S.ok);
            } else {
              var msg = r && r.error ? String(r.error) : "";
              // A missing terminal returns a specific error; show the manual
              // command in that case, otherwise the generic failure.
              if (msg.indexOf("No terminal") !== -1) {
                aboutModal(S.updateTitle, S.updateNoTerm, S.ok);
              } else {
                aboutModal(S.updateTitle, S.updateFail + msg, S.ok);
              }
            }
          })
          .catch(function (e) {
            btn.classList.remove("busy");
            log("UpdateAll", e);
            aboutModal(S.updateTitle, S.updateFail + (e && e.message ? e.message : e), S.ok);
          });
      },
    }));

    body.appendChild(actions);
    var loadPromise;
    if (_aboutVersionsCache) {
      applyVersionsData(_aboutVersionsCache);
      loadPromise = loadVersions({ background: true });
    } else {
      loadPromise = loadVersions();
    }

    // ── credit ─────────────────────────────────────────────────────────────
    var credit = document.createElement("div");
    credit.className = "lumen-about-credit";
    credit.textContent = "by SWay";
    body.appendChild(credit);
    return loadPromise;
  }

  // One version row, rendered in a LOADING state first: name + a spinner where
  // the version line goes + a spinner where the state pill goes. Returns
  // { el, fill(c), fail() }: fill() swaps the spinners for the real version text
  // and state pill once GetAboutVersions resolves; fail() shows an unknown state.
  function versionRow(name, S) {
    var row = document.createElement("div");
    row.className = "lumen-about-ver";

    var left = document.createElement("div");
    left.style.cssText = "flex:1;min-width:0;";
    var nm = document.createElement("div");
    nm.className = "nm";
    nm.textContent = name;
    left.appendChild(nm);
    var channelHost = document.createElement("div");
    channelHost.className = "lumen-channel-host";
    left.appendChild(channelHost);
    var vv = document.createElement("div");
    vv.className = "vv";
    left.appendChild(vv);
    row.appendChild(left);

    var right = document.createElement("span");
    right.className = "lumen-about-right";
    row.appendChild(right);
    var component = null;

    function setLoading() {
      component = null;
      channelHost.textContent = "";
      var pillSkel = document.createElement("span");
      pillSkel.className = "lumen-skel lumen-skel-pill";
      pillSkel.setAttribute("aria-hidden", "true");
      channelHost.appendChild(pillSkel);
      vv.textContent = "";
      var lineSkel = document.createElement("span");
      lineSkel.className = "lumen-skel lumen-skel-line";
      lineSkel.setAttribute("aria-hidden", "true");
      vv.appendChild(lineSkel);
      right.textContent = "";
      right.appendChild(spinnerEl());
    }
    setLoading();

    function setPill(state) {
      right.textContent = "";
      var pill = document.createElement("span");
      pill.className = "lumen-about-state " +
        (state === "current" ? "cur" : state === "update" ? "upd" : "unk");
      pill.textContent = state === "current" ? S.upToDate
        : state === "update" ? S.updateAvailable : S.unknown;
      right.appendChild(pill);
    }

    function fill(c) {
      component = c;
      // Each side reads "<tag> (<build date> · <asset #id>)". The asset id is
      // the canonical per-upload identifier, so when a release is re-cut under
      // the SAME tag (date unchanged too) the ids still differ — making the
      // "update available" pill explainable instead of "v2.6 vs v2.6, why?".
      var side = function (tag, build, asset) {
        var s = tag && tag !== "" ? tag : S.unknown;
        var paren = [];
        if (build) paren.push(build);
        if (asset) paren.push(asset);
        if (paren.length) s += " (" + paren.join(" \u00b7 ") + ")";
        return s;
      };
      var inst = side(c.installed, c.installedBuild, c.installedAsset);
      var latest = side(c.latest, c.latestBuild, c.latestAsset);
      vv.textContent = S.installed + ": " + inst + "  \u00b7  " + S.latest + ": " + latest;
      preview(c.channel);
    }

    function fail() {
      if (component) return;
      vv.textContent = S.installed + ": " + S.unknown + "  \u00b7  " + S.latest + ": " + S.unknown;
      setPill("unknown");
      channelHost.textContent = "";
    }

    function renderChannel(channel) {
      channelHost.textContent = "";
      var indicator = document.createElement("span");
      indicator.className = "lumen-channel single";
      indicator.textContent = channel === "beta" ? S.beta : S.stable;
      channelHost.appendChild(indicator);
    }

    function preview(requested) {
      if (!component) return;
      var effective = requested === "beta" && component.betaAvailable ? "beta" : "stable";
      var states = component.channelStates || {};
      renderChannel(effective);
      setPill(states[effective] || component.state);
    }

    return { el: row, fill: fill, fail: fail, preview: preview, setLoading: setLoading };
  }

  // Global Stable/Beta preference card. The backend persists the same requested
  // channel for all components; the non-interactive indicators above continue
  // to show each component's effective channel after Stable fallback.
  function channelAction(S, saveChannel, refresh, preview, onRetry) {
    var row = document.createElement("div");
    row.className = "lumen-about-act";

    var txt = document.createElement("div");
    txt.className = "txt";
    var title = document.createElement("div");
    title.className = "at";
    title.textContent = S.channelTitle;
    var desc = document.createElement("div");
    desc.className = "ad";
    desc.textContent = S.channelDesc;
    txt.appendChild(title);
    txt.appendChild(desc);
    row.appendChild(txt);

    var host = document.createElement("div");
    host.className = "lumen-channel-card-control";
    var control = document.createElement("div");
    control.className = "lumen-channel";
    control.setAttribute("role", "group");
    control.setAttribute("aria-label", S.channelTitle);
    var error = document.createElement("div");
    error.className = "lumen-channel-error";
    error.setAttribute("aria-live", "polite");
    host.appendChild(control);
    host.appendChild(error);
    row.appendChild(host);

    var loadingEl = document.createElement("span");
    loadingEl.className = "lumen-channel-loading";
    loadingEl.appendChild(spinnerEl());
    var loadingLabel = document.createElement("span");
    loadingLabel.textContent = S.channelChecking || S.checking || "Checking\u2026";
    loadingEl.appendChild(loadingLabel);

    var retryBtn = document.createElement("button");
    retryBtn.type = "button";
    retryBtn.className = "lumen-channel-retry";
    retryBtn.textContent = S.retry || "Retry";
    retryBtn.addEventListener("click", function () {
      if (loaded) return;
      failed = false;
      sync();
      if (typeof onRetry === "function") onRetry();
      else refresh();
    });

    var current = null;
    var betaAvailable = false;
    var loaded = false;
    var failed = false;
    var options = [];
    function sync() {
      if (!loaded) {
        control.classList.remove("single-only");
        if (typeof control.removeAttribute === "function") control.removeAttribute("data-channel");
        options.forEach(function (btn) {
          btn.style.display = "none";
          btn.disabled = true;
          btn.classList.remove("active");
          btn.setAttribute("aria-pressed", "false");
        });
        if (failed) {
          control.classList.remove("is-loading");
          control.classList.add("is-error");
          control.setAttribute("aria-busy", "false");
          desc.textContent = S.channelUnavailable || S.channelDesc;
          if (loadingEl.parentNode) loadingEl.remove();
          if (!retryBtn.parentNode) control.appendChild(retryBtn);
        } else {
          control.classList.remove("is-error");
          control.classList.add("is-loading");
          control.setAttribute("aria-busy", "true");
          desc.textContent = S.channelDesc;
          if (retryBtn.parentNode) retryBtn.remove();
          if (!loadingEl.parentNode) control.appendChild(loadingEl);
        }
        return;
      }

      control.classList.remove("is-loading", "is-error");
      if (loadingEl.parentNode) loadingEl.remove();
      if (retryBtn.parentNode) retryBtn.remove();
      if (!control.classList.contains("busy")) {
        control.setAttribute("aria-busy", "false");
      }
      var effective = betaAvailable ? current : "stable";
      control.setAttribute("data-channel", effective);
      control.classList[betaAvailable ? "remove" : "add"]("single-only");
      desc.textContent = betaAvailable
        ? S.channelDesc
        : (S.channelDescStableOnly || S.channelDesc);
      options.forEach(function (btn) {
        var isBeta = btn.getAttribute("data-channel") === "beta";
        var active = btn.getAttribute("data-channel") === effective;
        btn.classList[active ? "add" : "remove"]("active");
        btn.setAttribute("aria-pressed", active ? "true" : "false");
        if (isBeta) {
          btn.style.display = betaAvailable ? "" : "none";
          btn.disabled = !betaAvailable;
        } else {
          btn.style.display = "";
          btn.disabled = !betaAvailable;
        }
      });
    }
    [
      { value: "stable", label: S.stable },
      { value: "beta", label: S.beta },
    ].forEach(function (opt) {
      var btn = document.createElement("button");
      btn.type = "button";
      btn.className = "lumen-channel-option";
      btn.textContent = opt.label;
      btn.setAttribute("data-channel", opt.value);
      btn.addEventListener("click", function () {
        if (!loaded || !betaAvailable || control.classList.contains("busy") || current === opt.value) return;
        var previous = current;
        current = opt.value;
        sync();
        preview(current);
        error.textContent = "";
        control.classList.add("busy");
        control.setAttribute("aria-busy", "true");
        saveChannel(opt.value).then(function () {
          return refresh();
        }).catch(function (e) {
          current = previous;
          sync();
          preview(previous);
          error.textContent = S.channelSaveFail +
            (e && e.message ? e.message : String(e));
        }).then(function () {
          control.classList.remove("busy");
          control.setAttribute("aria-busy", "false");
        });
      });
      options.push(btn);
      control.appendChild(btn);
    });
    sync();

    return {
      el: row,
      fill: function (channel, hasBeta) {
        loaded = true;
        failed = false;
        betaAvailable = hasBeta === true;
        current = (channel === "beta" && betaAvailable) ? "beta" : "stable";
        sync();
      },
      fail: function () {
        control.classList.remove("busy");
        control.setAttribute("aria-busy", "false");
        if (!loaded) {
          failed = true;
          sync();
        }
      },
    };
  }

  // A small rotating loading spinner element.
  function spinnerEl() {
    var s = document.createElement("span");
    s.className = "lumen-spin";
    return s;
  }

  // One action card: title + description + a button. When `confirmLabel` is
  // given the button is two-click (arm -> confirm) so a live reload can't fire
  // by accident; otherwise it acts on the first click. `onConfirmed(btn)` runs
  // when the action is triggered.
  function actionRow(title, desc, btnLabel, opts) {
    opts = opts || {};
    var row = document.createElement("div");
    row.className = "lumen-about-act";

    var txt = document.createElement("div");
    txt.className = "txt";
    var at = document.createElement("div");
    at.className = "at";
    at.textContent = title;
    var ad = document.createElement("div");
    ad.className = "ad";
    ad.textContent = desc;
    txt.appendChild(at); txt.appendChild(ad);
    row.appendChild(txt);

    var btn = document.createElement("div");
    btn.className = "lumen-about-btn" + (opts.btnClass ? " " + opts.btnClass : "");
    btn.textContent = btnLabel;

    if (opts.confirmLabel) {
      var armed = false, armTimer = null;
      var disarm = function () {
        armed = false;
        if (armTimer) { clearTimeout(armTimer); armTimer = null; }
        btn.classList.remove("confirm");
        btn.textContent = btnLabel;
      };
      btn.addEventListener("click", function () {
        if (btn.classList.contains("busy")) return;
        if (!armed) {
          armed = true;
          btn.classList.add("confirm");
          btn.textContent = opts.confirmLabel;
          armTimer = setTimeout(disarm, 3000);
          return;
        }
        disarm();
        opts.onConfirmed(btn);
      });
    } else {
      btn.addEventListener("click", function () {
        if (btn.classList.contains("busy")) return;
        opts.onConfirmed(btn);
      });
    }
    row.appendChild(btn);
    return row;
  }

  // A small info modal (reusing the validate-prompt modal styling) with a single
  // OK button. Body may contain newlines (pre-wrapped).
  function aboutModal(title, bodyText, okLabel) {
    var back = document.createElement("div");
    back.className = "lumen-modal-back";
    var modal = document.createElement("div");
    modal.className = "lumen-modal";
    var mt = document.createElement("div");
    mt.className = "mt";
    mt.textContent = title;
    var mb = document.createElement("div");
    mb.className = "mb";
    mb.style.whiteSpace = "pre-wrap";
    mb.textContent = bodyText;
    var mrow = document.createElement("div");
    mrow.className = "mrow";
    var ok = document.createElement("div");
    ok.className = "lumen-mbtn primary";
    ok.textContent = okLabel || "OK";
    var close = function () { if (back.parentNode) back.remove(); };
    ok.addEventListener("click", close);
    back.addEventListener("click", function (e) { if (e.target === back) close(); });
    mrow.appendChild(ok);
    modal.appendChild(mt); modal.appendChild(mb); modal.appendChild(mrow);
    back.appendChild(modal);
    (document.body || document.documentElement).appendChild(back);
  }
