// LM-FRAGMENT slsteam-moon settings tab (makeRow, renderConfig)
// LM-FRAGMENT source fragment of lumen_menu, assembled in order into ONE IIFE
// LM-FRAGMENT by boot.lua (read_menu_js). Not a standalone module. See 01-core.js.


  function makeRow(entry, value, S, onChange, locked) {
    var row = document.createElement("div");
    row.className = "lumen-row";

    var wrap = document.createElement("div");
    wrap.className = "lumen-lblwrap";
    var ks = (S.keys && S.keys[entry.key]) || {};
    var lbl = document.createElement("div");
    lbl.className = "lbl";
    lbl.textContent = ks.label || entry.label || entry.key;
    wrap.appendChild(lbl);
    if (ks.desc) {
      var d = document.createElement("div");
      d.className = "lumen-desc";
      d.textContent = ks.desc;
      wrap.appendChild(d);
    }
    row.appendChild(wrap);

    var ctrl = document.createElement("span");
    ctrl.className = "lumen-ctrl";
    if (entry.type === "bool") {
      var sw = document.createElement("label");
      sw.className = "lumen-sw";
      var cb = document.createElement("input");
      cb.type = "checkbox";
      cb.checked = !!value;
      if (locked) cb.disabled = true;
      var sl = document.createElement("span");
      sl.className = "sl";
      cb.addEventListener("change", function () { if (!locked) onChange(cb.checked); });
      sw.appendChild(cb); sw.appendChild(sl);
      ctrl.appendChild(sw);
    } else if (entry.type === "enum") {
      var sel = document.createElement("select");
      if (locked) sel.disabled = true;
      (entry.options || []).forEach(function (opt, i) {
        var o = document.createElement("option");
        o.value = String(opt);
        o.textContent = (entry.option_labels && entry.option_labels[i]) || String(opt);
        if (String(opt) === String(value)) o.selected = true;
        sel.appendChild(o);
      });
      sel.addEventListener("change", function () { if (!locked) onChange(Number(sel.value)); });
      ctrl.appendChild(sel);
    } else if (entry.type === "int") {
      var ni = document.createElement("input");
      ni.type = "number";
      if (locked) ni.disabled = true;
      var hasMin = typeof entry.min === "number";
      var hasMax = typeof entry.max === "number";
      if (hasMin) ni.min = String(entry.min);
      if (hasMax) ni.max = String(entry.max);
      var clampInt = function (n) {
        n = Math.floor(Number(n) || 0);
        if (hasMin && n < entry.min) n = entry.min;
        if (hasMax && n > entry.max) n = entry.max;
        return n;
      };
      ni.value = String(clampInt(value != null ? value : 0));
      ni.addEventListener("change", function () {
        if (locked) return;
        var v = clampInt(ni.value);
        ni.value = String(v); // reflect the clamp back into the box
        onChange(v);
      });
      ctrl.appendChild(ni);
    } else {
      var ti = document.createElement("input");
      ti.type = "text";
      if (locked) ti.disabled = true;
      ti.value = value != null ? String(value) : "";
      ti.addEventListener("change", function () { if (!locked) onChange(ti.value); });
      ctrl.appendChild(ti);
    }
    row.appendChild(ctrl);
    return row;
  }

  function showConfigRestartPrompt(entry, S) {
    var ks = (S.keys && S.keys[entry.key]) || {};
    showConfirm({
      title: ks.restartTitle || S.restartTitle || "Restart Steam?",
      body: ks.restartBody || S.restartBody || "Restart Steam to apply this change.",
      declineText: ks.restartLater || "Later",
      confirmText: ks.restartNow || S.restartConfirm || "Restart Steam",
      onConfirm: function () {
        call("RestartSteam", {}).catch(function (e) { log("RestartSteam", e); });
      },
    });
  }

  function renderConfig(body, config) {
    var S = I18N[pickLang()] || I18N.en;
    body.textContent = "";
    var slsLocked = (config && config.slsLoaded === false) || window.__lumenSlsLoaded === false;

    if (slsLocked) {
      var slsS = typeof slsStrings === "function" ? slsStrings() : (S.sls || I18N.en.sls || {});
      var banner = document.createElement("div");
      banner.className = "lumen-sls-locked-banner";
      if (typeof SLS_WARN_TRIANGLE_SVG === "string") {
        var bIcon = document.createElement("span");
        bIcon.className = "lumen-sls-pill-warn";
        bIcon.setAttribute("aria-hidden", "true");
        bIcon.innerHTML = SLS_WARN_TRIANGLE_SVG;
        banner.appendChild(bIcon);
      }
      var bText = document.createElement("span");
      bText.textContent = slsS.lockedBanner
        || "slsteam-moon settings are disabled because slsteam-moon is not loaded in this Steam session.";
      banner.appendChild(bText);
      body.appendChild(banner);
    }

    var slsSection = document.createElement("div");
    slsSection.className = "lumen-sls-config-section" + (slsLocked ? " lumen-sls-locked" : "");
    if (slsLocked) slsSection.setAttribute("aria-disabled", "true");

    var note = document.createElement("div");
    note.className = "lumen-note";
    note.textContent = S.note;
    slsSection.appendChild(note);

    (config.schema || []).forEach(function (entry) {
      if (entry.hidden) return; // deprecated/no-op keys are parsed but not shown
      var current = (config.values || {})[entry.key];
      if (current === undefined) current = entry.default;
      var row = makeRow(entry, current, S, function (newVal) {
        if (slsLocked) return;
        call("SetSlsConfig", { json: JSON.stringify({ key: entry.key, value: newVal }) })
          .then(function (res) {
            var ok = false;
            try { ok = JSON.parse(res).success; } catch (e) {}
            if (!ok) {
              log("SetSlsConfig failed for", entry.key, res);
              return;
            }
            if (config && config.values) config.values[entry.key] = newVal;
            // Reflect the "Auto-update apps" switch on the Game Updates tab live
            // (grey/ungrey the per-game "Latest"). The restart prompt below is
            // about Steam re-checking updates; this is just the UI mirroring the
            // setting immediately.
            if (entry.key === "AutoUpdateApps" && typeof applyAutoUpdateSetting === "function") {
              applyAutoUpdateSetting(newVal);
            }
            if (entry.restart_on_change) showConfigRestartPrompt(entry, S);
          })
          .catch(function (e) { log("SetSlsConfig error", entry.key, e); });
      }, slsLocked);
      slsSection.appendChild(row);
    });

    body.appendChild(slsSection);
    renderPluginSection(body);
  }

  // A "Plugin" section appended below the slsteam-moon options: Lumen-level
  // plugin toggles (not part of slsteam-moon's config.yaml). Currently a single
  // switch to show/hide the library-page Fixes Menu. Reads/writes the pref via
  // the LumenGetPluginPrefs / LumenSetPluginPref backend RPCs and applies the
  // change live (the fixes-menu fragment honours window.__lumenFixesMenuEnabled).
  function renderPluginSection(body) {
    var P = (I18N[pickLang()] || I18N.en).plugin || I18N.en.plugin;

    var title = document.createElement("div");
    title.className = "lumen-sub-title";
    title.style.marginTop = "24px";
    title.textContent = P.title;
    body.appendChild(title);

    var row = document.createElement("div");
    row.className = "lumen-row";
    var wrap = document.createElement("div");
    wrap.className = "lumen-lblwrap";
    var lbl = document.createElement("div");
    lbl.className = "lbl";
    lbl.textContent = P.fixesLabel;
    var d = document.createElement("div");
    d.className = "lumen-desc";
    d.textContent = P.fixesDesc;
    wrap.appendChild(lbl);
    wrap.appendChild(d);
    row.appendChild(wrap);

    var ctrl = document.createElement("span");
    ctrl.className = "lumen-ctrl";
    var cb = null;
    function mountToggle(checked) {
      if (cb) {
        cb.checked = !!checked;
        return;
      }
      ctrl.textContent = "";
      var sw = document.createElement("label");
      sw.className = "lumen-sw";
      cb = document.createElement("input");
      cb.type = "checkbox";
      cb.checked = !!checked;
      var sl = document.createElement("span");
      sl.className = "sl";
      cb.addEventListener("change", function () {
        var on = cb.checked;
        call("LumenSetPluginPref", { key: "fixes_menu_enabled", value: on }).catch(function () {});
        try {
          window.__lumenFixesMenuEnabled = on;
          if (!on) {
            if (typeof window.__lumenRemoveFixesButton === "function") window.__lumenRemoveFixesButton();
            else { var b = document.getElementById("lumen-fixes-btn"); if (b) b.remove(); }
          }
        } catch (e) {}
      });
      sw.appendChild(cb); sw.appendChild(sl); ctrl.appendChild(sw);
    }

    if (typeof window.__lumenFixesMenuEnabled === "boolean") {
      mountToggle(window.__lumenFixesMenuEnabled);
    } else {
      var loading = document.createElement("span");
      loading.className = "lumen-ctrl-loading";
      loading.setAttribute("aria-busy", "true");
      var spin = document.createElement("span");
      spin.className = "lumen-spin";
      loading.appendChild(spin);
      ctrl.appendChild(loading);
    }
    row.appendChild(ctrl);
    body.appendChild(row);

    // Reflect the stored value.
    call("LumenGetPluginPrefs", {})
      .then(function (res) {
        var p; try { p = JSON.parse(res); } catch (e) {}
        if (p && p.success && p.prefs) {
          var enabled = p.prefs.fixes_menu_enabled !== false;
          mountToggle(enabled);
          try { window.__lumenFixesMenuEnabled = enabled; } catch (e) {}
        } else if (!cb) {
          mountToggle(true);
        }
      })
      .catch(function () {
        if (!cb) mountToggle(true);
      });

    renderHubcapKeyRow(body, P);
  }

  var _hubcapRefreshFn = null;
  var HUBCAP_KEY_RE = /^smm_[0-9a-f]{96}$/;

  function revalidateHubcapKey() {
    if (typeof _hubcapRefreshFn === "function") {
      return _hubcapRefreshFn();
    }
    return Promise.resolve();
  }

  // Hubcap API Key row synced bidirectionally with luatools-moon's own
  // GetSettingsConfig / ApplySettingsChanges RPCs (general.hubcapApiKey).
  // Never logs the key value and never flashes an empty input while loading.
  function renderHubcapKeyRow(body, P) {
    if (window.__lumenNoPlugin === true) {
      _hubcapRefreshFn = null;
      return;
    }

    var row = document.createElement("div");
    row.className = "lumen-row lumen-hubcap-row";

    var wrap = document.createElement("div");
    wrap.className = "lumen-lblwrap";
    var lbl = document.createElement("div");
    lbl.className = "lbl";
    lbl.textContent = P.hubcapLabel || "Hubcap API Key";
    var d = document.createElement("div");
    d.className = "lumen-desc";
    var descText = P.hubcapDesc || "Get a key at hubcapmanifest.com";
    var hostToken = "hubcapmanifest.com";
    var hostIdx = descText.indexOf(hostToken);
    if (hostIdx !== -1) {
      var beforeText = descText.slice(0, hostIdx);
      var afterText = descText.slice(hostIdx + hostToken.length);
      if (beforeText) {
        var beforeSpan = document.createElement("span");
        beforeSpan.textContent = beforeText;
        d.appendChild(beforeSpan);
      }
      var link = document.createElement("a");
      link.className = "lumen-hubcap-link";
      link.href = "https://hubcapmanifest.com";
      link.target = "_blank";
      link.rel = "noopener noreferrer";
      link.textContent = hostToken;
      link.addEventListener("click", function (e) {
        if (e && typeof e.preventDefault === "function") e.preventDefault();
        call("__lumenOpenExternalUrl", { url: "https://hubcapmanifest.com" }).catch(function () {});
      });
      d.appendChild(link);
      if (afterText) {
        var afterSpan = document.createElement("span");
        afterSpan.textContent = afterText;
        d.appendChild(afterSpan);
      }
    } else {
      d.textContent = descText;
    }
    wrap.appendChild(lbl);
    wrap.appendChild(d);
    row.appendChild(wrap);

    var ctrl = document.createElement("div");
    ctrl.className = "lumen-ctrl lumen-hubcap-ctrl";

    var loadingEl = document.createElement("div");
    loadingEl.className = "lumen-hubcap-loading";
    var spinner = document.createElement("span");
    spinner.className = "lumen-spin";
    var loadingText = document.createElement("span");
    loadingText.textContent = P.hubcapLoading || "Loading\u2026";
    loadingEl.appendChild(spinner);
    loadingEl.appendChild(loadingText);
    ctrl.appendChild(loadingEl);

    row.appendChild(ctrl);
    body.appendChild(row);

    var savedKey = "";
    var saving = false;
    var dirty = false;
    var controlsMounted = false;
    var input = null;
    var toggleBtn = null;
    var saveBtn = null;
    var clearBtn = null;
    var statusEl = null;

    function setStatus(text, kind) {
      if (!statusEl) return;
      statusEl.textContent = text || "";
      statusEl.className = "lumen-hubcap-status" + (kind ? " " + kind : "");
      statusEl.style.display = text ? "" : "none";
    }

    function syncButtons() {
      if (!controlsMounted) return;
      input.disabled = saving;
      toggleBtn.disabled = saving;
      saveBtn.disabled = saving;
      clearBtn.disabled = saving;
      clearBtn.style.display = savedKey ? "" : "none";
    }

    function invalidateLocalLuaToolsCache() {
      try {
        if (window.__LuaToolsSettings) {
          window.__LuaToolsSettings.schema = null;
          if (window.__LuaToolsSettings.values && window.__LuaToolsSettings.values.general) {
            delete window.__LuaToolsSettings.values.general.hubcapApiKey;
          }
        }
      } catch (e) {}
    }

    function resetMasking() {
      if (!input || !toggleBtn) return;
      input.type = "password";
      toggleBtn.textContent = P.hubcapShow || "Show";
      toggleBtn.setAttribute("aria-pressed", "false");
    }

    function persistKey(rawValue) {
      if (saving || !controlsMounted) return;
      var nextKey = String(rawValue == null ? "" : rawValue).trim();
      input.value = nextKey;

      if (nextKey !== "" && !HUBCAP_KEY_RE.test(nextKey)) {
        setStatus(
          P.hubcapInvalidFormat || "Invalid Hubcap API key format (expected smm_ followed by 96 hex characters).",
          "err"
        );
        return;
      }

      saving = true;
      setStatus(P.hubcapSaving || "Saving\u2026", "muted");
      syncButtons();

      call("ApplySettingsChanges", {
        changesJson: JSON.stringify({ general: { hubcapApiKey: nextKey } }),
      })
        .then(function (res) {
          var parsed = null;
          try { parsed = typeof res === "string" ? JSON.parse(res) : res; } catch (e) {}
          if (!parsed || parsed.success !== true) {
            setStatus((parsed && parsed.error) || P.hubcapSaveError || "Failed to save key.", "err");
            return;
          }
          var confirmed = nextKey;
          if (parsed.values && parsed.values.general
              && typeof parsed.values.general.hubcapApiKey === "string") {
            confirmed = parsed.values.general.hubcapApiKey;
          }
          savedKey = confirmed;
          input.value = confirmed;
          dirty = false;
          if (!confirmed) resetMasking();
          invalidateLocalLuaToolsCache();
          setStatus(confirmed ? (P.hubcapSaved || "Saved") : (P.hubcapCleared || "Cleared"), "ok");
        })
        .catch(function () {
          setStatus(P.hubcapSaveError || "Failed to save key.", "err");
        })
        .then(function () {
          saving = false;
          syncButtons();
        });
    }

    function mountControls(initialKey) {
      ctrl.textContent = "";

      var inputRow = document.createElement("div");
      inputRow.className = "lumen-hubcap-input-row";

      input = document.createElement("input");
      input.type = "password";
      input.className = "lumen-hubcap-input";
      input.placeholder = P.hubcapPlaceholder || "Enter your Hubcap API key...";
      input.autocomplete = "off";
      input.spellcheck = false;
      input.value = initialKey;

      toggleBtn = document.createElement("button");
      toggleBtn.type = "button";
      toggleBtn.className = "lumen-hubcap-btn lumen-hubcap-toggle";
      toggleBtn.textContent = P.hubcapShow || "Show";
      toggleBtn.setAttribute("aria-pressed", "false");

      saveBtn = document.createElement("button");
      saveBtn.type = "button";
      saveBtn.className = "lumen-hubcap-btn primary lumen-hubcap-save";
      saveBtn.textContent = P.hubcapSave || "Save";

      clearBtn = document.createElement("button");
      clearBtn.type = "button";
      clearBtn.className = "lumen-hubcap-btn danger lumen-hubcap-clear";
      clearBtn.textContent = P.hubcapClear || "Clear";

      toggleBtn.addEventListener("click", function () {
        var reveal = input.type === "password";
        input.type = reveal ? "text" : "password";
        toggleBtn.textContent = reveal ? (P.hubcapHide || "Hide") : (P.hubcapShow || "Show");
        toggleBtn.setAttribute("aria-pressed", reveal ? "true" : "false");
      });

      input.addEventListener("input", function () {
        dirty = String(input.value || "").trim() !== savedKey;
        if (statusEl && statusEl.textContent) setStatus("", "");
      });

      input.addEventListener("keydown", function (e) {
        if (e && e.key === "Enter") {
          if (typeof e.preventDefault === "function") e.preventDefault();
          persistKey(input.value);
        }
      });

      saveBtn.addEventListener("click", function () {
        persistKey(input.value);
      });

      clearBtn.addEventListener("click", function () {
        persistKey("");
      });

      inputRow.appendChild(input);
      inputRow.appendChild(toggleBtn);
      inputRow.appendChild(saveBtn);
      inputRow.appendChild(clearBtn);

      statusEl = document.createElement("div");
      statusEl.className = "lumen-hubcap-status";
      statusEl.setAttribute("aria-live", "polite");
      statusEl.style.display = "none";

      ctrl.appendChild(inputRow);
      ctrl.appendChild(statusEl);
      controlsMounted = true;
      syncButtons();
    }

    function showUnavailable() {
      if (controlsMounted) return;
      ctrl.textContent = "";
      var unavail = document.createElement("div");
      unavail.className = "lumen-hubcap-status muted";
      unavail.textContent = P.hubcapUnavailable || "Unavailable (LuaTools plugin not loaded).";
      ctrl.appendChild(unavail);
    }

    function parseHubcapFromConfig(res) {
      var data = null;
      try { data = typeof res === "string" ? JSON.parse(res) : res; } catch (e) {}
      if (!data || data.success !== true || !data.values || typeof data.values.general !== "object" || !data.values.general) {
        return { ok: false };
      }
      if (!Object.prototype.hasOwnProperty.call(data.values.general, "hubcapApiKey")) {
        return { ok: false };
      }
      var raw = data.values.general.hubcapApiKey;
      return { ok: true, key: typeof raw === "string" ? raw : "" };
    }

    function fetchHubcapKey(isRevalidate) {
      if (isRevalidate && (saving || dirty)) return Promise.resolve();
      return call("GetSettingsConfig", {})
        .then(function (res) {
          if (row.isConnected === false) return;
          var parsed = parseHubcapFromConfig(res);
          if (!parsed.ok) {
            showUnavailable();
            return;
          }
          if (isRevalidate && (saving || dirty)) return;
          savedKey = parsed.key;
          if (!controlsMounted) {
            mountControls(savedKey);
          } else {
            input.value = savedKey;
            dirty = false;
            syncButtons();
          }
        })
        .catch(function () {
          if (row.isConnected === false) return;
          showUnavailable();
        });
    }

    _hubcapRefreshFn = function () { return fetchHubcapKey(true); };
    fetchHubcapKey(false);
  }
