// Isolated 920x620 small-window wheel-scrolling & updater UI verification test.
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import path from 'node:path';
import crypto from 'node:crypto';
import http from 'node:http';
import net from 'node:net';
import { spawn } from 'node:child_process';

const candidate = path.resolve(process.argv[2] || 'build/windows/x64/runner/Release');
const build = path.resolve('build');
const fixture = path.join(build, 'smallwin-test-' + crypto.randomBytes(6).toString('hex'));
const app = path.join(fixture, 'app');
const token = crypto.randomBytes(24).toString('hex');
const checks = [], errors = [];
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
const check = (name, value, detail = '') => {
  assert.ok(value, name + (detail ? ' :: ' + detail : ''));
  checks.push(name);
};

async function waitFor(fn, label, timeout = 15000) {
  const end = Date.now() + timeout;
  while (Date.now() < end) {
    try { const r = await fn(); if (r) return r; } catch {}
    await sleep(100);
  }
  throw new Error('Timed out: ' + label);
}
async function freePort() {
  const s = net.createServer();
  await new Promise(res => s.listen(0, '127.0.0.1', res));
  const port = s.address().port;
  await new Promise(res => s.close(res));
  return port;
}
const enginePort = await freePort();
const apiBase = 'http://127.0.0.1:' + enginePort;
let engine, edge, socket, staticServer;

