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
  { x: 210, y: 52,  w: 1100, h: 620 },
  { x: 620, y: 104, w: 1100, h: 620 },
  { x: 215, y: 250, w: 1100, h: 610 },
  { x: 640, y: 300, w: 1100, h: 620 },
  { x: 980, y: 58,  w: 900,  h: 500 },
  { x: 240, y: 380, w: 1140, h: 580 },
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
  'hammerspoon', 'claude', 'chatgpt', 'notes', 'appstore', 'settings', 'activity'];
const DOCK_RUNNING = new Set(['finder', 'terminal', 'cursor', 'hammerspoon']);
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
  set(w.el, 'zIndex', String(10 + i + st.extraZ));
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
  [0.35, 2.30, 'Four Cursor windows. One messy desktop.'],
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
