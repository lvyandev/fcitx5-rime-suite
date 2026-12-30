// dict-assist v6: Youdao dict + Color Swatch + Async AI Translate (ofy) + AI Command Gen (oai) + 💡 Guide Bar + Instant Converter Bar
(function () {
  const EN_WORD_RE = /^[A-Za-z][A-Za-z'-]{2,23}$/;
  const HEX6_RE = /^#([0-9a-fA-F]{6})$/;
  const HEX3_RE = /^#([0-9a-fA-F]{3})$/;
  const FLUTTER_HEX_RE = /^0x([0-9a-fA-F]{8})$/i;
  const TS_SEC_RE = /^1[5-9]\d{8}$/;
  const TS_MS_RE = /^1[5-9]\d{11}$/;
  const HEX_NUM_RE = /^0x([0-9a-fA-F]{1,12})$/i;
  const BIN_NUM_RE = /^0b([01]{4,32})$/i;
  const UNIT_RE = /^(\d+(?:\.\d+)?)\s*(kb|mb|gb|tb|kib|mib|gib|tib)$/i;
  const FX_RE = /^(\d+(?:\.\d+)?)\s*(usd|eur|gbp|jpy|hkd|cny|rmb)$/i;
  const BRIDGE_URL = 'http://127.0.0.1:19876';

  const FALLBACK_RATES_TO_CNY = {
    USD: 7.25,
    EUR: 7.85,
    GBP: 9.18,
    JPY: 0.048,
    HKD: 0.93,
    CNY: 1.0,
    RMB: 1.0,
  };
  let liveRatesToCny = Object.assign({}, FALLBACK_RATES_TO_CNY);
  let fxLastFetch = 0;

  const cache = new Map();
  const aiCache = new Map();
  const MAX_CACHE = 400;

  let origSetCandidates = null;
  let origHidePanel = null;
  let origUpdateInputPanel = null;
  let timer = null;
  let aiTimer = null;
  let seq = 0;
  let aiSeq = 0;
  let lastArgs = null;
  let aiMode = ''; // '' | 'translate' | 'cmd'
  let lastRawPreedit = '';
  let lastVisiblePreedit = '';

  function parseColorHex(text) {
    if (!text || typeof text !== 'string') return null;
    const t = text.trim();
    let m = HEX6_RE.exec(t);
    if (m) return '#' + m[1].toUpperCase();
    m = HEX3_RE.exec(t);
    if (m) {
      const h = m[1].toUpperCase();
      return '#' + h[0] + h[0] + h[1] + h[1] + h[2] + h[2];
    }
    m = FLUTTER_HEX_RE.exec(t);
    if (m) return '#' + m[1].slice(2).toUpperCase();
    return null;
  }

  function renderColorSwatches() {
    requestAnimationFrame(() => {
      const nodes = document.querySelectorAll('.fcitx-candidate .fcitx-text');
      for (let i = 0; i < nodes.length; i++) {
        const el = nodes[i];
        const prev = el.querySelector('.fcitx-color-swatch');
        if (prev) prev.remove();
        const hex = parseColorHex(el.textContent || '');
        if (hex) {
          const dot = document.createElement('span');
          dot.className = 'fcitx-color-swatch';
          dot.style.backgroundColor = hex;
          el.insertBefore(dot, el.firstChild);
        }
      }
    });
  }

  function removeBottomBar() {
    const old = document.getElementById('fcitx-ai-tr-bar');
    if (old) old.remove();
  }

  function renderBottomBar(icon, displayText, commitValue, isLoading, accentRgba) {
    requestAnimationFrame(() => {
      removeBottomBar();
      if (!displayText) return;
      const panel = document.querySelector('.fcitx-panel') || document.body;
      if (!panel) return;
      const bar = document.createElement('div');
      bar.id = 'fcitx-ai-tr-bar';
      const bg = accentRgba || 'rgba(47,107,255,0.11)';
      const bd = accentRgba ? accentRgba.replace('0.11', '0.30') : 'rgba(47,107,255,0.28)';
      bar.style.cssText =
        'margin:4px 8px 6px;padding:5px 10px;border-radius:8px;font-size:12.5px;' +
        'background:' + bg + ';border:1px solid ' + bd + ';' +
        'color:inherit;display:flex;align-items:center;justify-content:space-between;' +
        'gap:10px;cursor:pointer;user-select:none;';
      const left = document.createElement('span');
      left.textContent = (isLoading ? '⏳ ' : icon + ' ') + displayText;
      left.style.cssText = 'font-weight:500;white-space:normal;word-break:break-word;font-family:-apple-system,SF Mono,Menlo,sans-serif;';
      bar.appendChild(left);
      if (!isLoading && commitValue) {
        const hint = document.createElement('span');
        hint.textContent = '点击 / ⌃⌥C 上屏';
        hint.style.cssText = 'font-size:11px;opacity:0.68;white-space:nowrap;';
        bar.appendChild(hint);
        bar.addEventListener('mousedown', (ev) => {
          ev.preventDefault();
          ev.stopPropagation();
          if (typeof curl === 'function') {
            curl(BRIDGE_URL + '/commit', {
              method: 'POST',
              json: { text: commitValue },
              timeout: 1500,
            }).catch(() => {});
          }
        });
      }
      panel.appendChild(bar);
      if (typeof window.fcitx.resize === 'function') {
        try {
          window.fcitx.resize(0, 0, false, false);
        } catch (_) {}
      }
    });
  }

  function pad2(n) {
    return n < 10 ? '0' + n : String(n);
  }

  function formatLocalTs(ms) {
    const d = new Date(ms);
    if (isNaN(d.getTime())) return null;
    const s =
      d.getFullYear() + '-' + pad2(d.getMonth() + 1) + '-' + pad2(d.getDate()) +
      ' ' + pad2(d.getHours()) + ':' + pad2(d.getMinutes()) + ':' + pad2(d.getSeconds());
    return s;
  }

  function maybeRefreshFx() {
    const now = Date.now();
    if (now - fxLastFetch < 6 * 3600 * 1000) return;
    fxLastFetch = now;
    if (typeof curl !== 'function') return;
    curl('https://open.er-api.com/v6/latest/CNY', { method: 'GET', timeout: 2000 })
      .then((res) => {
        if (!res || res.status !== 200 || !res.data) return;
        const j = JSON.parse(res.data);
        const r = j && j.rates;
        if (r && r.USD > 0) {
          for (const code of ['USD', 'EUR', 'GBP', 'JPY', 'HKD']) {
            if (r[code] > 0) liveRatesToCny[code] = 1 / r[code];
          }
        }
      })
      .catch(() => {});
  }

  function computeInstantConversion(raw) {
    if (!raw || typeof raw !== 'string') return null;
    const t = raw.trim();
    if (!t || t.length > 36) return null;

    if (TS_SEC_RE.test(t) || TS_MS_RE.test(t)) {
      const ms = t.length === 10 ? Number(t) * 1000 : Number(t);
      const local = formatLocalTs(ms);
      if (local) {
        return {
          icon: '⏱️',
          display: local + (t.length === 10 ? ' (秒)' : ' (毫秒)'),
          commit: local,
          accent: 'rgba(16,185,129,0.11)',
        };
      }
    }

    let m = HEX_NUM_RE.exec(t);
    if (m && !FLUTTER_HEX_RE.test(t)) {
      const dec = parseInt(m[1], 16);
      if (Number.isFinite(dec)) {
        return {
          icon: '🔢',
          display: 'DEC ' + dec.toLocaleString('en-US') + ' · BIN ' + (dec <= 65535 ? '0b' + dec.toString(2) : '—'),
          commit: String(dec),
          accent: 'rgba(139,92,246,0.11)',
        };
      }
    }

    m = BIN_NUM_RE.exec(t);
    if (m) {
      const dec = parseInt(m[1], 2);
      if (Number.isFinite(dec)) {
        return {
          icon: '🔢',
          display: 'DEC ' + dec + ' · HEX 0x' + dec.toString(16).toUpperCase(),
          commit: String(dec),
          accent: 'rgba(139,92,246,0.11)',
        };
      }
    }

    m = UNIT_RE.exec(t);
    if (m) {
      const val = parseFloat(m[1]);
      const u = m[2].toLowerCase();
      const map = { kb: 1024, kib: 1024, mb: 1024 ** 2, mib: 1024 ** 2, gb: 1024 ** 3, gib: 1024 ** 3, tb: 1024 ** 4, tib: 1024 ** 4 };
      const bytes = Math.round(val * (map[u] || 1));
      const alt = bytes >= 1024 ** 3
        ? (bytes / 1024 ** 3).toFixed(2) + ' GB'
        : bytes >= 1024 ** 2
          ? (bytes / 1024 ** 2).toFixed(2) + ' MB'
          : (bytes / 1024).toFixed(1) + ' KB';
      return {
        icon: '💾',
        display: bytes.toLocaleString('en-US') + ' B (' + alt + ')',
        commit: String(bytes),
        accent: 'rgba(14,165,233,0.11)',
      };
    }

    m = FX_RE.exec(t);
    if (m) {
      maybeRefreshFx();
      const val = parseFloat(m[1]);
      const code = m[2].toUpperCase();
      if (code === 'CNY' || code === 'RMB') {
        const usd = (val / liveRatesToCny.USD).toFixed(2);
        const eur = (val / liveRatesToCny.EUR).toFixed(2);
        return {
          icon: '💱',
          display: '≈ $' + usd + ' USD · €' + eur + ' EUR',
          commit: '$' + usd,
          accent: 'rgba(245,158,11,0.11)',
        };
      }
      const rate = liveRatesToCny[code];
      if (rate) {
        const cny = (val * rate).toFixed(2);
        return {
          icon: '💱',
          display: '≈ ¥' + cny + ' CNY (1 ' + code + '≈' + rate.toFixed(code === 'JPY' ? 4 : 2) + ')',
          commit: '¥' + cny,
          accent: 'rgba(245,158,11,0.11)',
        };
      }
    }

    return null;
  }

  function syncLatestBridge(src, text) {
    if (typeof curl !== 'function' || !text) return;
    curl(BRIDGE_URL + '/set-latest', {
      method: 'POST',
      json: { source: src || '', text: text },
      timeout: 800,
    }).catch(() => {});
  }

  function trimGloss(raw, maxLen) {
    if (!raw || typeof raw !== 'string') return '';
    let s = raw.replace(/\s+/g, ' ').trim();
    if (s.length > maxLen) {
      const cut = s.split(/[;；，,]/)[0];
      s = cut.length <= maxLen + 2 ? cut : s.slice(0, maxLen) + '…';
    }
    return s;
  }

  function putCache(map, key, val) {
    if (map.size >= MAX_CACHE) {
      const firstKey = map.keys().next().value;
      map.delete(firstKey);
    }
    map.set(key, val);
  }

  function cloneWithHint(cands, idx, hint) {
    return cands.map((c, i) => {
      if (i !== idx || !hint || (c.comment && c.comment.trim().length > 0)) return c;
      return Object.assign({}, c, { comment: hint, spaceBetweenComment: true });
    });
  }

  function formatRichDict(json) {
    const wordObj = json && json.ec && json.ec.word;
    if (!wordObj) return '';
    const rawPhone = (wordObj.usphone || wordObj.ukphone || '').trim();
    const phone = rawPhone ? '/' + rawPhone.split(/[;；,]/)[0].trim() + '/' : '';
    const trs = Array.isArray(wordObj.trs) ? wordObj.trs : [];
    let pos = '';
    let tran = '';
    for (let i = 0; i < trs.length; i++) {
      const item = trs[i];
      if (item && item.tran) {
        pos = (item.pos || '').trim();
        tran = trimGloss(item.tran, phone ? 16 : 24);
        break;
      }
    }
    if (!tran) return '';
    const parts = [];
    if (phone) parts.push(phone);
    if (pos) parts.push(pos);
    parts.push(tran);
    return parts.join(' ');
  }

  async function fetchRich(word) {
    try {
      const url = 'https://dict.youdao.com/jsonapi_s?doctype=json&jsonversion=4&le=en&q=' + encodeURIComponent(word);
      const res = await curl(url, { method: 'GET', timeout: 1500 });
      if (!res || res.status !== 200 || !res.data) return '';
      return formatRichDict(JSON.parse(res.data));
    } catch (_) {
      return '';
    }
  }

  async function fetchSuggest(word) {
    try {
      const url = 'https://dict.youdao.com/suggest?num=1&doctype=json&q=' + encodeURIComponent(word);
      const res = await curl(url, { method: 'GET', timeout: 1200 });
      if (!res || res.status !== 200 || !res.data) return '';
      const json = JSON.parse(res.data);
      const entries = json && json.data && json.data.entries;
      if (!Array.isArray(entries) || entries.length === 0) return '';
      return trimGloss(entries[0].explain || '', 26);
    } catch (_) {
      return '';
    }
  }

  async function lookup(word, mySeq) {
    if (typeof curl !== 'function') return;
    let hint = await fetchRich(word);
    if (!hint && mySeq === seq) {
      hint = await fetchSuggest(word);
    }
    putCache(cache, word, hint);
    if (mySeq !== seq || !lastArgs || !hint) return;
    const cands = lastArgs[0];
    const highlighted = lastArgs[1];
    if (!Array.isArray(cands) || highlighted < 0 || highlighted >= cands.length) return;
    const current = cands[highlighted];
    if (!current || (current.text || '').trim().toLowerCase() !== word) return;
    const patched = lastArgs.slice();
    patched[0] = cloneWithHint(cands, highlighted, hint);
    origSetCandidates.apply(window.fcitx, patched);
    renderColorSwatches();
  }

  async function lookupAi(mode, zhText, myAiSeq) {
    if (typeof curl !== 'function') return;
    const ep = mode === 'cmd' ? '/cmd' : '/translate';
    const icon = mode === 'cmd' ? '🤖' : '🌐';
    const accent = mode === 'cmd' ? 'rgba(16,185,129,0.11)' : 'rgba(47,107,255,0.11)';
    const payload = mode === 'cmd' ? { text: zhText } : { text: zhText, direction: 'en' };
    try {
      const res = await curl(BRIDGE_URL + ep, { method: 'POST', json: payload, timeout: 6500 });
      if (myAiSeq !== aiSeq || aiMode !== mode) return;
      if (res && res.status === 200 && res.data) {
        const json = JSON.parse(res.data);
        if (json && json.ok && json.result) {
          putCache(aiCache, mode + ':' + zhText, json.result);
          renderBottomBar(icon, json.result, json.result, false, accent);
          return;
        }
      }
      renderBottomBar(icon, mode === 'cmd' ? '命令生成暂不可用' : '翻译暂不可用', '', true, accent);
    } catch (_) {
      if (myAiSeq === aiSeq && aiMode === mode) {
        renderBottomBar(icon, '本地 AI 桥接未就绪', '', true, accent);
      }
    }
  }

  function scheduleAi(mode, zhText) {
    aiSeq += 1;
    const myAiSeq = aiSeq;
    if (aiTimer) {
      clearTimeout(aiTimer);
      aiTimer = null;
    }
    if (!mode || !zhText || zhText.length < 1) {
      removeBottomBar();
      return;
    }
    const icon = mode === 'cmd' ? '🤖' : '🌐';
    const accent = mode === 'cmd' ? 'rgba(16,185,129,0.11)' : 'rgba(47,107,255,0.11)';
    // Don't send palette guide placeholder strings to AI; show clear usage tip instead
    if (zhText.startsWith('🤖') || zhText.startsWith('🌐') || zhText.startsWith('💡')) {
      const tip = mode === 'cmd'
        ? '直接打双拼描述需求（如：查8080端口、找大于100M的文件）→ 点此或 ⌃⌥C 上屏'
        : '直接打双拼写中文（如：明天上午十点开会）→ 点此或 ⌃⌥C 上屏';
      renderBottomBar('💡', tip, '', false, accent);
      return;
    }
    const key = mode + ':' + zhText;
    if (aiCache.has(key)) {
      const cached = aiCache.get(key);
      renderBottomBar(icon, cached, cached, false, accent);
      syncLatestBridge(zhText, cached);
      return;
    }
    const shortQ = zhText.length > 16 ? zhText.slice(0, 16) + '…' : zhText;
    renderBottomBar(icon, mode === 'cmd' ? 'AI 生成「' + shortQ + '」命令中…' : 'AI 译英「' + shortQ + '」中…', '', true, accent);
    aiTimer = setTimeout(() => lookupAi(mode, zhText, myAiSeq), 360);
  }

  function extractAiQuery(candText) {
    const cleanCand = (candText || '').trim();
    const rawPre = (lastVisiblePreedit || '')
      .replace(/〔[^〕]*〕/g, '')
      .replace(/^(?:oai|ofy)\s*/i, '')
      .replace(/\s+/g, '')
      .trim();
    // When numbers/segments split Rime preedit (e.g. "查8080端口"), keep the full Chinese+digit preedit
    if (rawPre && /[\u4e00-\u9fff]/.test(rawPre)) {
      if (!cleanCand || rawPre.length > cleanCand.length) {
        if (cleanCand && !rawPre.endsWith(cleanCand) && /[a-zA-Z]+$/.test(rawPre)) {
          return rawPre.replace(/[a-zA-Z']+$/, '') + cleanCand;
        }
        return rawPre;
      }
    }
    return cleanCand;
  }

  function wrappedUpdateInputPanel() {
    const args = Array.prototype.slice.call(arguments);
    const combined = (args[0] || '') + ' ' + (args[1] || '') + ' ' + (args[2] || '');
    lastVisiblePreedit = ((args[0] || '') + (args[1] || '')).trim();
    lastRawPreedit = lastVisiblePreedit.replace(/\s+/g, '').trim();

    let nextMode = '';
    if (combined.indexOf('🤖 AI命令') !== -1) nextMode = 'cmd';
    else if (combined.indexOf('🌐 译英') !== -1) nextMode = 'translate';

    if (aiMode && aiMode !== nextMode) {
      aiSeq += 1;
      if (aiTimer) {
        clearTimeout(aiTimer);
        aiTimer = null;
      }
      removeBottomBar();
    }
    aiMode = nextMode;

    const r = origUpdateInputPanel.apply(window.fcitx, args);
    if (aiMode && (lastRawPreedit === 'oai' || lastRawPreedit === 'ofy')) {
      const tip = aiMode === 'cmd'
        ? '直接打双拼描述需求（如：查8080端口、找大于100M的文件）→ 点此或 ⌃⌥C 上屏'
        : '直接打双拼写中文（如：明天上午十点开会）→ 点此或 ⌃⌥C 上屏';
      renderBottomBar('💡', tip, '', false, aiMode === 'cmd' ? 'rgba(16,185,129,0.11)' : 'rgba(47,107,255,0.11)');
    } else if (!aiMode && lastRawPreedit) {
      const conv = computeInstantConversion(lastRawPreedit);
      if (conv) {
        syncLatestBridge(lastRawPreedit, conv.commit);
        renderBottomBar(conv.icon, conv.display, conv.commit, false, conv.accent);
      }
    }
    return r;
  }

  function wrappedSetCandidates() {
    const args = Array.prototype.slice.call(arguments);
    lastArgs = args;
    seq += 1;
    const mySeq = seq;
    if (timer) {
      clearTimeout(timer);
      timer = null;
    }

    const cands = args[0];
    const highlighted = args[1];
    if (Array.isArray(cands) && highlighted >= 0 && highlighted < cands.length) {
      const target = cands[highlighted];
      const text = target && typeof target.text === 'string' ? target.text.trim() : '';

      if (aiMode) {
        const q = extractAiQuery(text);
        if (q) scheduleAi(aiMode, q);
      } else {
        const conv = computeInstantConversion(lastRawPreedit) || computeInstantConversion(text);
        if (conv) {
          syncLatestBridge(lastRawPreedit || text, conv.commit);
          renderBottomBar(conv.icon, conv.display, conv.commit, false, conv.accent);
        } else {
          removeBottomBar();
        }
        const hasComment = target && target.comment && target.comment.trim().length > 0;
        if (!hasComment && EN_WORD_RE.test(text)) {
          const key = text.toLowerCase();
          if (cache.has(key)) {
            const cached = cache.get(key);
            if (cached) {
              args[0] = cloneWithHint(cands, highlighted, cached);
            }
            const r = origSetCandidates.apply(window.fcitx, args);
            renderColorSwatches();
            return r;
          }
          timer = setTimeout(() => lookup(key, mySeq), 160);
        }
      }
    } else if (!aiMode) {
      const conv = computeInstantConversion(lastRawPreedit);
      if (conv) {
        syncLatestBridge(lastRawPreedit, conv.commit);
        renderBottomBar(conv.icon, conv.display, conv.commit, false, conv.accent);
      } else {
        removeBottomBar();
      }
    }
    const r = origSetCandidates.apply(window.fcitx, args);
    renderColorSwatches();
    return r;
  }

  function wrappedHidePanel() {
    seq += 1;
    aiSeq += 1;
    lastArgs = null;
    aiMode = '';
    lastRawPreedit = '';
    if (timer) { clearTimeout(timer); timer = null; }
    if (aiTimer) { clearTimeout(aiTimer); aiTimer = null; }
    removeBottomBar();
    return origHidePanel.apply(window.fcitx, arguments);
  }

  window.fcitx.pluginManager.register({
    load: function () {
      if (!origSetCandidates) {
        origSetCandidates = window.fcitx.setCandidates;
        window.fcitx.setCandidates = wrappedSetCandidates;
      }
      if (!origHidePanel) {
        origHidePanel = window.fcitx.hidePanel;
        window.fcitx.hidePanel = wrappedHidePanel;
      }
      if (!origUpdateInputPanel && typeof window.fcitx.updateInputPanel === 'function') {
        origUpdateInputPanel = window.fcitx.updateInputPanel;
        window.fcitx.updateInputPanel = wrappedUpdateInputPanel;
      }
      window.fcitx.log('[dict-assist] loaded v7 (youdao+swatch+ofy+oai-fullpreedit+guide+instant-converter)');
    },
    unload: function () {
      seq += 1;
      aiSeq += 1;
      lastArgs = null;
      aiMode = '';
      lastRawPreedit = '';
      if (timer) clearTimeout(timer);
      if (aiTimer) clearTimeout(aiTimer);
      removeBottomBar();
      if (origSetCandidates) { window.fcitx.setCandidates = origSetCandidates; origSetCandidates = null; }
      if (origHidePanel) { window.fcitx.hidePanel = origHidePanel; origHidePanel = null; }
      if (origUpdateInputPanel) { window.fcitx.updateInputPanel = origUpdateInputPanel; origUpdateInputPanel = null; }
      window.fcitx.log('[dict-assist] unloaded');
    },
  });
})();
