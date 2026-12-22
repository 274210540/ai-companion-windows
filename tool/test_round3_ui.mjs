// Round 3 targeted CPU-only CDP regression tests:
// 1. P1 #12: startup background check STILL fires while 24h remindLater is active
//    so a strictly newer version surfaces its toast immediately (same version stays silent).
// 2. P1 #13: real companion.exe --web-engine (holding global OS instance.lock) full E2E
//    UI -> switch high-schema profile -> #schemaConflictOverlay -> confirm restore ->
//    safe restore succeeds -> profile reopens with restored partner visible in #partnerList.
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import path from 'node:path';
import crypto from 'node:crypto';
import http from 'node:http';
import net from 'node:net';
import { spawn, execFileSync } from 'node:child_process';

const candidate = path.resolve(process.argv[2] || 'build/windows/x64/runner/Release');
const build = path.resolve('build');
const fixture = path.join(build, 'round3-ui-' + crypto.randomBytes(6).toString('hex'));
const app = path.join(fixture, 'app');
const token = crypto.randomBytes(24).toString('hex');
const checks = [], errors = [];
const sleep = ms => new Promise(r => setTimeout(r, ms));
const check = (name, ok, detail = '') => {
  assert.ok(ok, name + (detail ? ' :: ' + detail : ''));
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
async function stopChild(child) {
  if (!child || child.exitCode !== null || child.signalCode !== null) return;
  const exited = new Promise(res => child.once('exit', res));
  child.kill();
  await Promise.race([exited, sleep(5000)]);
}
async function findEdge() {
  for (const p of [
    'C:\\Program Files (x86)\\Microsoft\\Edge\\Application\\msedge.exe',
    'C:\\Program Files\\Microsoft\\Edge\\Application\\msedge.exe',
  ]) {
    try { await fs.access(p); return p; } catch {}
  }
  throw new Error('Edge executable not found');
}

async function openEdgePage(edgeExe, url, profileDir) {
  const debugPort = await freePort();
  const edge = spawn(edgeExe, [
    '--headless=new',
    '--disable-gpu',
    '--no-first-run',
    '--no-default-browser-check',
    '--window-size=1280,820',
    '--remote-debugging-port=' + debugPort,
    '--user-data-dir=' + profileDir,
    url,
  ], { windowsHide: true, stdio: 'ignore' });
  const target = await waitFor(async () => {
    const r = await fetch(`http://127.0.0.1:${debugPort}/json/list`);
    const list = await r.json();
    return list.find(t => t.type === 'page' && t.webSocketDebuggerUrl) || null;
  }, 'edge page target');
  const socket = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((res, rej) => { socket.onopen = res; socket.onerror = rej; });
  let nextId = 0;
  const callbacks = new Map();
  const pageErrors = [];
  socket.onmessage = (ev) => {
    const msg = JSON.parse(ev.data);
    if (msg.id && callbacks.has(msg.id)) {
      const { resolve, reject } = callbacks.get(msg.id);
      callbacks.delete(msg.id);
      if (msg.error) reject(new Error(msg.error.message));
      else resolve(msg.result);
    }
    if (msg.method === 'Runtime.exceptionThrown') {
      pageErrors.push(msg.params.exceptionDetails.text + ': ' + (msg.params.exceptionDetails.exception?.description || ''));
    }
  };
  const cdp = (method, params = {}) => new Promise((resolve, reject) => {
    const id = ++nextId;
    callbacks.set(id, { resolve, reject });
    socket.send(JSON.stringify({ id, method, params }));
  });
  const evaluate = async (expression) => {
    const r = await cdp('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true });
    if (r.exceptionDetails) throw new Error(r.exceptionDetails.text + ': ' + JSON.stringify(r.exceptionDetails.exception?.description || ''));
    return r.result.value;
  };
  await cdp('Runtime.enable');
  return { edge, socket, cdp, evaluate, pageErrors };
}

let engine, staticSrv, mockApiSrv, sess1, sess2;
try {
  const edgeExe = await findEdge();
  await fs.mkdir(app, { recursive: true });
  await fs.writeFile(path.join(fixture, 'portable.flag'), '');
  await fs.cp(candidate, app, { recursive: true });

  const webRoot = path.join(app, 'web_ui');
  const mime = { '.html': 'text/html; charset=utf-8', '.js': 'application/javascript', '.css': 'text/css', '.png': 'image/png', '.jpg': 'image/jpeg', '.svg': 'image/svg+xml', '.json': 'application/json' };
  staticSrv = http.createServer(async (req, res) => {
    const rawUrl = (req.url || '/').split('?')[0];
    const rel = rawUrl === '/' ? 'index.html' : rawUrl.replace(/^\/+/, '');
    try {
      const data = await fs.readFile(path.join(webRoot, rel));
      res.writeHead(200, { 'Content-Type': mime[path.extname(rel)] || 'application/octet-stream' });
      res.end(data);
    } catch {
      res.writeHead(404); res.end('not found');
    }
  });
  await new Promise(res => staticSrv.listen(0, '127.0.0.1', res));
  const uiPort = staticSrv.address().port;

  // ---------------- Part A: P1 #12 Startup background check during active 24h reminder ----------------
  const checkBodies = [];
  let currentUpdaterPhase = 'idle';
  let currentManifest = null;
  mockApiSrv = http.createServer(async (req, res) => {
    const urlPath = (req.url || '/').split('?')[0];
    res.setHeader('Access-Control-Allow-Origin', '*');
    res.setHeader('Access-Control-Allow-Headers', 'Content-Type, X-Astralis-Token');
    res.setHeader('Access-Control-Allow-Methods', 'GET, POST, PUT, DELETE, OPTIONS');
    if (req.method === 'OPTIONS') { res.writeHead(204); res.end(); return; }
    let bodyText = '';
    for await (const ch of req) bodyText += ch;
    const json = (obj) => { res.writeHead(200, { 'Content-Type': 'application/json; charset=utf-8' }); res.end(JSON.stringify(obj)); };
    if (urlPath === '/api/updater/status') {
      json({
        currentVersion: '0.11.2+32',
        channel: 'stable',
        phase: currentUpdaterPhase,
        downloadProgress: 0,
        manifest: currentManifest,
        errorMessage: null,
        rollbackConflict: null,
        configured: true,
        manifestSource: 'https://example.com/index.json',
        betaChannelEnabled: false,
        lastCheckedAt: new Date(Date.now() - 25 * 3600 * 1000).toISOString(),
        remindedVersion: '0.13.0',
        remindedUntilUtc: new Date(Date.now() + 23 * 3600 * 1000).toISOString(),
        reminderActive: true,
        manualReleasesUrl: 'https://github.com/274210540/ai-companion-windows/releases/latest',
      });
      return;
    }
    if (urlPath === '/api/updater/check') {
      const parsed = bodyText ? JSON.parse(bodyText) : {};
      checkBodies.push(parsed);
      // Simulate backend returning strictly newer version v0.14.0 despite 0.13.0 reminder
      currentUpdaterPhase = 'available';
      currentManifest = {
        channel: 'stable', version: '0.14.0', buildNumber: 40,
        publishedAt: new Date().toISOString(), minAppVersion: '0.11.0',
        schemaVersion: 15, sizeBytes: 1234, sha256: 'a'.repeat(64),
        notesMarkdown: 'newer release', signatureVerified: true,
      };
      json({ phase: currentUpdaterPhase, manifest: currentManifest });
      return;
    }
    if (urlPath === '/api/state') {
      json({ app: '星澜 · Astralis', toolsEnabled: false, toolCapabilities: {}, partners: [], models: [], providers: [], uiPrefs: {} });
      return;
    }
    if (urlPath === '/api/accounts') {
      json({ enabled: true, locked: false, isPortableMode: true, dataRootPath: 'mock', manualReleasesUrl: '', profiles: [{ id: 'p1', displayName: '默认', hasPin: false, lastUsedAt: Date.now(), isActive: true }], activeId: 'p1', legacyPending: false, legacyProbe: null });
      return;
    }
    if (urlPath === '/api/proactive/poll') { json({ deliveries: [], latestId: 0 }); return; }
    json({ ok: true });
  });
  await new Promise(res => mockApiSrv.listen(0, '127.0.0.1', res));
  const mockPort = mockApiSrv.address().port;

  sess1 = await openEdgePage(
    edgeExe,
    `http://127.0.0.1:${uiPort}/index.html?api=http://127.0.0.1:${mockPort}&token=mock-r3-token`,
    path.join(fixture, 'edge_p12'),
  );
  await waitFor(() => checkBodies.length >= 1, 'P1 #12 startup check fired despite reminderActive');
  check('P1 #12 startup fires background:true despite active reminder', checkBodies[0].background === true, JSON.stringify(checkBodies[0]));
  const toastShown = await waitFor(() => sess1.evaluate('document.body.innerText.includes("v0.14.0")'), 'newer v0.14.0 toast shown', 6000);
  check('P1 #12 UI displays toast for strictly newer v0.14.0', !!toastShown);
  check('P1 #12 zero JS errors', sess1.pageErrors.length === 0, JSON.stringify(sess1.pageErrors));
  try { sess1.socket.close(); } catch {}
  await stopChild(sess1.edge);
  sess1 = null;

  // ---------------- Part B: P1 #13 Full Real-Engine UI Recovery E2E ----------------
  const enginePort = await freePort();
  const apiBase = `http://127.0.0.1:${enginePort}`;
  const api = async (method, route, body) => {
    const res = await fetch(apiBase + route, {
      method,
      headers: { 'X-Astralis-Token': token, 'Content-Type': 'application/json' },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    const data = await res.json();
    return { status: res.status, data };
  };

  engine = spawn(path.join(app, 'companion.exe'), ['--web-engine', '--port=' + enginePort, '--token=' + token],
    { cwd: app, windowsHide: true, stdio: 'ignore' });
  await waitFor(async () => (await api('GET', '/api/health')).data.ok === true, 'real engine health');

  // Create main profile + secondary profile, seed snapshot in secondary profile, bump secondary schema to 99
  const pMain = await api('POST', '/api/accounts', { displayName: '主账户' });
  assert.equal(pMain.status, 200);
  const mainId = pMain.data.profile.id;
  const pTarget = await api('POST', '/api/accounts', { displayName: '待恢复账户' });
  assert.equal(pTarget.status, 200);
  const targetId = pTarget.data.profile.id;

  assert.equal((await api('POST', '/api/accounts/switch', { profileId: targetId })).status, 200);
  const seeded = await api('POST', '/api/partners', { name: '恢复成功伙伴', description: 'e2e restore marker' });
  assert.equal(seeded.status, 200);
  assert.equal((await api('POST', '/api/accounts/switch', { profileId: mainId })).status, 200);

  // Locate target profile DB under fixture/userdata/profiles/<targetId>
  const targetProfDir = path.join(fixture, 'userdata', 'profiles', targetId);
  const targetDb = path.join(targetProfDir, 'companion.sqlite3');
  const targetBakDir = path.join(targetProfDir, 'backups');
  await fs.mkdir(targetBakDir, { recursive: true });
  const snapPath = path.join(targetBakDir, 'pre-update-0.11.1-v15-1000.sqlite3');
  execFileSync('python', ['-c', `
import sqlite3, sys
src, snap = sys.argv[1], sys.argv[2]
db = sqlite3.connect(src)
db.execute("VACUUM INTO ?", (snap,))
db.execute("PRAGMA user_version = 99")
db.commit()
db.close()
`, targetDb, snapPath]);

  // Confirm health is now false (without creating backups!)
  const hRes = await api('GET', '/api/health');
  check('P1 #13 /api/health detects secondary high-schema', hRes.data.ok === false && hRes.data.allProfilesCompatible === false, JSON.stringify(hRes.data));

  // Open REAL web_ui/index.html against REAL companion.exe --web-engine
  sess2 = await openEdgePage(
    edgeExe,
    `http://127.0.0.1:${uiPort}/index.html?api=${apiBase}&token=${token}`,
    path.join(fixture, 'edge_p13'),
  );
  await waitFor(() => sess2.evaluate('document.getElementById("acctPillName")?.textContent?.includes("主账户")'), 'active account hydrated');

  // Open account modal and click 切换 on 待恢复账户
  await sess2.evaluate('document.getElementById("accountMicroPill").click()');
  await waitFor(() => sess2.evaluate('document.getElementById("accountModalOverlay").classList.contains("open") && document.getElementById("quickAcctList").innerText.includes("待恢复账户")'), 'account modal opened');
  await sess2.evaluate(`(() => {
    const cards = Array.from(document.querySelectorAll('#quickAcctList .parity-card'));
    const target = cards.find(c => c.innerText.includes('待恢复账户'));
    target.querySelector('.ac-sw').click();
  })()`);

  // Assert #schemaConflictOverlay opens with exact profile name and schema v99
  await waitFor(() => sess2.evaluate('document.getElementById("schemaConflictOverlay").classList.contains("open")'), 'schema conflict modal opened');
  const modalInfo = await sess2.evaluate('({ title: document.getElementById("scTitle").textContent, desc: document.getElementById("scDesc").textContent, btnDisabled: document.getElementById("scRestoreBtn").disabled })');
  check('P1 #13 conflict modal names target profile and v99', modalInfo.title.includes('待恢复账户') && modalInfo.desc.includes('v99') && !modalInfo.btnDisabled, JSON.stringify(modalInfo));

  // Confirm restore -> closes modal, restores snapshot while engine holds OS lock, switches & renders restored partner!
  await sess2.evaluate('document.getElementById("scRestoreBtn").click()');
  await waitFor(() => sess2.evaluate('!document.getElementById("schemaConflictOverlay").classList.contains("open") && document.getElementById("acctPillName").textContent.includes("待恢复账户") && document.getElementById("partnerList").innerText.includes("恢复成功伙伴")'), 'restored profile reopened with partner visible', 15000);
  check('P1 #13 UI confirm -> safe restore -> reopen target account with restored partner', true);

  // Verify preserved newer copy exists with schema 99
  const bakFiles = await fs.readdir(targetBakDir);
  const preserved = bakFiles.filter(f => f.startsWith('preserved-newer-v99-'));
  check('P1 #13 preserved newer v99 DB copy retained on disk', preserved.length >= 1, JSON.stringify(bakFiles));
  check('P1 #13 zero JS errors', sess2.pageErrors.length === 0, JSON.stringify(sess2.pageErrors));

  console.log(JSON.stringify({ ok: true, passed: checks.length, checks, errors }, null, 2));
} finally {
  if (sess1) { try { sess1.socket.close(); } catch {} await stopChild(sess1.edge); }
  if (sess2) { try { sess2.socket.close(); } catch {} await stopChild(sess2.edge); }
  await stopChild(engine);
  if (staticSrv) await new Promise(r => staticSrv.close(r));
  if (mockApiSrv) await new Promise(r => mockApiSrv.close(r));
  await sleep(300);
  try { await fs.rm(fixture, { recursive: true, force: true }); } catch {}
}