async function api(method, route, body) {
  const res = await fetch(apiBase + route, {
    method,
    headers: { 'X-Astralis-Token': token, 'Content-Type': 'application/json' },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const data = await res.json();
  assert.equal(res.status, 200, JSON.stringify(data));
  return data;
}
async function stopChild(child) {
  if (!child || child.exitCode !== null || child.signalCode !== null) return;
  const exited = new Promise(res => child.once('exit', res));
  child.kill();
  await Promise.race([exited, sleep(5000)]);
}

let nextId = 0;
const callbacks = new Map();
function cdp(method, params = {}) {
  return new Promise((resolve, reject) => {
    const id = ++nextId;
    callbacks.set(id, { resolve, reject });
    socket.send(JSON.stringify({ id, method, params }));
  });
}
async function evaluate(expression) {
  const r = await cdp('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true });
  if (r.exceptionDetails) throw new Error(r.exceptionDetails.text + ': ' + JSON.stringify(r.exceptionDetails.exception?.description || ''));
  return r.result.value;
}
async function wheelOver(selector, deltaY = 400) {
  const rect = await evaluate(`(() => {
    const e = document.querySelector(${JSON.stringify(selector)});
    if (!e) return null;
    const r = e.getBoundingClientRect();
    return { x: r.left + r.width / 2, y: r.top + Math.min(r.height / 2, 120) };
  })()`);
  assert.ok(rect, 'missing selector for wheel: ' + selector);
  await cdp('Input.dispatchMouseEvent', {
    type: 'mouseWheel',
    x: rect.x,
    y: rect.y,
    deltaX: 0,
    deltaY,
  });
  await sleep(220);
}
async function click(selector) {
  const rect = await evaluate(`(() => {
    const e = document.querySelector(${JSON.stringify(selector)});
    if (!e) return null;
    const r = e.getBoundingClientRect();
    return { x: r.left + r.width / 2, y: r.top + r.height / 2 };
  })()`);
  assert.ok(rect, 'missing selector for click: ' + selector);
  for (const type of ['mousePressed', 'mouseReleased']) {
    await cdp('Input.dispatchMouseEvent', { type, ...rect, button: 'left', clickCount: 1 });
  }
}

try {
  await fs.mkdir(app, { recursive: true });
  await fs.writeFile(path.join(fixture, 'portable.flag'), '');
  await fs.cp(candidate, app, { recursive: true });

  engine = spawn(path.join(app, 'companion.exe'), ['--web-engine', '--port=' + enginePort, '--token=' + token],
    { cwd: app, windowsHide: true, stdio: 'ignore' });
  await waitFor(async () => (await api('GET', '/api/health')).ok, 'engine health');

  // Seed 8 partners so #partnerList overflows clearly at 920x620
  let firstPid = null;
  for (let i = 1; i <= 8; i++) {
    const res = await api('POST', '/api/partners', { name: '伙伴' + i, description: '小窗口测试伙伴 ' + i });
    if (i === 1) firstPid = res.id;
  }
  // Seed 10 sessions under partner 1 so #sessionList also overflows clearly
  for (let s = 1; s <= 10; s++) {
    await api('POST', '/api/partners/' + firstPid + '/sessions');
  }

  // Static server serving web_ui/ from candidate
  const webRoot = path.join(app, 'web_ui');
  const mime = { '.html': 'text/html; charset=utf-8', '.js': 'application/javascript', '.css': 'text/css', '.png': 'image/png', '.jpg': 'image/jpeg', '.svg': 'image/svg+xml', '.mp4': 'video/mp4', '.json': 'application/json' };
  staticServer = http.createServer(async (req, res) => {
    const rawUrl = (req.url || '/').split('?')[0];
    const rel = rawUrl === '/' ? 'index.html' : rawUrl.replace(/^\/+/, '');
    const full = path.join(webRoot, rel);
    try {
      const data = await fs.readFile(full);
      res.writeHead(200, { 'Content-Type': mime[path.extname(full)] || 'application/octet-stream' });
      res.end(data);
    } catch {
      res.writeHead(404); res.end('not found');
    }
  });
  await new Promise(res => staticServer.listen(0, '127.0.0.1', res));
  const uiPort = staticServer.address().port;

  // Locate Edge binary
  const edgePaths = [
    'C:\\Program Files (x86)\\Microsoft\\Edge\\Application\\msedge.exe',
    'C:\\Program Files\\Microsoft\\Edge\\Application\\msedge.exe',
  ];
  let edgeExe = null;
  for (const p of edgePaths) {
    try { await fs.access(p); edgeExe = p; break; } catch {}
  }
  assert.ok(edgeExe, 'Edge executable not found');

  const debugPort = await freePort();
  const profileDir = path.join(fixture, 'edge_profile');
  edge = spawn(edgeExe, [
    '--headless=new',
    '--disable-gpu',
    '--no-first-run',
    '--no-default-browser-check',
    '--window-size=920,620',
    '--remote-debugging-port=' + debugPort,
    '--user-data-dir=' + profileDir,
    `http://127.0.0.1:${uiPort}/index.html?api=http://127.0.0.1:${enginePort}&token=${token}`,
  ], { windowsHide: true, stdio: 'ignore' });

  const targets = await waitFor(async () => {
    const r = await fetch(`http://127.0.0.1:${debugPort}/json/list`);
    const list = await r.json();
    const page = list.find(t => t.type === 'page' && t.webSocketDebuggerUrl);
    return page || null;
  }, 'edge page target');

  socket = new WebSocket(targets.webSocketDebuggerUrl);
  await new Promise((res, rej) => { socket.onopen = res; socket.onerror = rej; });
  socket.onmessage = (ev) => {
    const msg = JSON.parse(ev.data);
    if (msg.id && callbacks.has(msg.id)) {
      const { resolve, reject } = callbacks.get(msg.id);
      callbacks.delete(msg.id);
      if (msg.error) reject(new Error(msg.error.message));
      else resolve(msg.result);
    }
    if (msg.method === 'Runtime.exceptionThrown') {
      errors.push(msg.params.exceptionDetails.text + ': ' + (msg.params.exceptionDetails.exception?.description || ''));
    }
  };
  await cdp('Runtime.enable');
  await cdp('Emulation.setDeviceMetricsOverride', { width: 920, height: 620, deviceScaleFactor: 1, mobile: false });

  await waitFor(() => evaluate('document.querySelectorAll("#partnerList .partner-item").length === 8'), '8 partners hydrated');
  await sleep(300);

  // 1. Verify sidebar footer is fully visible & NOT clipped at 920x620
  const sidebarMetrics = await evaluate(`(() => {
    const nav = document.getElementById('navIsland').getBoundingClientRect();
    const footer = document.querySelector('.nav-footer').getBoundingClientRect();
    const plist = document.getElementById('partnerList');
    const slist = document.getElementById('sessionList');
    const pItems = plist.querySelectorAll('.partner-item');
    return {
      navBottom: nav.bottom,
      footerTop: footer.top,
      footerBottom: footer.bottom,
      pClientH: plist.clientHeight,
      pScrollH: plist.scrollHeight,
      pScrollTop: plist.scrollTop,
      pFirstH: pItems[0]?.getBoundingClientRect().height || 0,
      sClientH: slist.clientHeight,
      sScrollH: slist.scrollHeight,
      sScrollTop: slist.scrollTop,
      vh: window.innerHeight,
    };
  })()`);
  check('sidebar footer fits inside navIsland at 920x620', sidebarMetrics.footerBottom <= sidebarMetrics.navBottom + 1 && sidebarMetrics.footerBottom <= 621, JSON.stringify(sidebarMetrics));
  check('partner items keep 46px height without squashing', sidebarMetrics.pFirstH >= 44, JSON.stringify(sidebarMetrics));
  check('partnerList overflows and is scrollable with 8 partners', sidebarMetrics.pScrollH > sidebarMetrics.pClientH + 20, JSON.stringify(sidebarMetrics));

  // 2. Real wheel scroll inside #partnerList
  await wheelOver('#partnerList', 360);
  const pAfterWheel = await evaluate('document.getElementById("partnerList").scrollTop');
  check('mouseWheel scrolls #partnerList', pAfterWheel > 20, 'scrollTop=' + pAfterWheel);

  // 3. Open partner 1 (11 sessions) and wheel-scroll #sessionList
  await evaluate('document.querySelector("#partnerList .partner-item").scrollIntoView({block:"nearest"})');
  await evaluate(`(() => {
    const items = Array.from(document.querySelectorAll('#partnerList .partner-item'));
    const p1 = items.find(el => el.textContent.includes('伙伴1'));
    p1?.click();
  })()`);
  await waitFor(() => evaluate('document.querySelectorAll("#sessionList .session-pill").length >= 10'), 'partner1 sessions loaded');
  await sleep(250);
  const sMetrics = await evaluate('(() => { const s = document.getElementById("sessionList"); return { ch: s.clientHeight, sh: s.scrollHeight, st: s.scrollTop }; })()');
  check('sessionList stays visible and overflows at 920x620', sMetrics.ch >= 70 && sMetrics.sh > sMetrics.ch + 20, JSON.stringify(sMetrics));
  await wheelOver('#sessionList', 300);
  const sAfterWheel = await evaluate('document.getElementById("sessionList").scrollTop');
  check('mouseWheel scrolls #sessionList', sAfterWheel > 10, 'scrollTop=' + sAfterWheel);

  // 3b. P2 #14: State redraws MUST preserve #partnerList & #sessionList scrollTop (no snap-back)
  await wheelOver('#partnerList', 420);
  const pBeforeRedraw = await evaluate('document.getElementById("partnerList").scrollTop');
  const sBeforeRedraw = await evaluate('document.getElementById("sessionList").scrollTop');
  await evaluate('window.__astralisRenderLiveSidebar__ && window.__astralisRenderLiveSidebar__()');
  await sleep(120);
  const afterRedraw = await evaluate('({ p: document.getElementById("partnerList").scrollTop, s: document.getElementById("sessionList").scrollTop })');
  check('partnerList scrollTop preserved across state redraw', Math.abs(afterRedraw.p - pBeforeRedraw) <= 2, `before=${pBeforeRedraw} after=${afterRedraw.p}`);
  check('sessionList scrollTop preserved across state redraw', Math.abs(afterRedraw.s - sBeforeRedraw) <= 2, `before=${sBeforeRedraw} after=${afterRedraw.s}`);

  // 3c. Narrow-screen context menu opens cleanly within 920x620 viewport
  await evaluate(`(() => {
    const items = Array.from(document.querySelectorAll('#partnerList .partner-item'));
    const last = items[items.length - 1];
    const r = last.getBoundingClientRect();
    last.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true, clientX: r.left + 40, clientY: r.top + 18 }));
  })()`);
  await sleep(120);
  const menuRect = await evaluate(`(() => {
    const m = document.getElementById('astralisContextMenu');
    if (!m || m.hidden) return null;
    const r = m.getBoundingClientRect();
    return { left: r.left, top: r.top, right: r.right, bottom: r.bottom, vw: window.innerWidth, vh: window.innerHeight };
  })()`);
  check('narrow-screen context menu fits 920x620 viewport', menuRect && menuRect.left >= 0 && menuRect.top >= 0 && menuRect.right <= 920 && menuRect.bottom <= 620, JSON.stringify(menuRect));
  await evaluate('window.__astralisCloseContextMenu__ && window.__astralisCloseContextMenu__()');

  // 4. Open Create Partner modal at 920x620 -> verify wheel scroll & footer pinned inside viewport
  await click('#addPartnerBtn');
  await waitFor(() => evaluate('document.getElementById("createPartnerOverlay").classList.contains("open")'), 'createPartner modal open');
  await sleep(300);
  const cpBefore = await evaluate(`(() => {
    const modal = document.querySelector('#createPartnerOverlay .cp-modal').getBoundingClientRect();
    const foot = document.querySelector('#createPartnerOverlay .cp-footer').getBoundingClientRect();
    const body = document.getElementById('cpScrollBody');
    return { modalTop: modal.top, modalBottom: modal.bottom, footBottom: foot.bottom, vh: window.innerHeight, ch: body.clientHeight, sh: body.scrollHeight, st: body.scrollTop };
  })()`);
  check('createPartner modal fits 920x620 viewport', cpBefore.modalTop >= 0 && cpBefore.modalBottom <= 621, JSON.stringify(cpBefore));
  check('createPartner footer buttons stay pinned inside modal', cpBefore.footBottom <= cpBefore.modalBottom + 1, JSON.stringify(cpBefore));
  check('cpScrollBody overflows for small viewport', cpBefore.sh > cpBefore.ch + 10, JSON.stringify(cpBefore));
  await wheelOver('#cpScrollBody', 400);
  const cpAfter = await evaluate('document.getElementById("cpScrollBody").scrollTop');
  check('mouseWheel scrolls #cpScrollBody', cpAfter > 10, 'scrollTop=' + cpAfter);
  await click('#cancelCreatePartnerBtn');
  await sleep(200);

  // 5. Open Settings -> Proactive & Updates pane and verify Plan 09 UI fields
  await click('#openSettingsBtn');
  await waitFor(() => evaluate('document.getElementById("settingsOverlay").classList.contains("open")'), 'settings open');
  await click('.set-tab[data-pane="pane-proactive"]');
  await sleep(300);
  const updUi = await evaluate(`(() => ({
    ver: document.getElementById('updCurrentVersion')?.textContent || '',
    betaDisabled: !!document.getElementById('updBetaChip')?.disabled,
    betaText: document.getElementById('updBetaChip')?.textContent || '',
    releasesHref: document.getElementById('updManualReleasesLink')?.href || '',
    srcDesc: document.getElementById('updSourceDesc')?.textContent || '',
  }))()`);
  check('updater UI shows current version 0.11.2+32', updUi.ver.includes('0.11.2+32'), JSON.stringify(updUi));
  check('updater UI disables Beta channel in Stage 1', updUi.betaDisabled && updUi.betaText.includes('暂未开放'), JSON.stringify(updUi));
  check('updater UI links real GitHub repo releases (no OWNER/REPO)', updUi.releasesHref.includes('274210540/ai-companion-windows/releases'), JSON.stringify(updUi));

  // 6. Verify Permissions modal fits & is scrollable at 920x620
  await click('#closeSettingsBtn');
  await sleep(200);
  await click('#sidebarPermCard');
  await waitFor(() => evaluate('document.getElementById("permOverlay").classList.contains("open")'), 'perm modal open');
  await sleep(250);
  const permRect = await evaluate(`(() => {
    const m = document.querySelector('#permOverlay .perm-modal');
    const r = m.getBoundingClientRect();
    return { top: r.top, bottom: r.bottom, ch: m.clientHeight, sh: m.scrollHeight };
  })()`);
  check('permOverlay fits 920x620 viewport', permRect.top >= 0 && permRect.bottom <= 621, JSON.stringify(permRect));
  if (permRect.sh > permRect.ch + 5) {
    await wheelOver('#permOverlay .perm-modal', 240);
    const permAfter = await evaluate('document.querySelector("#permOverlay .perm-modal").scrollTop');
    check('mouseWheel scrolls #permOverlay modal', permAfter > 0, 'scrollTop=' + permAfter);
  }

  // Zero JS exceptions allowed
  check('zero page JS exceptions', errors.length === 0, JSON.stringify(errors));

  console.log(JSON.stringify({ ok: true, passed: checks.length, checks, errors }, null, 2));
} finally {
  if (socket) try { socket.close(); } catch {}
  await stopChild(edge);
  await stopChild(engine);
  if (staticServer) await new Promise(res => staticServer.close(res));
  await sleep(300);
  try { await fs.rm(fixture, { recursive: true, force: true }); } catch {}
}
