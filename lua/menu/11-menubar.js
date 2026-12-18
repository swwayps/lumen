// LM-FRAGMENT menubar button (findMenubar, anchoring) + bootstrap + IIFE close
// LM-FRAGMENT source fragment of lumen_menu, assembled in order into ONE IIFE
// LM-FRAGMENT by boot.lua (read_menu_js). Not a standalone module. See 01-core.js.


  // ── menubar button ──────────────────────────────────────────────────────────
  // Find the native menubar WITHOUT reading the localized labels. The old code
  // matched the English words View/Friends/Games/Help, so the button never
  // anchored on a non-English client (e.g. pt-BR: Exibir/Amigos/Jogos/Ajuda) —
  // findMenubar() returned null and no moon button appeared. Steam ships in ~30
  // UI languages, so hard-coding label sets per language doesn't scale.
  //
  // The menubar (captured live via CDP) is a compact row whose direct children
  // are the menu items, e.g.:
  //   <div .menubar>
  //     <div .item> <logo/> "Steam" </div>   <- item 0: logo + bare text node
  //     <div .item> <div>Exibir</div> </div>
  //     <div .item> <div>Amigos</div> </div>  ...
  // The FIRST item's text is "Steam" in every locale (it's the brand, not a
  // translated word), but it's NOT a leaf (it holds the logo + a bare text
  // node), so anchoring on a "Steam" leaf finds nothing. Instead scan for the
  // row itself: a small container (<= 12 children) whose direct children are
  // >= 4 short-text items, ONE of which reads exactly "Steam". Language
  // independent and selector-free (class names are hashed and churn).
  // Returns { bar, helpItem } or null.
  function findMenubar() {
    // A menu entry is a short, single-line element (its text is the label).
    function isItem(node) {
      var t = (node.textContent || "").trim();
      return t.length > 0 && t.length <= 24 && t.indexOf("\n") === -1;
    }

    var nodes = document.querySelectorAll("div,span,button,a");
    for (var i = 0; i < nodes.length; i++) {
      var bar = nodes[i];
      var kids = bar.children;
      if (!kids || kids.length < 4 || kids.length > 12) continue;
      var items = 0, hasSteam = false;
      for (var j = 0; j < kids.length; j++) {
        if (!isItem(kids[j])) continue;
        items++;
        if ((kids[j].textContent || "").trim() === "Steam") hasSteam = true;
      }
      // Steam menubar = the brand item + the localized View/Friends/Games/Help.
      if (hasSteam && items >= 4) {
        return { bar: bar, helpItem: bar.lastElementChild };
      }
    }
    return null;
  }

  function makeButton() {
    var b = document.createElement("div");
    b.id = BTN_ID;
    decorateAutoFixButton(b);
    b.addEventListener("click", function (e) {
      handleMoonButtonClick(e);
    });
    return b;
  }

  // A custom theme is allowed to completely rearrange Steam's titlebar. Keep
  // the recovery button outside every theme-owned stacking context, and use
  // the native titlebar only as a source of geometry. This layer never catches
  // input itself; only the Lumen button does.
  var ACCESS_LAYER_ID = "lumen-access-layer";
  var FALLBACK_POSITION_DEBOUNCE_MS = 180;
  var fallbackHost = null;
  var fallbackHeaderRoot = null;
  var lastFallbackHost = null;
  var lastFallbackHostRect = null;
  var fallbackMutationObserver = null;
  var fallbackResizeObserver = null;
  var fallbackPositionTimer = null;
  var fallbackSettleTimer = null;
  var fallbackResizeListener = null;
  // Placement is a theme-session decision. Hit-testing can be transient while
  // Steam opens popups or a theme finishes an animation; it must never turn a
  // valid Help-side anchor into a fallback two seconds later. We only choose a
  // different mode when the active theme changes or the anchored DOM subtree
  // is genuinely destroyed.
  var accessPlacementTheme = null;
  var accessPlacementMode = null;

  function currentThemeKey() {
    // The menu channel is composed before the theme asset channel, so the
    // applied marker may legitimately appear a little later during startup.
    // The configured key is injected with the menu bundle and is therefore the
    // stable identity for this whole theme session.
    if (typeof window.__lumenConfiguredTheme === "string")
      return window.__lumenConfiguredTheme;
    return window.__lumenThemeApplied || "";
  }

  function rememberPlacement(btn, mode) {
    var theme = currentThemeKey();
    accessPlacementTheme = theme;
    accessPlacementMode = mode;
    if (btn && btn.dataset) btn.dataset.lumenTheme = theme;
  }

  function nodeIsConnected(node) {
    return !!(node && document.documentElement && document.documentElement.contains(node));
  }

  function safeComputedStyle(node) {
    if (!node || typeof getComputedStyle !== "function") return null;
    try { return getComputedStyle(node); } catch (e) { return null; }
  }

  function isTransparentColor(val) {
    if (!val) return true;
    var s = String(val).trim().toLowerCase();
    if (s === "transparent" || s === "none") return true;
    var m = s.match(/^rgba\(\s*[\d.]+\s*,\s*[\d.]+\s*,\s*[\d.]+\s*,\s*([\d.]+)\s*\)$/);
    if (m && Number(m[1]) <= 0.02) return true;
    m = s.match(/^rgba?\([^/]+\/\s*([\d.]+)(%?)\s*\)$/);
    if (m && Number(m[1]) <= 0.02) return true;
    return false;
  }

  function viewportWidth() {
    return (typeof window !== "undefined" && Number(window.innerWidth) > 0) ? Number(window.innerWidth) : 0;
  }

  function viewportHeight() {
    return (typeof window !== "undefined" && Number(window.innerHeight) > 0) ? Number(window.innerHeight) : 0;
  }

  function isMenubarUsable(found) {
    var bar = found && found.bar;
    if (!bar || !nodeIsConnected(bar)) return false;
    var cs = safeComputedStyle(bar);
    if (cs) {
      if (cs.display === "none" || cs.visibility === "hidden") return false;
      var op = cs.opacity === "" || cs.opacity == null ? 1 : Number(cs.opacity);
      if (op <= 0.05) return false;
    }
    if (typeof bar.getBoundingClientRect === "function") {
      var r = bar.getBoundingClientRect();
      if (!r || r.width <= 0 || r.height <= 0 || r.right <= 0 || r.bottom <= 0) return false;
      var vpW = viewportWidth(), vpH = viewportHeight();
      if ((vpW > 0 && r.left >= vpW) || (vpH > 0 && r.top >= vpH)) return false;
    }
    return true;
  }

  function ensureAccessLayer() {
    var layer = document.getElementById(ACCESS_LAYER_ID);
    if (layer) return layer;
    layer = document.createElement("div");
    layer.id = ACCESS_LAYER_ID;
    (document.documentElement || document.body).appendChild(layer);
    return layer;
  }

  function stopFallbackObservers() {
    if (fallbackMutationObserver) fallbackMutationObserver.disconnect();
    if (fallbackResizeObserver) fallbackResizeObserver.disconnect();
    if (fallbackPositionTimer) clearTimeout(fallbackPositionTimer);
    if (fallbackSettleTimer) clearTimeout(fallbackSettleTimer);
    if (fallbackResizeListener && typeof window !== "undefined" &&
        typeof window.removeEventListener === "function") {
      try { window.removeEventListener("resize", fallbackResizeListener); } catch (e) {}
    }
    fallbackMutationObserver = null;
    fallbackResizeObserver = null;
    fallbackPositionTimer = null;
    fallbackSettleTimer = null;
    fallbackResizeListener = null;
  }

  function isNativeButtonSafeInFlow(btn, bar) {
    if (!btn || !bar || typeof btn.getBoundingClientRect !== "function" ||
        typeof bar.getBoundingClientRect !== "function") return true;
    var barRect = bar.getBoundingClientRect();
    // Skip geometric rejection on minimal unit-test mocks without real layout boxes.
    if (!barRect || barRect.width <= 40 || barRect.height <= 0) return true;
    var r = btn.getBoundingClientRect();
    if (!r || r.width <= 0 || r.height <= 0) return false;
    var vpW = viewportWidth(), vpH = viewportHeight();
    if (r.right <= 0 || r.bottom <= 0 || (vpW > 0 && r.right > vpW) || (vpH > 0 && r.bottom > vpH))
      return false;
    var parent = bar.parentElement;
    if (parent && parent.children) {
      var kids = Array.from(parent.children);
      for (var i = 0; i < kids.length; i++) {
        var sib = kids[i];
        if (!sib || sib === bar || sib === btn || typeof sib.getBoundingClientRect !== "function") continue;
        // Ignore empty spacer siblings that only fill remaining flex space.
        if ((!sib.children || sib.children.length === 0) && (sib.textContent || "").trim() === "") continue;
        var sr = sib.getBoundingClientRect();
        if (!sr || sr.width <= 0 || sr.height <= 0) continue;
        if (sr.left === 0 && sr.top === 0 && sr.width === 24 && sr.height === 20) continue;
        if (r.left < sr.right && r.right > sr.left && r.top < sr.bottom && r.bottom > sr.top)
          return false;
      }
    }
    return true;
  }

  // Insert the button after the menubar's last item (Help in every locale, so
  // it sits at the end of the menu row), else appended. Idempotent.
  function ensureButton(found) {
    if (document.getElementById(BTN_ID)) return true;
    injectStyles();
    var remembered = findFallbackHost(found);
    if (remembered) lastFallbackHost = remembered;
    var btn = makeButton();
    rememberPlacement(btn, "native");
    var bar = found.bar;
    var helpWrapper = found.helpItem;
    while (helpWrapper && helpWrapper.parentElement !== bar) helpWrapper = helpWrapper.parentElement;
    if (helpWrapper && helpWrapper.nextSibling) bar.insertBefore(btn, helpWrapper.nextSibling);
    else bar.appendChild(btn);
    if (!isNativeButtonSafeInFlow(btn, bar)) {
      ensureFallbackButton(found);
      return true;
    }
    startMoonPillBootMessage();
    return true;
  }

  // Themes may replace the complete menubar after Lumen has anchored, which
  // detaches both the button and the observer's old root. Keep the normal
  // anchor, but guarantee a fixed recovery entry if replacement repeats.
  function removeAccessButton(btn) {
    if (!btn) return;
    var wasFallback = btn.classList && btn.classList.contains("lumen-fallback");
    var host = wasFallback ? fallbackHost : null;
    if (wasFallback) stopFallbackObservers();
    btn.remove();
    if (host && host.classList && host.classList.contains("lumen-fallback-host"))
      host.classList.remove("lumen-fallback-host");
    if (wasFallback) {
      fallbackHost = null;
      fallbackHeaderRoot = null;
      lastFallbackHostRect = null;
      var layer = document.getElementById(ACCESS_LAYER_ID);
      if (layer && (!layer.children || layer.children.length === 0)) layer.remove();
    }
  }

  // The main titlebar contains a flexible spacer between the root menu
  // and Steam's account/download/window-control cluster. A body-fixed fallback
  // at a hard-coded right offset lands directly over the dynamic download
  // indicator. Prefer the widest sibling in that titlebar row: even when a
  // theme puts content inside the spacer, the collision scan can still use its
  // genuinely free portion.
  function findFallbackHost(found) {
    found = found || findMenubar();
    var bar = found && found.bar, parent = bar && bar.parentElement;
    if (!parent || !parent.children || typeof bar.getBoundingClientRect !== "function") return null;
    var kids = Array.from(parent.children), barIndex = kids.indexOf(bar);
    var barRect = bar.getBoundingClientRect(), best = null, bestWidth = 0;
    var barHasBox = barRect && barRect.width > 0 && barRect.height > 0;
    for (var i = 0; i < kids.length; i++) {
      if (i === barIndex) continue;
      var node = kids[i];
      if (!node || typeof node.getBoundingClientRect !== "function") continue;
      var rect = node.getBoundingClientRect();
      if (!rect || rect.height <= 0 || rect.width < 40) continue;
      var overlapsRow = !barHasBox || (rect.y < barRect.y + barRect.height && rect.y + rect.height > barRect.y);
      var isEmptySpacer = (!node.children || node.children.length === 0) && (node.textContent || "").trim() === "";
      if (overlapsRow && (i > barIndex || isEmptySpacer) && rect.width > bestWidth) {
        best = node; bestWidth = rect.width;
      }
    }
    if (best) lastFallbackHost = best;
    return best;
  }

  function setStylePropIfChanged(style, prop, val, priority) {
    if (!style) return;
    if (typeof style.getPropertyValue === "function" && style.getPropertyValue(prop) === val) return;
    style.setProperty(prop, val, priority || "");
  }

  function setFallbackPosition(btn, left, top, size) {
    setStylePropIfChanged(btn.style, "left", Math.round(left) + "px", "important");
    setStylePropIfChanged(btn.style, "right", "auto", "important");
    setStylePropIfChanged(btn.style, "top", Math.round(top) + "px", "important");
    if (size && size > 0) {
      var s = Math.round(size) + "px";
      setStylePropIfChanged(btn.style, "width", s, "important");
      setStylePropIfChanged(btn.style, "height", s, "important");
    }
  }

  function freeHostHit(hit, host) {
    if (!hit) return false;
    if (host && (hit === host || (hit.contains && hit.contains(host)))) return true;
    if (!host || !host.contains || !host.contains(hit)) return false;

    // Empty structural wrappers inside the spacer are harmless, but a theme
    // may also put icon-only controls there. Reject semantic controls, text,
    // pointer cursors and compact hit boxes without knowing any theme classes.
    for (var node = hit; node && node !== host; node = node.parentElement) {
      var tag = String(node.tagName || "").toLowerCase();
      var role = node.getAttribute ? node.getAttribute("role") : "";
      var tab = node.getAttribute ? node.getAttribute("tabindex") : null;
      if (tag === "button" || tag === "a" || tag === "input" || tag === "select" ||
          role === "button" || role === "menuitem" || (tab !== null && tab !== "-1") ||
          (node.textContent || "").trim() !== "") return false;
      var cs = safeComputedStyle(node);
      if (cs && cs.cursor === "pointer") return false;
      var rect = node.getBoundingClientRect ? node.getBoundingClientRect() : null;
      if (rect && rect.width > 0 && rect.height > 0 && rect.width <= 96 && rect.height <= 64)
        return false;
    }
    return true;
  }

  function isModalOcclusion(hit) {
    for (var node = hit, depth = 0; node && depth < 12; node = node.parentElement, depth++) {
      if (node.id === OVERLAY_ID) return true;
      if (String(node.tagName || "").toUpperCase() === "DIALOG") return true;
      var cl = node.classList;
      if (cl && typeof cl.contains === "function") {
        if (cl.contains("FullModalOverlay") || cl.contains("ModalDialogPopup") ||
            cl.contains("ModalPosition") || cl.contains("ModalOverlayBackground")) {
          return true;
        }
      }
      if (typeof node.getAttribute === "function") {
        if (node.getAttribute("role") === "dialog" || node.getAttribute("aria-modal") === "true") {
          return true;
        }
      }
    }
    return false;
  }

  function withButtonHiddenFromHitTest(btn, fn) {
    if (!btn || !btn.style || !document.elementFromPoint) return fn();
    var oldPointer = typeof btn.style.getPropertyValue === "function" ? btn.style.getPropertyValue("pointer-events") : "";
    var oldPriority = typeof btn.style.getPropertyPriority === "function" ? btn.style.getPropertyPriority("pointer-events") : "";
    btn.style.setProperty("pointer-events", "none", "important");
    try {
      return fn();
    } finally {
      if (oldPointer) btn.style.setProperty("pointer-events", oldPointer, oldPriority);
      else btn.style.removeProperty("pointer-events");
    }
  }

  function probeFallbackSlotDetail(host, left, top, size) {
    if (!document.elementFromPoint) return { safe: true, modalOccluded: false };
    var s = size || 26;
    var inset = Math.max(2, Math.min(4, Math.floor(s / 6)));
    var points = [
      [left + s / 2, top + s / 2],
      [left + inset, top + inset], [left + s - inset, top + inset],
      [left + inset, top + s - inset], [left + s - inset, top + s - inset],
      [left + s / 2, top + inset], [left + s / 2, top + s - inset],
      [left + inset, top + s / 2], [left + s - inset, top + s / 2]
    ];
    for (var i = 0; i < points.length; i++) {
      var hit = document.elementFromPoint(points[i][0], points[i][1]);
      if (!freeHostHit(hit, host)) {
        return { safe: false, modalOccluded: isModalOcclusion(hit) };
      }
    }
    return { safe: true, modalOccluded: false };
  }

  function fallbackPositionSafe(btn, host, left, top, size) {
    if (!document.elementFromPoint) {
      setFallbackPosition(btn, left, top, size || 26);
      return true;
    }
    var safe = withButtonHiddenFromHitTest(btn, function () {
      return probeFallbackSlotDetail(host, left, top, size).safe;
    });
    if (safe) setFallbackPosition(btn, left, top, size || 26);
    return safe;
  }

  function medianValue(nums) {
    if (!nums || !nums.length) return 0;
    var sorted = nums.slice().sort(function (a, b) { return a - b; });
    var mid = Math.floor(sorted.length / 2);
    if (sorted.length % 2 === 1) return sorted[mid];
    return (sorted[mid - 1] + sorted[mid]) / 2;
  }

  function resolveHeaderGeometry(host, headerRoot) {
    var hostRect = (host && typeof host.getBoundingClientRect === "function") ? host.getBoundingClientRect() : null;
    if (hostRect && (hostRect.width <= 0 || hostRect.height <= 0)) hostRect = null;
    var rootRect = (headerRoot && typeof headerRoot.getBoundingClientRect === "function") ? headerRoot.getBoundingClientRect() : null;
    if (rootRect && (rootRect.width < 120 || rootRect.height <= 0 || rootRect.height > 120)) rootRect = null;
    var vpW = viewportWidth();
    var headerRect = rootRect || hostRect || {
      left: 0, top: 0, right: vpW || 1280, bottom: 40, width: vpW || 1280, height: 40
    };
    if (hostRect) {
      headerRect = {
        left: Math.min(headerRect.left, hostRect.left),
        top: Math.min(headerRect.top, hostRect.top),
        right: Math.max(headerRect.right, hostRect.right),
        bottom: Math.max(headerRect.bottom, hostRect.bottom),
        width: Math.max(headerRect.right, hostRect.right) - Math.min(headerRect.left, hostRect.left),
        height: Math.max(headerRect.bottom, hostRect.bottom) - Math.min(headerRect.top, hostRect.top)
      };
    }
    var effVpW = vpW > 0 ? vpW : Math.max(headerRect.right, 1280);
    var bandTop = Math.max(0, headerRect.top);
    var bandBottom = Math.max(headerRect.bottom, bandTop + 32);
    return { headerRect: headerRect, hostRect: hostRect, vpW: effVpW, bandTop: bandTop, bandBottom: bandBottom };
  }

  function hasVisualMediaChild(el) {
    if (!el || !el.children) return false;
    for (var i = 0; i < el.children.length; i++) {
      var tag = String(el.children[i].tagName || "").toLowerCase();
      if (tag === "svg" || tag === "img" || tag === "canvas" || tag === "picture") return true;
      if (hasVisualMediaChild(el.children[i])) return true;
    }
    return false;
  }

  function isTransparentTextOnly(el, cs) {
    if (!cs) return false;
    if (!isTransparentColor(cs.color)) return false;
    if (cs.backgroundColor && !isTransparentColor(cs.backgroundColor)) return false;
    if (cs.borderTopWidth && parseFloat(cs.borderTopWidth) > 0 && cs.borderTopColor && !isTransparentColor(cs.borderTopColor)) return false;
    if (hasVisualMediaChild(el)) return false;
    return true;
  }

  // Theme-agnostic discovery of visible interactive/content controls inside the
  // header band. Scans children of headerRoot and overlapping siblings of
  // headerRoot (e.g. an absolutely positioned nav bar) with strict node/depth
  // caps so runtime stays O(1) microseconds.
  function collectHeaderControls(headerRoot, host, btn, geom) {
    var controls = [];
    if (!headerRoot) return controls;
    var visited = 0, MAX_NODES = 220, MAX_DEPTH = 6;
    var bandTop = geom.bandTop, bandBottom = geom.bandBottom, vpW = geom.vpW;
    var maxControlW = Math.min(380, vpW * 0.45);
    var maxControlH = Math.max(56, bandBottom - bandTop + 4);

    function isVisibleRect(r, cs) {
      if (!r || r.width <= 0 || r.height <= 0) return false;
      if (r.bottom <= bandTop + 1 || r.top >= bandBottom - 1) return false;
      if (r.right <= 0 || r.left >= vpW) return false;
      if (cs) {
        if (cs.display === "none" || cs.visibility === "hidden") return false;
        var op = cs.opacity === "" || cs.opacity == null ? 1 : Number(cs.opacity);
        if (op <= 0.05) return false;
      }
      return true;
    }

    function looksLikeControl(el, cs, isDirectHeaderChild) {
      var tag = String(el.tagName || "").toLowerCase();
      if (tag === "button" || tag === "a" || tag === "input" || tag === "select" ||
          tag === "svg" || tag === "img") return true;
      var role = el.getAttribute ? el.getAttribute("role") : "";
      var tab = el.getAttribute ? el.getAttribute("tabindex") : null;
      if (role === "button" || role === "menuitem" || role === "tab" ||
          (tab !== null && tab !== "-1")) return true;
      if (cs && cs.cursor === "pointer") return true;
      if (cs && cs.backgroundColor && !isTransparentColor(cs.backgroundColor)) return true;
      if ((el.textContent || "").trim() !== "") return true;
      if (hasVisualMediaChild(el)) return true;
      if (isDirectHeaderChild) return true;
      return false;
    }

    function scan(el, depth, parentRect, isDirectHeaderChild) {
      if (!el || visited >= MAX_NODES || depth > MAX_DEPTH) return false;
      if (el === btn || el.id === BTN_ID || el.id === ACCESS_LAYER_ID || el.id === OVERLAY_ID) return false;
      if (el === host && (!el.children || el.children.length === 0)) return false;
      visited++;
      if (typeof el.getBoundingClientRect !== "function") return false;
      var r = el.getBoundingClientRect();
      var cs = safeComputedStyle(el);
      if (!isVisibleRect(r, cs)) return false;

      if (parentRect) {
        if (r.right < parentRect.left - 48 || r.left > parentRect.right + 48 ||
            r.bottom < parentRect.top - 12 || r.top > parentRect.bottom + 12) {
          return false;
        }
      }

      var tag = String(el.tagName || "").toLowerCase();
      var isCompact = r.width >= 12 && r.width <= maxControlW && r.height >= 12 && r.height <= maxControlH;
      var foundChildControl = false;
      if (el.children && el.children.length > 0 && depth < MAX_DEPTH &&
          tag !== "svg" && tag !== "button" && tag !== "a") {
        var childParentRect = isCompact ? r : null;
        for (var i = 0; i < el.children.length; i++) {
          if (scan(el.children[i], depth + 1, childParentRect, false)) {
            foundChildControl = true;
          }
        }
      }
      if (foundChildControl) return true;

      if (el === host) return false;
      if (!isCompact) return false;
      if (isTransparentTextOnly(el, cs)) return false;
      if (!looksLikeControl(el, cs, isDirectHeaderChild)) return false;

      controls.push({ el: el, rect: r });
      return true;
    }

    var kids = headerRoot.children ? Array.from(headerRoot.children) : [];
    for (var i = 0; i < kids.length; i++) {
      scan(kids[i], 0, null, true);
    }

    var grand = headerRoot.parentElement;
    if (grand && grand.children) {
      var sibs = Array.from(grand.children);
      for (var j = 0; j < sibs.length; j++) {
        var sib = sibs[j];
        if (!sib || sib === headerRoot || sib === btn ||
            sib.id === ACCESS_LAYER_ID || sib.id === OVERLAY_ID) continue;
        if (typeof sib.getBoundingClientRect !== "function") continue;
        var sr = sib.getBoundingClientRect();
        if (!sr || sr.width <= 0 || sr.height <= 0 ||
            sr.bottom <= bandTop + 1 || sr.top >= bandBottom - 1) continue;
        scan(sib, 0, null, false);
      }
    }

    // Deduplicate overlapping identical boxes and sort left-to-right.
    controls.sort(function (a, b) {
      return a.rect.left !== b.rect.left ? a.rect.left - b.rect.left : a.rect.top - b.rect.top;
    });
    var deduped = [];
    for (var k = 0; k < controls.length; k++) {
      var cur = controls[k];
      var dup = false;
      for (var m = Math.max(0, deduped.length - 4); m < deduped.length; m++) {
        var prev = deduped[m];
        if (Math.abs(prev.rect.left - cur.rect.left) <= 2 &&
            Math.abs(prev.rect.right - cur.rect.right) <= 2 &&
            Math.abs(prev.rect.top - cur.rect.top) <= 2 &&
            Math.abs(prev.rect.bottom - cur.rect.bottom) <= 2) {
          dup = true;
          break;
        }
      }
      if (!dup) deduped.push(cur);
    }
    return deduped;
  }

  function clusterHeaderControls(controls) {
    var clusters = [];
    for (var i = 0; i < controls.length; i++) {
      var item = controls[i];
      var last = clusters.length ? clusters[clusters.length - 1] : null;
      if (last && item.rect.left - last.right <= 28) {
        last.items.push(item);
        if (item.rect.right > last.right) last.right = item.rect.right;
        if (item.rect.left < last.left) last.left = item.rect.left;
      } else {
        clusters.push({ left: item.rect.left, right: item.rect.right, items: [item] });
      }
    }
    return clusters;
  }

  function computeAlignedBox(refItems, geom) {
    var bandTop = geom.bandTop, bandBottom = geom.bandBottom;
    var bandHeight = Math.max(24, bandBottom - bandTop);
    var minSafeTop = bandHeight > 26 ? Math.max(2, Math.round(bandTop + 2)) : Math.max(0, Math.round(bandTop));
    var refCenterY, refH;
    if (refItems && refItems.length > 0) {
      refCenterY = medianValue(refItems.map(function (c) { return c.rect.top + c.rect.height / 2; }));
      refH = medianValue(refItems.map(function (c) { return c.rect.height; }));
    } else {
      var refRect = geom.hostRect || geom.headerRect;
      refCenterY = refRect.top + refRect.height / 2;
      refH = 26;
    }
    var size = Math.round(Math.max(24, Math.min(30, refH)));
    size = Math.min(size, Math.max(22, Math.floor(bandHeight - 2)));
    if (refCenterY > minSafeTop) {
      var maxCentered = Math.floor(2 * (refCenterY - minSafeTop));
      if (maxCentered >= 24 && maxCentered < size) size = maxCentered;
    }
    var rawTop = Math.round(refCenterY - size / 2);
    var maxSafeTop = Math.max(minSafeTop, Math.round(bandBottom - size - 2));
    var top = Math.max(minSafeTop, Math.min(maxSafeTop, rawTop));
    return { size: size, top: top };
  }

  function overlapsAnyControl(left, top, size, controls, margin) {
    var pad = margin == null ? 2 : margin;
    for (var i = 0; i < controls.length; i++) {
      var r = controls[i].rect;
      if (left < r.right + pad && left + size > r.left - pad &&
          top < r.bottom && top + size > r.top) {
        return true;
      }
    }
    return false;
  }

  function placeFallbackButton(btn, host, headerRoot) {
    if (!btn) return false;
    var activeHost = (host && nodeIsConnected(host)) ? host : null;
    var activeRoot = headerRoot && nodeIsConnected(headerRoot) ? headerRoot :
      (activeHost && activeHost.parentElement ? activeHost.parentElement : fallbackHeaderRoot);
    if (!activeHost && !activeRoot) return false;
    if (activeHost) {
      fallbackHost = activeHost;
      lastFallbackHost = activeHost;
    }
    if (activeRoot) fallbackHeaderRoot = activeRoot;

    var geom = resolveHeaderGeometry(activeHost, activeRoot);
    var controls = collectHeaderControls(activeRoot, activeHost, btn, geom);
    var clusters = clusterHeaderControls(controls);
    var headerMid = geom.headerRect.left + geom.headerRect.width / 2;
    var minBoundLeft = Math.max(4, Math.round(geom.headerRect.left + 4));
    var maxBoundRight = Math.min(geom.vpW - 4, Math.round(geom.headerRect.right - 4));

    var candidates = [];
    function addCandidate(left, box) {
      var l = Math.round(left);
      if (l < minBoundLeft || l + box.size > maxBoundRight) return;
      for (var i = 0; i < candidates.length; i++) {
        if (Math.abs(candidates[i].left - l) < 2 && Math.abs(candidates[i].top - box.top) < 2) return;
      }
      candidates.push({ left: l, top: box.top, size: box.size });
    }

    // 1. Prefer left-adjacent to right-side clusters (utility pills / window controls).
    var rightClusters = clusters.filter(function (c) { return c.left >= headerMid; })
      .sort(function (a, b) { return a.left - b.left; });
    rightClusters.forEach(function (c) {
      var box = computeAlignedBox(c.items.slice(0, 3), geom);
      addCandidate(c.left - box.size - 8, box);
      addCandidate(c.left - box.size - 4, box);
    });

    // 2. Next prefer right-adjacent to left-side visible clusters (brand / menu).
    var leftClusters = clusters.filter(function (c) { return c.right <= headerMid; })
      .sort(function (a, b) { return b.right - a.right; });
    leftClusters.forEach(function (c) {
      var box = computeAlignedBox(c.items.slice(-3), geom);
      addCandidate(c.right + 8, box);
      addCandidate(c.right + 4, box);
    });

    // 3. Any center-straddling cluster: right-adjacent then left-adjacent.
    var centerClusters = clusters.filter(function (c) { return c.left < headerMid && c.right > headerMid; });
    centerClusters.forEach(function (c) {
      var rightBox = computeAlignedBox(c.items.slice(-3), geom);
      addCandidate(c.right + 8, rightBox);
      var leftBox = computeAlignedBox(c.items.slice(0, 3), geom);
      addCandidate(c.left - leftBox.size - 8, leftBox);
    });

    // 4. Default host rightmost edge (covers bare/minimal layouts without right clusters).
    var defaultBox = candidates.length ? { size: candidates[0].size, top: candidates[0].top } :
      computeAlignedBox(null, geom);
    if (geom.hostRect && geom.hostRect.width >= 40) {
      addCandidate(geom.hostRect.right - defaultBox.size - 6, defaultBox);
    }

    // Pass 1 & 1b: strict — zero bounding-box collision AND live elementFromPoint clear.
    // Hide btn from hit-testing ONCE for the entire probe phase without mutating
    // btn.style per candidate so Blink never runs synchronous RecalcStyle/Layout
    // inside the scan loop.
    var refNode = activeHost || activeRoot;
    var strictMatch = withButtonHiddenFromHitTest(btn, function () {
      var modalBlocked = false;
      for (var i = 0; i < candidates.length; i++) {
        var cand = candidates[i];
        if (overlapsAnyControl(cand.left, cand.top, cand.size, controls, 2)) continue;
        var res = probeFallbackSlotDetail(activeHost, cand.left, cand.top, cand.size);
        if (res.safe) return cand;
        if (res.modalOccluded) { modalBlocked = true; break; }
      }

      // Pass 1b: bounded scan inside host when an unmeasured fixed control covers
      // the direct adjacent slot. Skip if a modal dialog currently covers the bar.
      if (!modalBlocked && geom.hostRect && geom.hostRect.width >= 40) {
        var scanMin = Math.max(minBoundLeft, Math.round(geom.hostRect.left + 4));
        var scanMax = Math.min(maxBoundRight - defaultBox.size, Math.round(geom.hostRect.right - defaultBox.size - 4));
        for (var left = scanMax; left >= scanMin; left -= 8) {
          if (overlapsAnyControl(left, defaultBox.top, defaultBox.size, controls, 2)) continue;
          var sres = probeFallbackSlotDetail(activeHost, left, defaultBox.top, defaultBox.size);
          if (sres.safe) return { left: left, top: defaultBox.top, size: defaultBox.size };
          if (sres.modalOccluded) break;
        }
      }
      return null;
    });
    if (strictMatch) {
      setFallbackPosition(btn, strictMatch.left, strictMatch.top, strictMatch.size);
      lastFallbackHostRect = snapshotRect(refNode);
      return true;
    }

    // Pass 2: overlay-tolerant — when a full-width custom header covers the
    // spacer so elementFromPoint never hits host, still pick the best
    // non-overlapping anchored slot.
    for (var j = 0; j < candidates.length; j++) {
      var c2 = candidates[j];
      if (!overlapsAnyControl(c2.left, c2.top, c2.size, controls, 2)) {
        setFallbackPosition(btn, c2.left, c2.top, c2.size);
        lastFallbackHostRect = snapshotRect(refNode);
        return false;
      }
    }

    var finalLeft = candidates.length ? candidates[0].left : Math.max(minBoundLeft, maxBoundRight - defaultBox.size);
    setFallbackPosition(btn, finalLeft, defaultBox.top, defaultBox.size);
    lastFallbackHostRect = snapshotRect(refNode);
    return false;
  }

  function snapshotRect(node) {
    if (!node || typeof node.getBoundingClientRect !== "function") return null;
    var r = node.getBoundingClientRect();
    if (!r || r.width <= 0 || r.height <= 0) return null;
    return { left: r.left, top: r.top, right: r.right, bottom: r.bottom, width: r.width, height: r.height };
  }

  function rectShifted(prev, cur) {
    if (!prev && !cur) return false;
    if (!prev || !cur) return true;
    return Math.abs(prev.left - cur.left) > 1 ||
      Math.abs(prev.top - cur.top) > 1 ||
      Math.abs(prev.width - cur.width) > 1 ||
      Math.abs(prev.height - cur.height) > 1;
  }

  function fallbackFastPathHealthy(btn, host, headerRoot) {
    if (!btn || !nodeIsConnected(btn)) return false;
    var cs = safeComputedStyle(btn);
    if (cs) {
      if (cs.display === "none" || cs.visibility === "hidden") return false;
      var op = cs.opacity === "" || cs.opacity == null ? 1 : Number(cs.opacity);
      if (op <= 0) return false;
    }
    var rect = typeof btn.getBoundingClientRect === "function" ? btn.getBoundingClientRect() : null;
    if (!rect || rect.width <= 0 || rect.height <= 0) return false;
    var vpW = viewportWidth(), vpH = viewportHeight();
    if (rect.left < 0 || rect.top < 0 || (vpW > 0 && rect.right > vpW) || (vpH > 0 && rect.bottom > vpH))
      return false;
    var activeHost = (host && nodeIsConnected(host)) ? host : null;
    var activeRoot = (headerRoot && nodeIsConnected(headerRoot)) ? headerRoot :
      (activeHost && activeHost.parentElement ? activeHost.parentElement : null);
    var refNode = activeHost || activeRoot;
    if (refNode && rectShifted(lastFallbackHostRect, snapshotRect(refNode))) return false;
    if (document.elementFromPoint) {
      var hit = document.elementFromPoint(rect.left + rect.width / 2,
                                          rect.top + rect.height / 2);
      if (hit !== btn && !(btn.contains && btn.contains(hit)) && !isModalOcclusion(hit)) return false;
    }
    return true;
  }

  function currentFallbackPositionSafe(btn, host) {
    if (!btn) return false;
    var activeHost = (host && nodeIsConnected(host)) ? host : null;
    var activeRoot = (activeHost && activeHost.parentElement) || fallbackHeaderRoot;
    if (!activeHost && !activeRoot) return false;
    var rect = btn.getBoundingClientRect();
    if (!rect || rect.width <= 0 || rect.height <= 0) return false;
    var geom = resolveHeaderGeometry(activeHost, activeRoot);
    var controls = collectHeaderControls(activeRoot, activeHost, btn, geom);
    if (overlapsAnyControl(rect.left, rect.top, rect.width, controls, 2)) return false;
    return withButtonHiddenFromHitTest(btn, function () {
      var res = probeFallbackSlotDetail(activeHost, rect.left, rect.top, rect.width);
      return res.safe || res.modalOccluded;
    });
  }

  function scheduleFallbackPosition() {
    if (fallbackPositionTimer) return;
    fallbackPositionTimer = setTimeout(function () {
      fallbackPositionTimer = null;
      var btn = document.getElementById(BTN_ID);
      if (btn && btn.classList.contains("lumen-fallback") && (fallbackHost || fallbackHeaderRoot))
        placeFallbackButton(btn, fallbackHost, fallbackHeaderRoot);
    }, FALLBACK_POSITION_DEBOUNCE_MS);
  }

  function watchFallbackHost(host, headerRoot) {
    stopFallbackObservers();
    var root = headerRoot || (host && host.parentElement);
    if (!root) return;
    fallbackHeaderRoot = root;
    fallbackMutationObserver = new MutationObserver(scheduleFallbackPosition);
    try {
      // Omit "style" from attributeFilter so themes updating CSS custom
      // properties or inline styles on pointermove never thrash layout.
      fallbackMutationObserver.observe(root, {
        childList: true, subtree: true, attributes: true,
        attributeFilter: ["class", "hidden"]
      });
    } catch (e) {}
    if (typeof ResizeObserver !== "undefined") {
      try {
        fallbackResizeObserver = new ResizeObserver(scheduleFallbackPosition);
        fallbackResizeObserver.observe(root);
        if (host && host !== root) fallbackResizeObserver.observe(host);
        Array.from(root.children || []).forEach(function (node) {
          if (node !== host && node !== root) fallbackResizeObserver.observe(node);
        });
      } catch (e) {
        if (fallbackResizeObserver) fallbackResizeObserver.disconnect();
        fallbackResizeObserver = null;
      }
    }
    if (typeof window !== "undefined" && typeof window.addEventListener === "function") {
      fallbackResizeListener = function () { scheduleFallbackPosition(); };
      try { window.addEventListener("resize", fallbackResizeListener); } catch (e) {
        fallbackResizeListener = null;
      }
    }
    // One bounded settle pass catches late theme CSS/font layout shifts without
    // continuous polling.
    fallbackSettleTimer = setTimeout(function () {
      fallbackSettleTimer = null;
      var btn = document.getElementById(BTN_ID);
      if (btn && btn.classList.contains("lumen-fallback") && (fallbackHost || fallbackHeaderRoot))
        placeFallbackButton(btn, fallbackHost, fallbackHeaderRoot);
    }, 150);
  }

  function ensureFallbackButton(found) {
    var old = document.getElementById(BTN_ID);
    if (old) removeAccessButton(old);
    injectStyles();
    var btn = makeButton();
    btn.classList.add("lumen-fallback");
    btn.innerHTML = MOON_SVG;
    rememberPlacement(btn, "fallback");
    var host = findFallbackHost(found);
    if (!host && nodeIsConnected(lastFallbackHost)) host = lastFallbackHost;
    var headerRoot = (host && host.parentElement) || (found && found.bar && found.bar.parentElement) || null;
    var layer = ensureAccessLayer();
    layer.appendChild(btn);
    if (host || headerRoot) {
      if (host) host.classList.add("lumen-fallback-host");
      btn.classList.add("lumen-fallback-slot");
      placeFallbackButton(btn, host, headerRoot);
      watchFallbackHost(host, headerRoot);
    } else {
      setFallbackPosition(btn, 4, 4, 26);
    }
  }

  var observer = null;
  function startObserver(bar) {
    if (observer) observer.disconnect();
    // Scoped to the menubar node ONLY (never document.body) so it's cheap and
    // re-adds the button if React reconciles the bar and drops our child.
    observer = new MutationObserver(function () {
      if (!document.getElementById(BTN_ID)) {
        var f = findMenubar();
        if (f) {
          if (accessPlacementMode === "fallback" || currentThemeKey() || !isMenubarUsable(f))
            ensureFallbackButton(f);
          else ensureButton(f);
        }
      }
    });
    try { observer.observe(bar, { childList: true }); } catch (e) {}
  }

  // One anchor attempt. Returns true once the button is in the menubar.
  function attemptAnchor() {
    window.__lumenAnchorAttempts = (window.__lumenAnchorAttempts || 0) + 1;
    if (document.getElementById(BTN_ID)) return true;
    var f = findMenubar();
    window.__lumenLastFind = f ? "found" : "null";
    if (!f) return false;
    // Custom themes (or a hidden/collapsed/off-screen native menubar) use the
    // isolated access layer from their first frame. The default visible Steam
    // menubar keeps the native Help-side placement.
    if (currentThemeKey() || !isMenubarUsable(f)) ensureFallbackButton(f);
    else ensureButton(f);
    startObserver(f.bar);
    startAccessWatchdog();
    stopDocObserver();
    log("anchored full-moon button");
    // Steam has finished loading (the menubar exists): this is the moment to
    // check whether slsteam-moon actually injected, and warn if it didn't.
    maybeWarnSlsNotLoaded();
    maybeShowChangelog();
    return true;
  }

  // While unanchored, watch the document for the menubar being rendered instead
  // of only waiting out the retry timer below: when injection lands just before
  // the menubar paints, that timer is what makes the button appear up to a full
  // second late (measured 1.5-1.6 s attach->button in 2 of 13 boots). findMenubar
  // is a whole-document scan, so it is throttled — never more than one scan per
  // DOC_SCAN_THROTTLE_MS — to avoid loading the renderer while it paints. The
  // observer disconnects the moment the button is anchored (or retries give up).
  var docObserver = null, lastDocScan = 0, docScanPending = false;
  var DOC_SCAN_THROTTLE_MS = 200;

  function stopDocObserver() {
    if (!docObserver) return;
    try { docObserver.disconnect(); } catch (e) {}
    docObserver = null;
  }

  function docScan() {
    docScanPending = false;
    lastDocScan = Date.now();
    attemptAnchor();
  }

  function startDocObserver() {
    if (docObserver || typeof MutationObserver !== "function") return;
    docObserver = new MutationObserver(function () {
      if (docScanPending) return;
      if (document.getElementById(BTN_ID)) { stopDocObserver(); return; }
      var since = Date.now() - lastDocScan;
      if (since >= DOC_SCAN_THROTTLE_MS) { docScan(); return; }
      docScanPending = true;
      setTimeout(docScan, DOC_SCAN_THROTTLE_MS - since);
    });
    try {
      docObserver.observe(document.documentElement, { childList: true, subtree: true });
    } catch (e) { docObserver = null; }
  }

  // Anchor with retries. The menubar may not exist at first paint, and on a
  // COLD Steam start it can take well over 30s to render/stabilize — the menu
  // script is injected early. We retry fast for the first ~30s, then slower for
  // a few minutes, until the menubar appears. (The old code gave up after ~30s
  // and the re-add observer only starts AFTER a successful find, so a late
  // menubar left the button missing — the "button gone after restart" bug.)
  // The retry timer remains the guaranteed path; the observer above only makes
  // the common case faster.
  var attempts = 0;
  var MAX_ATTEMPTS = 150; // ~30s fast + ~4min slow; the shell always shows one
  function tryAnchor() {
    if (attemptAnchor()) return;
    attempts++;
    if (attempts <= MAX_ATTEMPTS) setTimeout(tryAnchor, attempts <= 30 ? 1000 : 2000);
    else {
      log("menubar not found after extended wait; giving up (graceful)");
      stopDocObserver();
    }
  }

  var missingChecks = 0;
  var accessWatchdogStarted = false;
  function startAccessWatchdog() {
    if (accessWatchdogStarted) return;
    accessWatchdogStarted = true;
    function checkAccess() {
      syncShellWebviewFlagFromRoute();
      var btn = document.getElementById(BTN_ID);
      var obstructed = false;
      // Our full-screen overlay intentionally sits above the native button.
      // It is not loss of access: closing the overlay exposes the same button.
      if (document.getElementById(OVERLAY_ID)) {
        missingChecks = 0;
        setTimeout(checkAccess, 2000);
        return;
      }
      // Theme changes are the only normal reset boundary. Choose the new
      // theme's final placement immediately: custom themes go straight to the
      // isolated fallback layer, while Steam's default returns beside Help.
      // This avoids the old native-for-one-cycle -> fallback jump.
      var themeKey = currentThemeKey();
      if (accessPlacementTheme !== null && accessPlacementTheme !== themeKey) {
        var restored = findMenubar();
        if (btn) removeAccessButton(btn);
        lastFallbackHost = null;
        if (themeKey) ensureFallbackButton(restored);
        else if (restored && isMenubarUsable(restored)) ensureButton(restored);
        else ensureFallbackButton(restored);
        if (restored) startObserver(restored.bar);
        missingChecks = 0;
        setTimeout(checkAccess, 2000);
        return;
      }
      if (btn && btn.classList.contains("lumen-fallback") && (fallbackHost || fallbackHeaderRoot)) {
        if (fallbackResizeObserver && fallbackFastPathHealthy(btn, fallbackHost, fallbackHeaderRoot)) {
          missingChecks = 0;
          setTimeout(checkAccess, 2000);
          return;
        }
        if (!currentFallbackPositionSafe(btn, fallbackHost)) {
          placeFallbackButton(btn, fallbackHost, fallbackHeaderRoot);
        }
      }
      if (btn) {
        // A native Help-side anchor remains where it was selected for this
        // theme session. Popups and theme transitions routinely make
        // elementFromPoint report another composited surface for one or two
        // checks; moving the button in response is both visible and wrong.
        if (accessPlacementMode === "native" && nodeIsConnected(btn)) {
          missingChecks = 0;
          setTimeout(checkAccess, 2000);
          return;
        }
        var cs = getComputedStyle(btn), rect = btn.getBoundingClientRect();
        var hit = null;
        if (rect.width > 0 && rect.height > 0 && document.elementFromPoint) {
          hit = document.elementFromPoint(rect.left + rect.width / 2,
                                          rect.top + rect.height / 2);
        }
        var reachable = !document.elementFromPoint || hit === btn || btn.contains(hit) || isModalOcclusion(hit);
        if (cs.display !== "none" && cs.visibility !== "hidden" &&
            Number(cs.opacity || 1) > 0 && rect.width > 0 && rect.height > 0 && reachable) {
          missingChecks = 0;
          setTimeout(checkAccess, 2000);
          return;
        }
        obstructed = true;
        removeAccessButton(btn);
      }
      missingChecks++;
      var found = findMenubar();
      if (found && !obstructed) {
        if (accessPlacementMode === "fallback" || themeKey) ensureFallbackButton(found);
        else ensureButton(found);
        startObserver(found.bar);
        missingChecks = 0;
      } else {
        // A destroyed native menubar is the exceptional case where keeping the
        // old position is impossible. Give React two reconciliation cycles,
        // then preserve access via the fallback layer.
        if (missingChecks >= 3 || obstructed) {
          ensureFallbackButton(found);
          missingChecks = 0;
        }
      }
      setTimeout(checkAccess, 2000);
    }
    setTimeout(checkAccess, 2000);
  }

  // Only anchor the menubar button in the main client shell. This script is
  // ALSO injected into the store/community web views (so the overlay can render
  // on top of them), but those have no Steam menubar — and their own page nav
  // can contain text matching our labels, which made findMenubar() inject a
  // stray moon button into the page header (the "gap" bug). In a web view we
  // only need the overlay globals, already exposed above; skip the button.
  var __lumenHost = (typeof location !== "undefined" && location.hostname) || "";
  if (window.__lumenBrowserTarget === true) {
    var reportBrowserVisibility = function () {
      call("__lumenViewVisibility", { visible: !document.hidden }).catch(function () {});
    };
    document.addEventListener("visibilitychange", reportBrowserVisibility);
    reportBrowserVisibility();
  }
  if (window.__lumenShellTarget === false || __lumenHost === "store.steampowered.com" ||
      __lumenHost === "steamcommunity.com") {
    log("web view (" + __lumenHost + "): overlay-only, no menubar button");
  } else {
    startDocObserver();
    tryAnchor();
  }
  log("loaded");
})();
