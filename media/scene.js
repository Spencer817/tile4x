'use strict';
// Deterministic timeline: render(t) describes the frame at time t. The capture
// script steps time itself, so nothing depends on CSS transitions or wall time.

const W = 1920, H = 1080, MENU = 40, GAP = 4;
const Z_TILE = 0.82;           // Cursor tile_zoom_level -2, drawn as a step down
const CHAT_W = 340;            // Agent chat box at the default zoom
const DATA = window.SCENE_DATA.windows;

// layout_frames() from init.lua: integer halves, remainder to the bottom/right
// cell, measured over the hidden Dock with only the menu bar kept clear.
function layoutFrames(count) {
  const f = { x: 0, y: MENU, w: W, h: H - MENU };
  const hw = Math.floor((f.w - GAP) / 2);
  const hh = Math.floor((f.h - GAP) / 2);
  const lx = f.x, rx = f.x + hw + GAP;
  const ty = f.y, by = f.y + hh + GAP;
  const rw = f.w - hw - GAP;
  const bh = f.h - hh - GAP;
  if (count >= 4) return [
    { x: lx, y: ty, w: hw, h: hh }, { x: rx, y: ty, w: rw, h: hh },
    { x: lx, y: by, w: hw, h: bh }, { x: rx, y: by, w: rw, h: bh },
  ];
  if (count === 3) return [
    { x: lx, y: ty, w: hw, h: f.h },
    { x: rx, y: ty, w: rw, h: hh }, { x: rx, y: by, w: rw, h: bh },
  ];
  if (count === 2) return [
    { x: lx, y: ty, w: hw, h: f.h }, { x: rx, y: ty, w: rw, h: f.h },
  ];
  return [{ x: f.x, y: f.y, w: f.w, h: f.h }];
}

const G4 = layoutFrames(4);
const G2 = layoutFrames(2);
const FULL = layoutFrames(1)[0];

// Six windows. w4 and w5 came in last, so they sit in front, and the newest
// four are w5, w4, w3 and w2.
const H6 = [
  { x: 205, y: 52,  w: 1000, h: 500 },
  { x: 885, y: 64,  w: 1000, h: 540 },
  { x: 205, y: 480, w: 1000, h: 480 },
  { x: 885, y: 430, w: 1000, h: 555 },
  { x: 930, y: 56,  w: 950,  h: 450 },
  { x: 300, y: 200, w: 1000, h: 500 },
];

// The four windows that start on the home desktop keep these exact frames
// when two more windows arrive, so nothing moves or reflows under them.
const H4 = H6.slice(0, 4);

// plan_groups() from init.lua: four per desktop, most recently used first,
// each group re-sorted by position_less before it takes the grid slots.
function solveGroups(order, frames, firstDesk) {
  const out = {};
  for (let g = 0; g * 4 < order.length; g++) {
    const group = order.slice(g * 4, g * 4 + 4);
    group.sort((a, b) => {
      const fa = frames[a], fb = frames[b];
      if (Math.abs(fa.y - fb.y) > 40) return fa.y - fb.y;
      return fa.x - fb.x;
    });
    const lay = layoutFrames(group.length);
    group.forEach((wi, slot) => { out[wi] = { desk: firstDesk + g, frame: lay[slot] }; });
  }
  return out;
}
const plan4 = solveGroups([0, 1, 2, 3], H4, 1);
const plan6 = solveGroups([5, 4, 3, 2, 1, 0], H6, 1);
const ZOOM_IDX = 1;
const TILE_SHARE = (CHAT_W * Z_TILE) / plan4[ZOOM_IDX].frame.w;
const CHAT_W_ZOOM = TILE_SHARE * FULL.w;

// ---- timeline -------------------------------------------------------------
const TL = {
  hold1: [2.65, 4.15],
  tile1Start: 4.15, tile1Dur: 0.62,
  zoomPress: 10.00, zoomBack: 13.45,
  hold2: [14.90, 16.40],
  restore1Start: 16.40, restore1Dur: 0.72,
  sixStart: 19.70, sixDur: 0.75,
  hold3: [21.45, 22.95],
  tile6Start: 22.95, tile6Dur: 0.65,
  swipe3Start: 26.20, swipe3Dur: 0.65,
  hold4: [29.10, 30.60],
  restore6Start: 30.60, restore6Dur: 0.85,
  endStart: 34.60,
  stop: 39.00,
};
const HOLDS = [TL.hold1, TL.hold2, TL.hold3, TL.hold4];

// ---- easing ---------------------------------------------------------------
const clamp01 = v => Math.min(1, Math.max(0, v));
const at = (t, start, dur) => clamp01((t - start) / dur);
const easeOut = p => 1 - Math.pow(1 - p, 3);
const easeInOut = p => p < .5 ? 4 * p * p * p : 1 - Math.pow(-2 * p + 2, 3) / 2;
const mix = (a, b, p) => a + (b - a) * p;
const lerpFrame = (a, b, p) => ({
  x: mix(a.x, b.x, p), y: mix(a.y, b.y, p),
  w: mix(a.w, b.w, p), h: mix(a.h, b.h, p),
});
const onDesk = (f, desk) => ({ x: f.x + desk * W, y: f.y, w: f.w, h: f.h });

