// LM-FRAGMENT Ryuu's Manifests account view + unified Accounts switcher helpers
// Assembled into the shared settings-menu IIFE immediately before 09-luatools-account.js.

  var RYUU_DISCORD_INVITE_URL = "https://discord.gg/manifests";

  // Exact 'R' glyph from the Syne 600 typeface and brand gradient used on
  // generator.ryuu.lol, rendered inline without any enclosing frame.
  var _ryuuMarkSeq = 0;
  var RYUU_MARK_PATH = "M1.97 22.5V1.5H14.38Q16.72 1.5 18.43 2.16Q20.15 2.83 21.09 4.21Q22.03 5.58 22.03 7.72Q22.03 9.15 21.54 10.17Q21.06 11.19 20.18 11.84Q19.31 12.49 18.16 12.84Q17.01 13.2 15.71 13.3L15.39 13.07Q17.46 13.1 18.82 13.44Q20.18 13.78 20.9 14.71Q21.61 15.63 21.61 17.41V22.5H17.95V17.61Q17.95 16.38 17.51 15.68Q17.07 14.98 16.02 14.71Q14.97 14.43 13.02 14.43H5.66V22.5ZM5.66 11.42H14.38Q16.33 11.42 17.33 10.44Q18.34 9.47 18.34 7.88Q18.34 6.36 17.33 5.53Q16.33 4.71 14.38 4.71H5.66Z";

  function ryuuMarkElement(className) {
    _ryuuMarkSeq += 1;
    var gradId = "lumen-ryuu-grad-" + _ryuuMarkSeq;
    var span = document.createElement("span");
    span.className = "lumen-ryuu-mark" + (className ? (" " + className) : "");
    span.setAttribute("aria-hidden", "true");
    span.innerHTML = '<svg viewBox="0 0 24 24" width="24" height="24" fill="none" aria-hidden="true">'
      + '<defs><linearGradient id="' + gradId + '" x1="0%" y1="0%" x2="100%" y2="100%">'
      + '<stop offset="0%" stop-color="#7b5cff"/>'
      + '<stop offset="50%" stop-color="#3b82f6"/>'
      + '<stop offset="100%" stop-color="#8b5cf6"/>'
      + '</linearGradient></defs>'
      + '<path d="' + RYUU_MARK_PATH + '" fill="url(#' + gradId + ')" fill-rule="evenodd"/>'
      + '</svg>';
    return span;
  }

  function ryuuStrings() {
    var pt = pickLang() === "pt-BR";
    return pt ? {
      accountsLabel: "Contas",
      accountsConnectCopy: "lua.tools e Ryuu",
      accountsChecking: "Verificando suas contas\u2026",
      accountsConnectedCount: "{count} conectadas",
      providerLuaTools: "lua.tools",
      providerRyuu: "Ryuu's Manifests",
      title: "Conta Ryuu's Manifests",
      connected: "Conectado",
      checking: "Verificando sua conta\u2026",
      intro: "Conecte sua conta do Ryuu's Manifests para baixar usando o limite da sua pr\u00f3pria conta (cota di\u00e1ria gratuita ou plano pago).",
      discordTitle: "Continuar com Discord",
      discordBody: "Abra o login oficial do Ryuu dentro do navegador do Steam.",
      discordButton: "Entrar com Discord",
      codeTitle: "Usar Auth Code",
      codeBody: "Execute /login no Discord do Ryuu e cole o Auth Code permanente (n\u00e3o o c\u00f3digo curto).",
      codePlaceholder: "Cole seu auth code",
      codeButton: "Continuar",
      waiting: "Aguardando autoriza\u00e7\u00e3o do Discord no Ryuu\u2026",
      signingIn: "Entrando\u2026",
      invalidCode: "Cole o Auth Code permanente do /login no Discord do Ryuu.",
      clearAfter: "Limpar o Discord do Steam depois",
      clearAfterHint: "Desconecta o Discord apenas do navegador do Steam. Sua sess\u00e3o do Ryuu continua ativa.",
      logout: "Sair do Ryuu",
      joinDiscord: "Entrar no Discord do Ryuu",
      quotaLeft: "{left} de {limit} downloads restantes hoje",
      quotaExhausted: "Limite di\u00e1rio atingido ({used}/{limit})",
      unavailable: "Atualize o plugin LuaTools para conectar sua conta do Ryuu.",
    } : {
      accountsLabel: "Accounts",
      accountsConnectCopy: "lua.tools & Ryuu",
      accountsChecking: "Checking your accounts\u2026",
      accountsConnectedCount: "{count} connected",
      providerLuaTools: "lua.tools",
      providerRyuu: "Ryuu's Manifests",
      title: "Ryuu's Manifests account",
      connected: "Connected",
      checking: "Checking your account\u2026",
      intro: "Connect your Ryuu's Manifests account to download using your own account limit (free daily quota or paid plan).",
      discordTitle: "Continue with Discord",
      discordBody: "Open the official Ryuu sign-in inside Steam's browser.",
      discordButton: "Sign in with Discord",
      codeTitle: "Use Auth Code",
      codeBody: "Run /login in Ryuu's Discord and paste your permanent Auth Code (not the short login code).",
      codePlaceholder: "Paste your auth code",
      codeButton: "Continue",
      waiting: "Waiting for Discord authorization on Ryuu\u2026",
      signingIn: "Signing in\u2026",
      invalidCode: "Paste the permanent Auth Code from /login in Ryuu's Discord.",
      clearAfter: "Clear Discord from Steam afterwards",
      clearAfterHint: "Signs Discord out of Steam's browser only. Your Ryuu session stays connected.",
      logout: "Sign out of Ryuu",
      joinDiscord: "Join Ryuu's Discord",
      quotaLeft: "{left} of {limit} downloads left today",
      quotaExhausted: "Daily limit reached ({used}/{limit})",
      unavailable: "Update the LuaTools plugin to connect your Ryuu account.",
    };
  }

  function ryuuFormatQuota(quota, S) {
    if (!quota || typeof quota.dailyLimit !== "number" || quota.dailyLimit <= 0) return "";
    var remaining = typeof quota.downloadsRemaining === "number"
      ? Math.max(0, quota.downloadsRemaining)
      : Math.max(0, quota.dailyLimit - (Number(quota.dailyUsage) || 0));
    if (remaining <= 0) {
      return S.quotaExhausted
        .replace("{used}", String(quota.dailyUsage != null ? quota.dailyUsage : quota.dailyLimit))
        .replace("{limit}", String(quota.dailyLimit));
    }
    return S.quotaLeft
      .replace("{left}", String(remaining))
      .replace("{limit}", String(quota.dailyLimit));
  }

  function ryuuBuildConnectedAccount(status, options) {
    var S = ryuuStrings();
    options = options || {};

    var root = document.createElement("div");
    root.className = "lumen-account-card lumen-account-connected-view";
    var profile = document.createElement("div");
    profile.className = "lumen-account-connected";
    var avatar = document.createElement("span");
    avatar.className = "lumen-account-connected-avatar";
    var avatarUrl = typeof luaToolsSafeAvatar === "function"
      ? luaToolsSafeAvatar(status && status.account && status.account.avatarUrl) : "";
    if (avatarUrl) {
      var img = document.createElement("img");
      img.src = avatarUrl;
      img.alt = "";
      avatar.appendChild(img);
    } else if (typeof LUA_TOOLS_USER_SVG === "string") {
      avatar.innerHTML = LUA_TOOLS_USER_SVG;
    }

    var identity = document.createElement("span");
    identity.className = "lumen-account-connected-identity";
    var name = document.createElement("strong");
    name.textContent = (status && status.account && status.account.displayName) || "Ryuu's Manifests";
    var state = document.createElement("small");
    state.textContent = S.connected;
    identity.appendChild(name);
    identity.appendChild(state);

    var quotaCopy = ryuuFormatQuota(status && status.quota, S);
    if (quotaCopy) {
      var quotaNode = document.createElement("span");
      quotaNode.className = "lumen-account-quota";
      quotaNode.textContent = quotaCopy;
      identity.appendChild(quotaNode);
    }

    var logout = typeof luaToolsButton === "function"
      ? luaToolsButton(S.logout, false)
      : (function () {
          var b = document.createElement("button");
          b.type = "button";
          b.className = "lumen-account-button";
          b.textContent = S.logout;
          return b;
        })();
    logout.className += " lumen-account-logout";

    var statusNode = document.createElement("div");
    statusNode.className = "lumen-account-status";
    statusNode.setAttribute("aria-live", "polite");
    logout.addEventListener("click", function () {
      if (typeof options.onLogout === "function") options.onLogout(logout, statusNode);
    });

    profile.appendChild(avatar);
    profile.appendChild(identity);
    profile.appendChild(logout);
    root.appendChild(profile);
    root.appendChild(statusNode);
    return { node: root, statusNode: statusNode, logout: logout };
  }

  var _ryuuAuthStatusCache = null;

  function renderRyuuAccount(panel, hooks) {
    hooks = hooks || {};
    var S = ryuuStrings();
    var renderedKey = null;

    function notify(status) {
      if (typeof hooks.onStatus === "function") hooks.onStatus(status);
    }

    function applyStatus(status) {
      var key = JSON.stringify({
        configured: !!(status && status.configured),
        displayName: status && status.account && status.account.displayName || "",
        avatarUrl: status && status.account && status.account.avatarUrl || "",
        quota: status && status.quota || null,
      });
      notify(status);
      if (renderedKey === key) return;
      renderedKey = key;
      panel.textContent = "";
      if (status && status.configured) renderConnected(status);
      else renderSignedOut();
    }

    function refresh(opts) {
      var background = !!(opts && opts.background);
      var forceRefresh = !!(opts && opts.forceRefresh);
      return call("GetRyuuAuthStatus", { refresh: forceRefresh }).then(luaToolsParse).then(function (status) {
        if (!(status && status.success)) {
          var errMsg = (status && status.error) || "";
          if (/unknown method/i.test(errMsg)) {
            throw new Error(S.unavailable);
          }
          throw new Error(errMsg || "status unavailable");
        }
        _ryuuAuthStatusCache = status;
        applyStatus(status);
        return status;
      }).catch(function (error) {
        if (background && renderedKey !== null) return;
        panel.textContent = "";
        var node = document.createElement("div");
        node.className = "lumen-err";
        node.textContent = (error && error.message) ? error.message : String(error);
        panel.appendChild(node);
      });
    }

    function authChanged() {
      _ryuuAuthStatusCache = null;
      renderedKey = null;
      if (typeof hooks.onAuthChanged === "function") hooks.onAuthChanged();
      return refresh({ forceRefresh: false });
    }

    function clearPreference() {
      try { return localStorage.getItem("lumen.luaTools.clearDiscordAfterLogin") !== "0"; }
      catch (e) { return true; }
    }

    function saveClearPreference(value) {
      try { localStorage.setItem("lumen.luaTools.clearDiscordAfterLogin", value ? "1" : "0"); }
      catch (e) {}
    }

    function preferenceRow() {
      var row = document.createElement("label");
      row.className = "lumen-account-method-option";
      var copy = document.createElement("span");
      var strong = document.createElement("strong");
      strong.textContent = S.clearAfter;
      var small = document.createElement("small");
      small.textContent = S.clearAfterHint;
      copy.appendChild(strong);
      copy.appendChild(small);
      var toggle = document.createElement("span");
      toggle.className = "lumen-sw lumen-account-retention-switch";
      var input = document.createElement("input");
      input.type = "checkbox";
      input.checked = clearPreference();
      input.setAttribute("aria-label", S.clearAfter);
      var slider = document.createElement("span");
      slider.className = "sl";
      toggle.appendChild(input);
      toggle.appendChild(slider);
      row.appendChild(copy);
      row.appendChild(toggle);
      input.addEventListener("change", function () { saveClearPreference(input.checked); });
      return { node: row, input: input };
    }

    function renderSignedOut() {
      var grid = document.createElement("div");
      grid.className = "lumen-account-login-grid";

      var discord = document.createElement("section");
      discord.setAttribute("data-method", "discord");
      var discordIcon = document.createElement("span");
      discordIcon.className = "lumen-account-method-icon";
      discordIcon.innerHTML = LUA_TOOLS_DISCORD_SVG;
      var discordTitle = document.createElement("h3");
      discordTitle.textContent = S.discordTitle;
      var discordBody = document.createElement("p");
      discordBody.textContent = S.discordBody;
      var discordButton = luaToolsButton("", false);
      discordButton.className += " discord";
      var discordButtonIcon = document.createElement("span");
      discordButtonIcon.className = "lumen-account-button-icon";
      discordButtonIcon.innerHTML = LUA_TOOLS_DISCORD_SVG;
      var discordButtonLabel = document.createElement("span");
      discordButtonLabel.textContent = S.discordButton;
      discordButton.appendChild(discordButtonIcon);
      discordButton.appendChild(discordButtonLabel);
      var preference = preferenceRow();
      discord.appendChild(discordIcon);
      discord.appendChild(discordTitle);
      discord.appendChild(discordBody);
      discord.appendChild(discordButton);
      discord.appendChild(preference.node);

      var code = document.createElement("section");
      code.setAttribute("data-method", "code");
      var codeIcon = document.createElement("span");
      codeIcon.className = "lumen-account-method-icon code";
      codeIcon.innerHTML = LUA_TOOLS_CODE_SVG;
      var codeTitle = document.createElement("h3");
      codeTitle.textContent = S.codeTitle;
      var codeBody = document.createElement("p");
      codeBody.textContent = S.codeBody;
      var codeRow = document.createElement("div");
      codeRow.className = "lumen-account-code-row";
      var codeInput = document.createElement("input");
      codeInput.type = "text";
      codeInput.className = "lumen-ryuu-code-input";
      codeInput.maxLength = 128;
      codeInput.autocomplete = "off";
      codeInput.spellcheck = false;
      codeInput.placeholder = S.codePlaceholder;
      codeInput.setAttribute("aria-label", S.codeTitle);
      var codeButton = luaToolsButton(S.codeButton, false);
      codeRow.appendChild(codeInput);
      codeRow.appendChild(codeButton);
      code.appendChild(codeIcon);
      code.appendChild(codeTitle);
      code.appendChild(codeBody);
      code.appendChild(codeRow);

      grid.appendChild(discord);
      grid.appendChild(code);

      var discordHandoff = luaToolsHandoff(discord);
      var codeHandoff = luaToolsHandoff(code);
      var statusNode = document.createElement("div");
      statusNode.className = "lumen-account-status";
      statusNode.setAttribute("aria-live", "polite");

      var footer = document.createElement("div");
      footer.className = "lumen-account-footer-links";
      var discordLink = document.createElement("a");
      discordLink.href = RYUU_DISCORD_INVITE_URL;
      discordLink.target = "_blank";
      discordLink.rel = "noopener noreferrer";
      discordLink.textContent = S.joinDiscord;
      discordLink.addEventListener("click", function (event) {
        if (event && typeof event.preventDefault === "function") event.preventDefault();
        call("__lumenOpenExternalUrl", { url: RYUU_DISCORD_INVITE_URL }).catch(function () {});
      });
      footer.appendChild(discordLink);

      panel.appendChild(grid);
      panel.appendChild(statusNode);
      panel.appendChild(footer);

      codeInput.addEventListener("input", function () {
        codeInput.value = String(codeInput.value || "").replace(/\s+/g, "");
      });

      function finishLogin(usedDiscord) {
        var cleanup = usedDiscord && preference.input.checked
          ? luaToolsClearDiscord()
          : Promise.resolve();
        return Promise.resolve(cleanup).then(authChanged);
      }

      function submitCode() {
        var cleaned = String(codeInput.value || "").replace(/\s+/g, "");
        codeInput.value = cleaned;
        if (cleaned.length < 4 || cleaned.length > 128) {
          statusNode.textContent = S.invalidCode;
          statusNode.className = "lumen-account-status error";
          codeInput.focus();
          return;
        }
        codeButton.disabled = true;
        codeHandoff(true);
        statusNode.textContent = S.signingIn;
        statusNode.className = "lumen-account-status";
        call("LoginRyuuWithCode", { code: cleaned, contentScriptQuery: "" })
          .then(luaToolsParse)
          .then(function (result) {
            if (!(result && result.success && result.configured)) {
              throw new Error((result && result.error) || "sign-in failed");
            }
            _ryuuAuthStatusCache = result;
            return finishLogin(false);
          })
          .catch(function (error) {
            codeButton.disabled = false;
            codeHandoff(false);
            statusNode.textContent = error && error.message ? error.message : String(error);
            statusNode.className = "lumen-account-status error";
          });
      }

      codeButton.addEventListener("click", submitCode);
      codeInput.addEventListener("keydown", function (event) {
        if (event.key === "Enter") submitCode();
      });

      discordButton.addEventListener("click", function () {
        discordButton.disabled = true;
        discordHandoff(true);
        statusNode.textContent = S.signingIn;
        statusNode.className = "lumen-account-status";
        call("__lumenRyuuLoginOpen", {}).then(luaToolsParse).then(function (opened) {
          if (!(opened && opened.ok)) {
            throw new Error("Steam could not open the Discord authorization window.");
          }
          statusNode.textContent = S.waiting;
          var began = Date.now();
          function poll() {
            if (!document.getElementById(OVERLAY_ID) || panel.style.display === "none") {
              call("__lumenRyuuLoginClose", {}).catch(function () {});
              return;
            }
            call("__lumenRyuuLoginPoll", {}).then(luaToolsParse).then(function (state) {
              if (state && state.status === "done" && state.configured) {
                call("__lumenRyuuLoginClose", {}).catch(function () {});
                _ryuuAuthStatusCache = {
                  success: true,
                  configured: true,
                  account: state.account || null,
                  quota: state.quota || null,
                };
                finishLogin(true);
                return;
              }
              if (state && (state.status === "error" || state.status === "timeout")) {
                throw new Error(state.error || "Discord sign-in did not complete.");
              }
              if (Date.now() - began > 300000) {
                throw new Error("Discord sign-in timed out.");
              }
              setTimeout(poll, 1000);
            }).catch(function (error) {
              call("__lumenRyuuLoginClose", {}).catch(function () {});
              discordButton.disabled = false;
              discordHandoff(false);
              statusNode.textContent = error && error.message ? error.message : String(error);
              statusNode.className = "lumen-account-status error";
            });
          }
          setTimeout(poll, 1000);
        }).catch(function (error) {
          call("__lumenRyuuLoginClose", {}).catch(function () {});
          discordButton.disabled = false;
          discordHandoff(false);
          statusNode.textContent = error && error.message ? error.message : String(error);
          statusNode.className = "lumen-account-status error";
        });
      });
    }

    function renderConnected(status) {
      var view = ryuuBuildConnectedAccount(status, {
        onLogout: function (logout, statusNode) {
          logout.disabled = true;
          call("LogoutRyuu", {}).then(luaToolsParse).then(function (result) {
            if (!(result && result.success)) {
              throw new Error((result && result.error) || "logout failed");
            }
            return authChanged();
          }).catch(function (error) {
            logout.disabled = false;
            statusNode.textContent = error && error.message ? error.message : String(error);
            statusNode.className = "lumen-account-status error";
          });
        },
      });
      panel.appendChild(view.node);
    }

    if (_ryuuAuthStatusCache) {
      applyStatus(_ryuuAuthStatusCache);
      return refresh({ background: true, forceRefresh: true });
    }
    panel.textContent = "";
    panel.appendChild(luaToolsLoadingEl(S.checking));
    return refresh({ forceRefresh: true });
  }