// ---- syntax highlighting --------------------------------------------------
const esc = s => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
const RULES = {
  lua: [
    [/--.*$/, 'com'],
    [/"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'/, 'str'],
    [/\b(?:local|function|end|if|then|else|elseif|for|in|do|while|return|break|and|or|not|nil|true|false)\b/, 'kw'],
    [/\b(?:pairs|ipairs|tostring|tonumber|type|print|hs|math|table|string)\b/, 'bi'],
    [/\b\d+(?:\.\d+)?\b/, 'num'],
    [/\b[A-Za-z_]\w*(?=\s*\()/, 'fn'],
  ],
  objc: [
    [/\/\/.*$/, 'com'],
    [/"(?:[^"\\]|\\.)*"/, 'str'],
    [/^#\w+/, 'pre'],
    [/\b(?:static|int|bool|void|return|if|else|for|const|char|true|false|sizeof|case|switch|break|while|unsigned|long)\b/, 'kw'],
    [/\b(?:uint64_t|uint32_t|CFIndex|CFArrayRef|CFDictionaryRef|CFStringRef)\b/, 'typ'],
    [/\b(?:NS|CF|SLS|AX|CG)[A-Za-z0-9_]*\b/, 'typ'],
    [/\b\d+(?:\.\d+)?\b/, 'num'],
    [/\b[A-Za-z_]\w*(?=\s*\()/, 'fn'],
  ],
  bash: [
    [/#.*$/, 'com'],
    [/"(?:[^"\\]|\\.)*"/, 'str'],
    [/\$\w+|\$\{[^}]+\}/, 'bi'],
    [/\b(?:if|then|else|fi|set|echo|command|exit|for|in|do|done|return|cd|local|readonly|function)\b/, 'kw'],
    [/\b[A-Za-z_]\w*(?=\s*\()/, 'fn'],
  ],
};

function highlight(line, lang) {
  if (!lang || !RULES[lang]) return esc(line);
  const src = RULES[lang].map(r => '(' + r[0].source + ')').join('|');
  const re = new RegExp(src, 'g');
  let out = '', last = 0, m;
  while ((m = re.exec(line))) {
    if (m[0] === '') { re.lastIndex++; continue; }
    if (m.index > last) out += esc(line.slice(last, m.index));
    for (let i = 0; i < RULES[lang].length; i++) {
      if (m[i + 1] !== undefined) {
        out += '<span class="' + RULES[lang][i][1] + '">' + esc(m[i + 1]) + '</span>';
        break;
      }
    }
    last = re.lastIndex;
  }
  out += esc(line.slice(last));
  return out || ' ';
}

function mdInline(text) {
  const re = /(`[^`]+`)|(\*\*[^*]+\*\*)|(\[[^\]]+\]\([^)]+\))/g;
  let out = '', last = 0, m;
  while ((m = re.exec(text))) {
    if (m.index > last) out += esc(text.slice(last, m.index));
    if (m[1]) out += '<code>' + esc(m[1].slice(1, -1)) + '</code>';
    else if (m[2]) out += '<strong>' + esc(m[2].slice(2, -2)) + '</strong>';
    else if (m[3]) {
      const mm = m[3].match(/^\[([^\]]+)\]\(([^)]+)\)$/);
      out += '<a>' + esc(mm[1]) + '</a>';
    }
    last = re.lastIndex;
  }
  return out + esc(text.slice(last));
}

// Render the README the way Cursor's markdown preview would, rather than
// showing raw asterisks and fence markers in the editor.
function markdownPreview(lines) {
  const html = [];
  let para = [], list = null, fence = false, codeBuf = [];
  const flushPara = () => { if (para.length) { html.push('<p>' + para.join(' ') + '</p>'); para = []; } };
  const closeList = () => { if (list) { html.push('<ul>' + list.join('') + '</ul>'); list = null; } };
  for (const line of lines) {
    if (/^```/.test(line)) {
      flushPara(); closeList();
      if (!fence) { fence = true; codeBuf = []; }
      else { fence = false; html.push('<pre>' + esc(codeBuf.join('\n')) + '</pre>'); }
      continue;
    }
    if (fence) { codeBuf.push(line); continue; }
    if (!line.trim()) { flushPara(); closeList(); continue; }
    if (/^# /.test(line)) {
      flushPara(); closeList();
      html.push('<h1>' + mdInline(line.replace(/^# /, '')) + '</h1>');
      continue;
    }
    if (/^## /.test(line)) {
      flushPara(); closeList();
      html.push('<h2>' + mdInline(line.replace(/^## /, '')) + '</h2>');
      continue;
    }
    if (/^- /.test(line)) {
      flushPara();
      if (!list) list = [];
      list.push('<li>' + mdInline(line.replace(/^- /, '')) + '</li>');
      continue;
    }
    closeList();
    para.push(mdInline(line.trim()));
  }
  flushPara(); closeList();
  return html.join('');
}

// ---- small icons ----------------------------------------------------------
const S = (body, cls) =>
  `<svg class="${cls || ''}" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.35" stroke-linecap="round" stroke-linejoin="round">${body}</svg>`;
const IC = {
  files: S('<path d="M4 2h5l3 3v9H4z"/><path d="M9 2v3h3"/>'),
  search: S('<circle cx="7" cy="7" r="4.2"/><path d="M10.2 10.2L14 14"/>'),
  branch: S('<circle cx="4" cy="4" r="1.9"/><circle cx="4" cy="12" r="1.9"/><circle cx="12" cy="5" r="1.9"/><path d="M4 5.9v4.2M12 6.9c0 3-8 1.4-8 3.2"/>'),
  debug: S('<path d="M5 7h6v4a3 3 0 0 1-6 0z"/><path d="M3 9h2M11 9h2M4 5l2 1M12 5l-2 1M8 4v3"/>'),
  blocks: S('<rect x="2" y="2" width="5" height="5" rx="1"/><rect x="9" y="2" width="5" height="5" rx="1"/><rect x="2" y="9" width="5" height="5" rx="1"/><rect x="9" y="9" width="5" height="5" rx="1"/>'),
  chevL: S('<path d="M10 3L5 8l5 5"/>'),
  chevR: S('<path d="M6 3l5 5-5 5"/>'),
  file: S('<path d="M4 2h5l3 3v9H4z"/><path d="M9 2v3h3"/>'),
  term: S('<path d="M2 4l4 4-4 4M8 12h6"/>'),
  plus: S('<path d="M8 3v10M3 8h10"/>'),
  clock: S('<circle cx="8" cy="8" r="5.5"/><path d="M8 5v3.3l2.2 1.3"/>'),
  slider: S('<path d="M3 5h10M3 11h10"/><circle cx="6" cy="5" r="1.6" fill="currentColor"/><circle cx="10" cy="11" r="1.6" fill="currentColor"/>'),
  mic: S('<rect x="6" y="2" width="4" height="7" rx="2"/><path d="M4 8a4 4 0 0 0 8 0M8 12v2"/>'),
  up: S('<path d="M8 13V3M4 6l4-3 4 3"/>'),
  arrowUpRight: S('<path d="M4 12L12 4M6 4h6v6"/>'),
  panel: S('<rect x="2" y="3" width="12" height="10" rx="2"/><path d="M6 3v10"/>'),
  chat: S('<path d="M3 3.5h10v7H7l-3 2.5v-2.5H3z"/>'),
  gear: S('<circle cx="8" cy="8" r="2.2"/><path d="M8 1.8v2M8 12.2v2M1.8 8h2M12.2 8h2M3.6 3.6l1.4 1.4M11 11l1.4 1.4M12.4 3.6L11 5M5 11l-1.4 1.4"/>'),
  spark: S('<path d="M8 2l1.5 4.2L14 8l-4.5 1.8L8 14l-1.5-4.2L2 8l4.5-1.8z"/>'),
};

// ---- file icons / explorer ------------------------------------------------
function fileIcon(name) {
  const ext = name.includes('.') ? name.split('.').pop().toLowerCase() : '';
  const map = {
    lua: ['lua', '\u25cf'], m: ['m', 'M'], sh: ['sh', '$_'], md: ['md', 'M\u2193'],
    json: ['json', '{}'], js: ['js', 'JS'], html: ['html', '<>'], log: ['txt', '\u2261'],
  };
  const [cls, txt] = map[ext] || ['txt', '\u00b7'];
  return `<span class="fi ${cls}">${txt}</span>`;
}
const TREE = [
  ['TILE4X', 0, 'root'],
  ['.github', 0, 'folder', 1],
  ['media', 0, 'folder', 0],
  ['frames', 1, 'folder', 1], ['node_modules', 1, 'folder', 1],
  ['capture.js', 1, 'U'], ['data.js', 1, 'U'], ['package-lock.json', 1, 'U'],
  ['package.json', 1, 'U'], ['scene.html', 1, 'U'], ['scene.js', 1, 'U'],
  ['.gitignore', 0, 'U'], ['config.example.lua', 0, 'U'], ['countdown', 0, 'U'],
  ['countdown.m', 0, 'U'], ['index.html', 0, 'U'], ['init.lua', 0, 'U'],
  ['install.sh', 0, 'U'], ['LICENSE', 0, 'U'], ['README.md', 0, 'U'],
  ['spacectl', 0, 'U'], ['spacectl.m', 0, 'U'], ['uninstall.sh', 0, 'U'],
];

function buildTree(active) {
  return TREE.map(([name, depth, kind, closed]) => {
    const isFolder = kind === 'folder' || kind === 'root';
    const isActive = name === active;
    const arrow = kind === 'root' ? '' : isFolder ? (closed ? '\u25b8' : '\u25be') : '';
    const icon = kind === 'root' ? '' : isFolder
      ? `<span class="fi folder">${closed ? '\u25b8' : '\u25be'}</span>`
      : fileIcon(name);
    return `<div class="tree-row${isActive ? ' active' : ''}" style="padding-left:${10 + depth * 12}px">`
      + `<span class="arrow">${isActive ? '' : arrow}</span>${icon}<span>${esc(name)}</span>`
      + (kind === 'U' ? '<span class="u">U</span>' : '') + '</div>';
  }).join('');
}

const AGENT_LIST = `
  <div class="al-row">${IC.plus} New Agent</div>
  <div class="al-row">${IC.search} Search</div>
  <div class="al-row">${IC.clock} Automations</div>
  <div class="al-row">${IC.slider} Customize</div>
  <div class="al-section">Today</div>
  <div class="agent-item on"><span class="ttl">Tune tile grid</span><span class="ago">2m</span></div>
  <div class="agent-item"><span class="ttl">Space move retry</span><span class="ago">18m</span></div>
  <div class="agent-item"><span class="ttl">Hold ring timing</span><span class="ago">42m</span></div>
  <div class="al-section">Yesterday</div>
  <div class="agent-item"><span class="ttl">Zoom keeps chat width</span><span class="ago">1h</span></div>
  <div class="agent-item"><span class="ttl">Font reset on restore</span><span class="ago">3h</span></div>
  <div class="agent-item"><span class="ttl">README pass</span><span class="ago">5h</span></div>
  <div class="al-section">Earlier</div>
  <div class="agent-item"><span class="ttl">Desktop thumbnail press</span><span class="ago">1d</span></div>
  <div class="agent-item"><span class="ttl">Bridged move ops</span><span class="ago">2d</span></div>
`;

function buildChat(data) {
  let body = '';
  for (const b of data.chat) {
    if (b.t === 'user') body += `<div class="chat-user">${esc(b.text)}</div>`;
    else if (b.t === 'tool') body += `<div class="tool-row">${IC.file}<span class="tn">${esc(b.text)}</span><span class="tm">${esc(b.meta)}</span></div>`;
    else if (b.t === 'text') body += `<div class="chat-text">${esc(b.text)}</div>`;
    else if (b.t === 'code') body += `<div class="chat-code">${esc(b.text)}</div>`;
    else if (b.t === 'thought') body += `<div class="chat-thought">${esc(b.text)}</div>`;
  }
  return `
    <div class="chat-glow"></div>
    <div class="chat-scroll"><div class="chat-body">${body}</div></div>
    <div class="chat-input">
      <div class="ph">Add a follow-up</div>
      <div class="row">
        <span class="pill">Agent <span style="opacity:.6">\u2304</span></span>
        <span class="pill">Auto</span>
        <span class="grow"></span>
        <span class="round-btn">${IC.mic}</span>
        <span class="round-btn send">${IC.up}</span>
      </div>
    </div>`;
}

function windowMarkup(d) {
  const tabs = d.tabs.map(f =>
    `<div class="tab${f === d.file ? ' active' : ''}">${fileIcon(f)}<span>${esc(f)}</span><span class="x">\u00d7</span></div>`
  ).join('');
  const lines = d.code;
  const isMd = d.lang === 'md';
  const codeLines = lines.map((line, k) => {
    const html = highlight(line, d.lang);
    return `<div class="code-line"><span class="ln">${d.start + k}</span><span class="src">${html}</span></div>`;
  }).join('');
  const crumb = d.file === 'README.md'
    ? `tile4x <span style="opacity:.5">\u203a</span> <b>README.md</b>`
    : `tile4x <span style="opacity:.5">\u203a</span> <b>${esc(d.file)}</b>`;
  return `
  <div class="ui">
    <div class="titlebar">
      <div class="lights"><i class="r"></i><i class="y"></i><i class="g"></i></div>
      <div class="nav">${IC.chevL}${IC.chevR}</div>
      <div class="tb-center"><div class="search">${IC.search}<span>tile4x</span></div></div>
      <div class="tb-right">${IC.panel}${IC.chat}${IC.gear}
        <span class="agents-pill">Agents Window ${IC.arrowUpRight}</span>
      </div>
    </div>
    <div class="cols">
      <div class="activity">
        <span class="on">${IC.files}</span>${IC.search}${IC.branch}${IC.debug}${IC.blocks}
      </div>
      <div class="sidebar">
        <div class="ex-title"><span style="opacity:.7">\u25be</span> 资源管理器</div>
        ${buildTree(d.file)}
      </div>
      <div class="main">
        <div class="tabs">${tabs}</div>
        <div class="crumb">${crumb}</div>
        <div class="code${isMd ? ' md-preview' : ''}">${isMd ? markdownPreview(lines) : codeLines}</div>
      </div>
      <div class="chatpane">${buildChat(d)}</div>
      <div class="agentlist">${AGENT_LIST}</div>
    </div>
    <div class="statusbar">
      ${IC.branch} main&nbsp;&nbsp; tile4x
      <span>\u2297 0 &nbsp;\u26a0 0</span>
      <span class="sp">Ln ${d.start + 12}, Col 18</span>
      <span>Spaces: 4</span><span>UTF-8</span><span>${d.lang === 'md' ? 'Markdown' : d.lang === 'bash' ? 'Shell Script' : d.lang === 'lua' ? 'Lua' : 'Objective-C'}</span>
    </div>
  </div>`;
}

// ---- other apps on the home desktop --------------------------------------
const APP_ICONS = {
  chat: '<svg viewBox="0 0 24 24" fill="currentColor"><path d="M4 5.6C4 4.2 5.1 3 6.6 3h10.8C18.9 3 20 4.2 20 5.6v7.2c0 1.4-1.1 2.6-2.6 2.6H10l-4.4 3.5c-.6.5-1.6.1-1.6-.7V5.6z"/></svg>',
  contacts: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"><circle cx="12" cy="8" r="3.2"/><path d="M5 20c.8-3.6 3.6-5.4 7-5.4s6.2 1.8 7 5.4"/></svg>',
  cube: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linejoin="round"><path d="M12 3l8 4.5v9L12 21l-8-4.5v-9z"/><path d="M4 7.5l8 4.5 8-4.5M12 12v9"/></svg>',
  folder: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linejoin="round"><path d="M3 7a2 2 0 0 1 2-2h4.5l2 2.5H19a2 2 0 0 1 2 2V17a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/></svg>',
  smile: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"><circle cx="12" cy="12" r="8.5"/><path d="M8.5 14c1 1.5 2.3 2.2 3.5 2.2s2.5-.7 3.5-2.2"/><circle cx="9" cy="10" r=".8" fill="currentColor"/><circle cx="15" cy="10" r=".8" fill="currentColor"/></svg>',
  scissor: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"><circle cx="6.5" cy="7" r="2.5"/><circle cx="6.5" cy="17" r="2.5"/><path d="M8.7 8.4L20 16M8.7 15.6L20 8"/></svg>',
  mic: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"><rect x="9" y="3.5" width="6" height="10" rx="3"/><path d="M6 11.5a6 6 0 0 0 12 0M12 17.5V21"/></svg>',
  play: '<svg viewBox="0 0 24 24" fill="currentColor"><path d="M8 5.5v13l11-6.5z"/></svg>',
  prev: '<svg viewBox="0 0 24 24" fill="currentColor"><path d="M7 6h2v12H7zM18 6v12L9.5 12z"/></svg>',
  next: '<svg viewBox="0 0 24 24" fill="currentColor"><path d="M15 6h2v12h-2zM6 6l8.5 6L6 18z"/></svg>',
  heart: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6"><path d="M12 20s-7-4.5-7-9.5A3.8 3.8 0 0 1 12 8a3.8 3.8 0 0 1 7 2.5c0 5-7 9.5-7 9.5z"/></svg>',
  home: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linejoin="round"><path d="M4 11l8-7 8 7v8a1.5 1.5 0 0 1-1.5 1.5h-13A1.5 1.5 0 0 1 4 19z"/></svg>',
  shorts: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linejoin="round"><rect x="6" y="4" width="12" height="16" rx="4"/><path d="M10.5 9.5v5l4-2.5z" fill="currentColor" stroke="none"/></svg>',
  subs: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linejoin="round"><rect x="3" y="7" width="18" height="13" rx="2.5"/><path d="M8 4h8M10.5 11v5l4-2.5z" fill="currentColor" stroke="none"/></svg>',
  user: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7"><circle cx="12" cy="8" r="3.5"/><path d="M5 20c1-4 4-6 7-6s6 2 7 6"/></svg>',
  clock: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7"><circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 2"/></svg>',
  list: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"><path d="M4 7h16M4 12h16M4 17h10"/></svg>',
  music: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7"><circle cx="7" cy="17" r="2.5"/><circle cx="17" cy="15" r="2.5"/><path d="M9.5 17V6l10-2v11"/></svg>',
};

function wechatMarkup() {
  const chats = [
    ['项目讨论群', '10:42', '这个按钮颜色能再深一点吗？', '项', 'linear-gradient(135deg,#f39c12,#e67e22)', true],
    ['前端小组', '09:18', '构建通过了，我先合分支', '前', '#4e8ef7', false],
    ['设计评审', '昨天', '新版设计稿发群里了', '设', '#9b59b6', false],
    ['文件传输助手', '昨天', 'tile4x-launch.mp4', '文', '#2ecc71', false],
    ['周末徒步', '周二', '周六几点出发？', '周', 'linear-gradient(135deg,#16a085,#27ae60)', false],
    ['Alex', '周一', '收到，下午看下', 'A', '#e74c3c', false],
    ['产品更新', '周一', '[图片]', '产', '#3498db', false],
  ].map(c => `<div class="wx-row${c[6] ? ' on' : ''}">` +
    `<div class="wx-av" style="background:${c[4]}">${c[3]}</div>` +
    `<div class="wx-meta"><div class="l1"><span>${c[0]}</span><span class="time">${c[1]}</span></div>` +
    `<div class="l2">${c[2]}</div></div></div>`).join('');
  return `
    <div class="barline wx-title">
      <div class="lights"><i class="r"></i><i class="y"></i><i class="g"></i></div>
      <span class="wx-name">微信</span>
    </div>
    <div class="wx-body">
      <div class="wx-rail">
        <div class="wx-avatar">陈</div>
        <span class="on">${APP_ICONS.chat}</span>
        <span>${APP_ICONS.contacts}</span><span>${APP_ICONS.cube}</span><span>${APP_ICONS.folder}</span>
        <span class="spacer"></span>${IC.gear}
      </div>
      <div class="wx-list">
        <div class="wx-search">${IC.search}<span>搜索</span></div>
        ${chats}
      </div>
      <div class="wx-chat">
        <div class="wx-chead">项目讨论群 <small>（8）</small></div>
        <div class="wx-msgs">
          <div class="wx-sys">10:36</div>
          <div class="wx-msg"><span class="mini" style="background:#4e8ef7">林</span><div class="b">新版设计稿发群里了，大家看看。</div></div>
          <div class="wx-msg me"><div class="b">收到，我下午看下。</div><span class="mini" style="background:linear-gradient(135deg,#f6d365,#fda085); color:#5a2a12">陈</span></div>
          <div class="wx-msg"><span class="mini" style="background:#9b59b6">周</span><div class="b">这个按钮颜色能再深一点吗？</div></div>
          <div class="wx-msg me"><div class="b">好的，我调一下。</div><span class="mini" style="background:linear-gradient(135deg,#f6d365,#fda085); color:#5a2a12">陈</span></div>
          <div class="wx-msg"><span class="mini" style="background:#2ecc71">王</span><div class="b">构建已经过了，可以合。</div></div>
        </div>
        <div class="wx-input">
          <div class="wx-tools">${APP_ICONS.smile}${APP_ICONS.folder}${APP_ICONS.scissor}${APP_ICONS.chat}<span class="push">${APP_ICONS.mic}</span></div>
          <div class="wx-entry"><span class="ph">输入消息…</span><span class="wx-send">发送</span></div>
        </div>
      </div>
    </div>`;
}

function neteaseMarkup() {
  const side = [
    ['发现音乐', true], ['播客', false], ['视频', false], ['关注', false], ['直播', false],
  ].map(x => `<div class="it${x[1] ? ' on' : ''}">${APP_ICONS.music}<span>${x[0]}</span></div>`).join('');
  const mine = ['我喜欢的音乐', '本地与下载', '最近播放'].map(x =>
    `<div class="it">${APP_ICONS.heart}<span>${x}</span></div>`).join('');
  const lists = ['写作背景音', '夜晚电台', '通勤歌单'].map(x =>
    `<div class="it">${APP_ICONS.list}<span>${x}</span></div>`).join('');
  const cards = [
    ['深夜编码 · 合成器氛围', '42 首 · 电子', '夜', 'linear-gradient(135deg,#243b6b,#5b4b8a)'],
    ['专注一小时 · 轻电子', '36 首 · 专注', '专', 'linear-gradient(135deg,#134e5e,#71b280)'],
    ['傍晚驾驶 · 城市流行', '28 首 · 流行', '驾', 'linear-gradient(135deg,#b24592,#f15f79)'],
    ['民谣与木吉他', '54 首 · 民谣', '民', 'linear-gradient(135deg,#c79081,#dfa579)'],
    ['咖啡馆爵士', '31 首 · 爵士', '爵', 'linear-gradient(135deg,#3e5151,#decba4)'],
    ['轻电子合成器', '25 首 · 电子', '电', 'linear-gradient(135deg,#2b5876,#4e4376)'],
  ].map(c => `<div class="ne-card"><div class="cov" style="background:${c[3]}"><b>${c[2]}</b></div>` +
    `<div class="ttl">${c[0]}</div><div class="sub">${c[1]}</div></div>`).join('');
  return `
    <div class="barline ne-title">
      <div class="lights"><i class="r"></i><i class="y"></i><i class="g"></i></div>
      <div class="ne-brand"><img src="assets/icon-netease.png" alt=""><span>网易云音乐</span></div>
      <div class="ne-navarrows">${IC.chevL}${IC.chevR}</div>
    </div>
    <div class="ne-body">
      <div class="ne-side">
        <div class="head">推荐</div>${side}
        <div class="head">我的音乐</div>${mine}
        <div class="head">创建的歌单</div>${lists}
      </div>
      <div class="ne-main">
        <div class="ne-top">
          <div class="ne-pill">${IC.search}<span>搜索音乐、歌手、歌单</span></div>
          <div class="ne-avatar"></div>
        </div>
        <div class="ne-h">推荐歌单 <span>为你精选</span></div>
        <div class="ne-cards">${cards}</div>
      </div>
    </div>
    <div class="ne-player">
      <div class="ne-art">夜</div>
      <div class="ne-track"><div class="t">晚风</div><div class="a">林间 · 合成器</div></div>
      <div class="ne-ctrls">${APP_ICONS.prev}<span class="play">${APP_ICONS.play}</span>${APP_ICONS.next}${APP_ICONS.heart}</div>
      <div class="ne-prog">
        <div class="ne-bar"><i></i></div>
        <div class="ne-times"><span>1:24</span><span>3:42</span></div>
      </div>
    </div>`;
}

function youtubeMarkup() {
  const vids = [
    ['Tiling windows on macOS, the calm way', 'Dev Notes', '12:04', '2×2', 'linear-gradient(135deg,#1e3c72,#2a5298)', '#4e8ef7'],
    ['Keyboard-first window management', 'Maker Lab', '08:31', '⌘ X', 'linear-gradient(135deg,#42275a,#734b6d)', '#9b59b6'],
    ['Ambient coding session — late night', 'Lofi Desk', '1:02:11', '♪', 'linear-gradient(135deg,#0f3443,#34e89e)', '#27ae60'],
    ['Hammerspoon tips you actually need', 'Keyboard Club', '06:48', 'λ', 'linear-gradient(135deg,#5f2c82,#49a09d)', '#8e44ad'],
    ['Designing a minimal launch video', 'Studio Journal', '14:22', '▶', 'linear-gradient(135deg,#1d976c,#93f9b9)', '#16a085'],
    ['Why I keep one desktop per project', 'Calm Productivity', '09:15', '4+2', 'linear-gradient(135deg,#c31432,#240b36)', '#e74c3c'],
  ].map(v => `<div class="vid">
    <div class="thumb" style="background:${v[4]}"><b style="font-size:22px;font-weight:700;color:rgba(255,255,255,.92)">${v[3]}</b><span class="dur">${v[2]}</span></div>
    <div class="row"><div class="ch" style="background:${v[5]}">${v[1][0]}</div>
    <div class="meta"><div class="title">${v[0]}</div><div class="by">${v[1]} · 12K views</div></div></div>
  </div>`).join('');
  return `
    <div class="ch-tabs">
      <div class="lights"><i class="r"></i><i class="y"></i><i class="g"></i></div>
      <div class="ch-tab"><span class="fav"></span><span>YouTube</span><span class="x">×</span></div>
      <div class="ch-tab dim"><span class="fav g">G</span><span>Google</span></div>
      <div class="ch-plus">+</div>
    </div>
    <div class="ch-toolbar">
      <div class="ch-nav">${IC.chevL}${IC.chevR}<span style="opacity:.8">⟳</span></div>
      <div class="ch-omni"><span class="lock">🔒</span><span class="url">youtube.com</span><span class="star">☆</span></div>
      <div class="ch-profile">D</div>
    </div>
    <div class="yt">
      <div class="yt-head">
        <div class="yt-burger"><i></i><i></i><i></i></div>
        <div class="yt-logo"><span class="icon"></span><span>YouTube</span></div>
        <div class="yt-search"><span class="inner">Search</span><span class="btn">${IC.search}</span></div>
        <span class="yt-signin">Sign in</span>
      </div>
      <div class="yt-body">
        <div class="yt-nav">
          <div class="it on">${APP_ICONS.home}<span>Home</span></div>
          <div class="it">${APP_ICONS.shorts}<span>Shorts</span></div>
          <div class="it">${APP_ICONS.subs}<span>Subscriptions</span></div>
          <div class="it">${APP_ICONS.user}<span>You</span></div>
          <div class="grp">You</div>
          <div class="it">${APP_ICONS.clock}<span>History</span></div>
          <div class="it">${APP_ICONS.list}<span>Watch later</span></div>
        </div>
        <div class="yt-main">
          <div class="yt-chips"><span class="yt-chip on">All</span><span class="yt-chip">Music</span><span class="yt-chip">Mixes</span><span class="yt-chip">Coding</span><span class="yt-chip">Live</span></div>
          <div class="yt-grid">${vids}</div>
        </div>
      </div>
    </div>`;
}

// ---- build the desktop ----------------------------------------------------
const stage = document.getElementById('stage');
const world = document.getElementById('world');
const dock = document.getElementById('dock');
const stages = document.getElementById('stages');
const hud4 = document.getElementById('hud4');
const hud6 = document.getElementById('hud6');
const ring = document.getElementById('ring');
const ringHead = ring.querySelector('.head');
const ringText = ring.querySelector('span');
const pointer = document.getElementById('pointer');
const cap = document.getElementById('cap');
const capBox = cap.firstElementChild;
const endCard = document.getElementById('end');

const wins = DATA.map((d, i) => {
  const el = document.createElement('div');
  el.className = 'win';
  el.innerHTML = windowMarkup(d);
  world.appendChild(el);
  return {
    el, data: d,
    ui: el.querySelector('.ui'),
    chat: el.querySelector('.chatpane'),
    glow: el.querySelector('.chat-glow'),
  };
});

const DOCK_ICONS = ['finder', 'safari', 'chrome', 'xcode', 'terminal', 'cursor',
  'hammerspoon', 'wechat', 'netease', 'claude', 'chatgpt', 'notes', 'appstore',
  'settings', 'activity'];
const DOCK_RUNNING = new Set(['finder', 'terminal', 'cursor', 'hammerspoon', 'wechat', 'netease', 'chrome']);
dock.innerHTML = '<div class="dock-inner">'
  + DOCK_ICONS.map(n => `<div class="dock-item"><img src="assets/icon-${n}.png" alt="">`
      + (DOCK_RUNNING.has(n) ? '<span class="dot"></span>' : '') + '</div>').join('')
  + '<div class="dock-sep"></div>'
  + '<div class="dock-item"><img src="assets/icon-trash.png" alt=""></div>'
  + '</div>';

const SM = [
  { icon: 'safari', cls: 'sm-safari', widths: [90, 72, 84, 60] },
  { icon: 'notes', cls: 'sm-notes', widths: [86, 64] },
  { icon: 'terminal', cls: 'sm-term', widths: [78, 56, 70] },
  { icon: 'chrome', cls: 'sm-chrome', widths: [88, 70, 76] },
];
stages.innerHTML = SM.map(s => `
  <div class="sm-item">
    <div class="sm-thumb"><div class="sm-card ${s.cls}">
      <div class="hero"></div>
      ${s.widths.map(w => `<i style="width:${w}%"></i>`).join('')}
    </div></div>
    <div class="sm-badge"><img src="assets/icon-${s.icon}.png" alt=""></div>
  </div>`).join('');

function buildHud(el, desks) {
  el.innerHTML = desks.map(d => `<div class="sp">` +
    `<div class="sp-thumb">` +
    d.frames.map(f => `<u style="left:${f.x / W * 100}%;top:${f.y / H * 100}%;` +
      `width:${f.w / W * 100}%;height:${f.h / H * 100}%"></u>`).join('') +
    (d.dock ? '<span class="dockbar"></span>' : '') +
    `</div><span class="sp-label">${d.label}</span></div>`).join('');
}
buildHud(hud4, [
  { label: 'Home', frames: H4, dock: true },
  { label: 'Desktop 2', frames: G4 },
]);
buildHud(hud6, [
  { label: 'Home', frames: H6, dock: true },
  { label: 'Desktop 2', frames: G4 },
  { label: 'Desktop 3', frames: G2 },
]);

// Non-Cursor windows that stay on the home desktop: tile4x only moves the
// configured app (Cursor), so these remain behind when the desktop slides.
const EXTRA_WINS = [
  { cls: 'wechat', html: wechatMarkup(), z: 26,
    frame: { x: 240, y: 230, w: 760, h: 560 } },
  { cls: 'netease', html: neteaseMarkup(), z: 34,
    frame: { x: 500, y: 525, w: 740, h: 410 } },
  { cls: 'chromeapp', html: youtubeMarkup(), z: 25,
    frame: { x: 560, y: 80, w: 900, h: 550 } },
];
for (const def of EXTRA_WINS) {
  const el = document.createElement('div');
  el.className = 'appwin ' + def.cls;
  el.style.width = def.frame.w + 'px';
  el.style.height = def.frame.h + 'px';
  el.style.zIndex = String(def.z);
  el.style.transform = `translate3d(${def.frame.x}px, ${def.frame.y}px, 0)`;
  el.innerHTML = def.html;
  world.appendChild(el);
}

const RING_R = 60;
const RING_LEN = 2 * Math.PI * RING_R;
ringHead.style.strokeDasharray = RING_LEN;

// ---- per-frame window state ------------------------------------------------
function windowState(i, t) {
  const hidden = { frame: H6[i], z: 1, chatW: CHAT_W, opacity: 0, glow: 0, extraZ: 0 };
  if (i >= 4 && t < TL.sixStart) return hidden;
  const tile1End = TL.tile1Start + TL.tile1Dur;
  const restore1End = TL.restore1Start + TL.restore1Dur;
  const tile6End = TL.tile6Start + TL.tile6Dur;
  const restore6End = TL.restore6Start + TL.restore6Dur;
  const slide = (a, b, p) => ({ x: mix(a.x, b.x, p), y: mix(a.y, b.y, p), w: a.w, h: a.h });

  // Four windows on the home desktop.
  if (t < TL.tile1Start) {
    return { frame: H4[i], z: 1, chatW: CHAT_W, opacity: 1, glow: 0, extraZ: 0 };
  }

  // Tiled 2x2 on the new desktop, with the Option+X zoom round trip.
  // Windows slide at their current size and take the tiled frame + font in
  // one step on arrival, so text never reflows during the flight.
  if (t < TL.restore1Start) {
    const target = onDesk(plan4[i].frame, plan4[i].desk);
    const p = easeOut(at(t, TL.tile1Start, TL.tile1Dur));
    if (i === ZOOM_IDX) {
      const full = onDesk(FULL, plan4[i].desk);
      if (t >= TL.zoomPress && t < TL.zoomBack) {
        const chatW = mix(CHAT_W, CHAT_W_ZOOM, easeInOut(at(t, TL.zoomPress + 0.45, 0.50)));
        const glow = Math.min(
          easeOut(at(t, TL.zoomPress + 0.32, 0.22)),
          1 - easeInOut(at(t, TL.zoomBack - 0.15, 0.15))
        );
        const extraZ = t < TL.zoomBack + 0.16 ? 100 : 0;
        return { frame: full, z: 1, chatW, opacity: 1, glow: Math.max(0, glow), extraZ };
      }
      if (t >= TL.zoomBack) {
        const chatW = mix(CHAT_W_ZOOM, CHAT_W, easeInOut(at(t, TL.zoomBack + 0.05, 0.42)));
        const extraZ = t < TL.zoomBack + 0.16 ? 100 : 0;
        return { frame: target, z: Z_TILE, chatW, opacity: 1, glow: 0, extraZ };
      }
    }
    if (t < tile1End) {
      return { frame: slide(H4[i], target, p), z: 1, chatW: CHAT_W, opacity: 1, glow: 0, extraZ: 0 };
    }
    return { frame: target, z: Z_TILE, chatW: CHAT_W, opacity: 1, glow: 0, extraZ: 0 };
  }

  // First restore: back to the home desktop, original frames, original font.
  if (t < TL.sixStart) {
    const start = onDesk(plan4[i].frame, plan4[i].desk);
    const p = easeOut(at(t, TL.restore1Start, TL.restore1Dur));
    if (t < restore1End) {
      return { frame: slide(start, H4[i], p), z: Z_TILE, chatW: CHAT_W, opacity: 1, glow: 0, extraZ: 0 };
    }
    return { frame: H4[i], z: 1, chatW: CHAT_W, opacity: 1, glow: 0, extraZ: 0 };
  }

  // Six windows on the home desktop: the four make room, two more come in.
  if (t < TL.tile6Start) {
    if (i < 4) {
      return { frame: H4[i], z: 1, chatW: CHAT_W, opacity: 1, glow: 0, extraZ: 0 };
    }
    const p = easeOut(at(t, TL.sixStart + 0.05, 0.55));
    return {
      frame: { x: H6[i].x, y: H6[i].y + (1 - p) * 20, w: H6[i].w, h: H6[i].h },
      z: 1, chatW: CHAT_W, opacity: p, glow: 0, extraZ: 0,
    };
  }

  // Six windows tiled: top four recent to Desktop 2 (2x2), other two to
  // Desktop 3 (two full-height columns).
  if (t < TL.restore6Start) {
    const target = onDesk(plan6[i].frame, plan6[i].desk);
    const p = easeOut(at(t, TL.tile6Start, TL.tile6Dur));
    if (t < tile6End) {
      return { frame: slide(H6[i], target, p), z: 1, chatW: CHAT_W, opacity: 1, glow: 0, extraZ: 0 };
    }
    return { frame: target, z: Z_TILE, chatW: CHAT_W, opacity: 1, glow: 0, extraZ: 0 };
  }

  // Final restore: every window back to its home frame on the home desktop.
  const start = onDesk(plan6[i].frame, plan6[i].desk);
  const p = easeOut(at(t, TL.restore6Start, TL.restore6Dur));
  if (t < restore6End) {
    return { frame: slide(start, H6[i], p), z: Z_TILE, chatW: CHAT_W, opacity: 1, glow: 0, extraZ: 0 };
  }
  return { frame: H6[i], z: 1, chatW: CHAT_W, opacity: 1, glow: 0, extraZ: 0 };
}

function applyWin(i, st) {
  const w = wins[i];
  const set = (node, key, val) => {
    const cache = node.__cache || (node.__cache = {});
    if (cache[key] !== val) {
      cache[key] = val;
      node.style[key] = val;
    }
  };
  set(w.el, 'transform', `translate3d(${st.frame.x}px, ${st.frame.y}px, 0)`);
  set(w.el, 'width', st.frame.w + 'px');
  set(w.el, 'height', st.frame.h + 'px');
  const z = Math.max(st.z, 0.05);
  set(w.ui, 'width', (st.frame.w / z) + 'px');
  set(w.ui, 'height', (st.frame.h / z) + 'px');
  set(w.ui, 'transform', `scale(${z})`);
  set(w.chat, 'width', st.chatW + 'px');
  set(w.el, 'opacity', String(st.opacity));
  set(w.el, 'zIndex', String(20 + i * 4 + st.extraZ));
  set(w.el, 'visibility', st.opacity <= 0.001 ? 'hidden' : 'visible');
  set(w.glow, 'opacity', String(st.glow));
}

function cameraAt(t) {
  if (t < TL.tile1Start) return 0;
  if (t < TL.restore1Start) return W * easeInOut(at(t, TL.tile1Start, TL.tile1Dur));
  if (t < TL.sixStart) return W * (1 - easeOut(at(t, TL.restore1Start, TL.restore1Dur)));
  if (t < TL.tile6Start) return 0;
  if (t < TL.swipe3Start) return W * easeInOut(at(t, TL.tile6Start, TL.tile6Dur));
  if (t < TL.restore6Start) return W + W * easeInOut(at(t, TL.swipe3Start, TL.swipe3Dur));
  return (2 * W) * (1 - easeOut(at(t, TL.restore6Start, TL.restore6Dur)));
}

// 1 = Dock and Stage Manager visible; 0 = hidden on the tiled desktops.
function chromeAt(t) {
  const hide1 = TL.tile1Start, show1 = TL.restore1Start + 0.55;
  const hide2 = TL.tile6Start, show2 = TL.restore6Start + 0.62;
  if (t < hide1) return 1;
  if (t < hide1 + 0.38) return 1 - easeInOut(at(t, hide1, 0.38));
  if (t < show1) return 0;
  if (t < show1 + 0.38) return easeOut(at(t, show1, 0.38));
  if (t < hide2) return 1;
  if (t < hide2 + 0.38) return 1 - easeInOut(at(t, hide2, 0.38));
  if (t < show2) return 0;
  if (t < show2 + 0.38) return easeOut(at(t, show2, 0.38));
  return 1;
}

const CUES = [
  [0.30, 2.62, 'WeChat, music, YouTube, Cursor. One messy desktop.'],
  [2.78, 4.02, 'Hold <kbd>⌘</kbd><kbd>⇧</kbd><kbd>X</kbd>'],
  [4.88, 6.20, 'New desktop. Clean 2×2.'],
  [6.52, 8.20, 'Dock and Stage Manager step aside.'],
  [8.55, 9.95, 'Point at a window. Press <kbd>⌥</kbd><kbd>X</kbd>.'],
  [10.30, 11.15, 'One key: full-area zoom.'],
  [11.55, 13.35, 'Agent chat box keeps its share.'],
  [13.70, 14.75, '<kbd>⌥</kbd><kbd>X</kbd> again. Back to the grid.'],
  [15.10, 16.30, 'Hold again to undo.'],
  [17.25, 19.25, 'Everything back where it was.'],
  [19.95, 21.30, 'Two more windows: six in total.'],
  [21.65, 22.90, 'Hold <kbd>⌘</kbd><kbd>⇧</kbd><kbd>X</kbd>'],
  [23.90, 26.10, 'Four most recent windows → 2×2.'],
  [26.95, 28.95, 'The other two, side by side.'],
  [29.30, 30.55, 'Hold again to undo.'],
  [31.60, 34.15, 'Everything back. Temporary desktops gone.'],
];

const POINTER_KEYS = [
  { t: 0, x: 1540, y: 560 },
  { t: 8.45, x: 1540, y: 560 },
  { t: 9.25, x: 1484, y: 252 },
  { t: 17.40, x: 1484, y: 252 },
  { t: 18.20, x: 1660, y: 840 },
  { t: 22.80, x: 1660, y: 840 },
  { t: 23.90, x: 1300, y: 720 },
  { t: 25.95, x: 1300, y: 720 },
  { t: 27.15, x: 1600, y: 620 },
  { t: 31.60, x: 1600, y: 620 },
  { t: 32.40, x: 1500, y: 820 },
  { t: TL.stop, x: 1500, y: 820 },
];

function pointerAt(t) {
  for (let k = 0; k < POINTER_KEYS.length - 1; k++) {
    const a = POINTER_KEYS[k], b = POINTER_KEYS[k + 1];
    if (t >= a.t && t <= b.t) {
      const p = a.t === b.t ? 1 : easeInOut(clamp01((t - a.t) / (b.t - a.t)));
      return { x: mix(a.x, b.x, p), y: mix(a.y, b.y, p) };
    }
  }
  const last = POINTER_KEYS[POINTER_KEYS.length - 1];
  return { x: last.x, y: last.y };
}

const hud4Thumbs = hud4.querySelectorAll('.sp');
const hud6Thumbs = hud6.querySelectorAll('.sp');
let lastCueText = null;

function render(t) {
  world.style.transform = `translate3d(${-cameraAt(t)}px, 0, 0)`;

  for (let i = 0; i < wins.length; i++) applyWin(i, windowState(i, t));

  const c = chromeAt(t);
  dock.style.transform = `translateY(${(1 - c) * 140}px)`;
  dock.style.opacity = c <= 0.001 ? 0 : 1;
  stages.style.transform = `translateX(${-(1 - c) * 280}px)`;
  stages.style.opacity = c;

  // Spaces HUD for the four-window round trip.
  const h4in = easeOut(at(t, TL.tile1Start, 0.30));
  const h4out = 1 - easeInOut(at(t, 17.35, 0.35));
  hud4.style.opacity = Math.min(h4in, Math.max(0, h4out));
  const active4 = t < TL.restore1Start + TL.restore1Dur * 0.6 ? 1 : 0;
  hud4Thumbs.forEach((el, i) => el.classList.toggle('on', i === active4));

  // Spaces HUD for the six-window round trip.
  const h6in = easeOut(at(t, TL.tile6Start, 0.30));
  const h6out = 1 - easeInOut(at(t, 31.75, 0.40));
  hud6.style.opacity = Math.min(h6in, Math.max(0, h6out));
  const active6 = t < TL.swipe3Start + TL.swipe3Dur * 0.55 ? 1
    : t < TL.restore6Start + TL.restore6Dur * 0.55 ? 2 : 0;
  const gone = easeInOut(at(t, TL.restore6Start + 0.25, 0.35));
  hud6Thumbs.forEach((el, i) => {
    el.classList.toggle('on', i === active6);
    if (i >= 1) {
      el.style.opacity = 1 - gone;
      el.style.transform = `scale(${1 - gone * 0.18})`;
    }
  });

  // Hold ring, driven exactly like countdown.m: an arc from 12 o'clock and
  // the remaining tenths counting down.
  let ringOn = false;
  for (const [a, b] of HOLDS) {
    if (t >= a && t <= b) {
      const prog = clamp01((t - a) / (b - a));
      ring.style.opacity = easeOut(clamp01((t - a) / 0.10));
      ring.style.transform = `scale(${mix(0.88, 1, easeOut(clamp01((t - a) / 0.12)))})`;
      ringHead.style.strokeDashoffset = RING_LEN * (1 - prog);
      ringText.textContent = (Math.ceil((b - t) * 10) / 10).toFixed(1);
      ringOn = true;
      break;
    }
  }
  if (!ringOn) ring.style.opacity = 0;

  const pt = pointerAt(t);
  pointer.style.transform = `translate3d(${pt.x - 3}px, ${pt.y - 2}px, 0)`;

  // Caption pill: fade in/out with even gaps so two captions never overlap.
  const FADE = 0.16;
  let cueText = null, alpha = 0;
  for (const [from, to, text] of CUES) {
    if (t > from - FADE && t < to + FADE) {
      cueText = text;
      alpha = Math.min(easeOut(clamp01((t - from) / FADE)),
        1 - easeInOut(clamp01((t - to) / FADE)));
      break;
    }
  }
  if (cueText !== null && cueText !== lastCueText) {
    capBox.innerHTML = cueText;
    lastCueText = cueText;
  }
  cap.style.opacity = Math.max(0, alpha);
  cap.style.transform = `translateY(${(1 - Math.max(0, alpha)) * 10}px)`;

  // End card.
  if (t >= TL.endStart) {
    endCard.style.visibility = 'visible';
    endCard.style.opacity = easeOut(at(t, TL.endStart, 0.55));
  } else {
    endCard.style.visibility = 'hidden';
    endCard.style.opacity = 0;
  }
}

window.render = render;
window.DURATION = TL.stop;
render(0);
