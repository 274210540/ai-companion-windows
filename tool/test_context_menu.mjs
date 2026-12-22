// Isolated Windows engine and headless Edge integration test.
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import path from 'node:path';
import crypto from 'node:crypto';
import http from 'node:http';
import net from 'node:net';
import { spawn, spawnSync } from 'node:child_process';

const candidate = path.resolve(process.argv[2] || 'build/windows/x64/runner/Release');
const build = path.resolve('build');
const fixture = path.join(build, 'menu-test-' + crypto.randomBytes(8).toString('hex'));
const app = path.join(fixture, 'app');
const token = crypto.randomBytes(24).toString('hex');
const checks = [], errors = [];
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
const check = (name, value) => { assert.ok(value, name); checks.push(name); };
async function waitFor(fn, label, timeout = 15000) {
  const end = Date.now() + timeout;
  while (Date.now() < end) {
    try { const result = await fn(); if (result) return result; } catch {}
    await sleep(100);
  }
  throw new Error('Timed out: ' + label);
}
async function freePort() {
  const server = net.createServer();
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const port = server.address().port;
  await new Promise(resolve => server.close(resolve));
  return port;
}
const enginePort = await freePort();
const apiBase = 'http://127.0.0.1:' + enginePort;
let engine, edge, socket, staticServer;
async function api(method, route, body) {
  const response = await fetch(apiBase + route, {
    method, headers: { 'X-Astralis-Token': token, 'Content-Type': 'application/json' },
    body: body === undefined ? undefined : JSON.stringify(body)
  });
  const data = await response.json();
  assert.equal(response.status, 200, JSON.stringify(data));
  return data;
}
async function startEngine() {
  engine = spawn(path.join(app, 'companion.exe'), ['--web-engine', '--port=' + enginePort, '--token=' + token],
    { cwd: app, windowsHide: true, stdio: 'ignore' });
  await waitFor(async () => (await api('GET', '/api/health')).ok, 'engine health');
}
async function stopChild(child) {
  if (!child || child.exitCode !== null || child.signalCode !== null) return;
  const exited = new Promise(resolve => child.once('exit', resolve));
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
  const result = await cdp('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true });
  if (result.exceptionDetails) throw new Error(result.exceptionDetails.text);
  return result.result.value;
}
async function click(selector, button = 'left') {
  const rect = await evaluate('(()=>{const e=document.querySelector(' + JSON.stringify(selector) +
    ');if(!e)return null;const r=e.getBoundingClientRect();return {x:r.x+r.width/2,y:r.y+r.height/2};})()');
  assert.ok(rect, selector);
  for (const type of ['mousePressed', 'mouseReleased']) {
    await cdp('Input.dispatchMouseEvent', { type, ...rect, button, clickCount: 1 });
  }
}
async function openMenu(selector) {
  await click(selector, 'right');
  await waitFor(() => evaluate('!document.querySelector("#astralisContextMenu").hidden'), 'context menu');
}
async function menuAction(label) {
  const selector = await evaluate('Array.from(document.querySelectorAll("#astralisContextMenu button")).findIndex(b=>b.textContent.includes(' + JSON.stringify(label) + '))');
  assert.ok(selector >= 0, label);
  await evaluate('document.querySelectorAll("#astralisContextMenu button")[' + selector + '].dataset.testMenu="yes"');
  await click('#astralisContextMenu [data-test-menu="yes"]');
}
const modalOpen = id => waitFor(() => evaluate('document.getElementById(' + JSON.stringify(id) + ').classList.contains("open")'), id);

try {
  await fs.mkdir(fixture);
  await fs.cp(candidate, app, { recursive: true, errorOnExist: true, force: false });
  await fs.writeFile(path.join(fixture, 'portable.flag'), '');
  await startEngine();
  const a = await api('POST', '/api/partners', { name: '验收伙伴甲', description: '测试资料' });
  const b = await api('POST', '/api/partners', { name: '验收伙伴乙', description: '独立数据' });
  await api('POST', '/api/memories', { partnerId: a.id, type: '喜好／雷点', label: '测试', body: '保留记忆' });
  await stopChild(engine);
  engine = null;
  const seedCode = [
    'import json, sqlite3, pathlib, sys',
    "root = pathlib.Path(sys.argv[1]) / 'userdata'",
    "idx = json.loads((root / 'global/profiles_index.json').read_text(encoding='utf-8'))",
    "db = sqlite3.connect(root / 'profiles' / idx['last_active_id'] / 'companion.sqlite3')",
    'sid = int(sys.argv[2])',
    'db.execute("INSERT INTO messages(session_id,turn_id,role,body,state,created) VALUES(?,1,\'user\',\'合成测试消息\',\'complete\',1)", (sid,))',
    'db.execute("INSERT INTO messages(session_id,turn_id,role,body,state,created,selected_version) VALUES(?,1,\'assistant\',\'合成测试回复\',\'complete\',2,1)", (sid,))',
    'db.commit(); db.close()'
  ].join('\n');
  const seed = spawnSync('python', ['-B', '-c', seedCode, fixture, String(a.sessionId)],
    { windowsHide: true, encoding: 'utf8' });
  assert.equal(seed.status, 0, seed.stderr);
  await startEngine();

  const staticRoot = path.join(app, 'web_ui');
  staticServer = http.createServer(async (req, res) => {
    const name = decodeURIComponent(new URL(req.url, 'http://localhost').pathname).replace(/^\/+/, '');
    const file = path.resolve(staticRoot, name || 'index.html');
    if (!file.startsWith(staticRoot + path.sep)) { res.writeHead(403).end(); return; }
    try {
      const body = await fs.readFile(file);
      res.setHeader('Content-Type', path.extname(file) === '.html' ? 'text/html; charset=utf-8' : 'application/octet-stream');
      res.end(body);
    } catch { res.writeHead(404).end(); }
  });
  await new Promise(resolve => staticServer.listen(0, '127.0.0.1', resolve));
  const url = 'http://127.0.0.1:' + staticServer.address().port + '/index.html?api=' + encodeURIComponent(apiBase) + '&token=' + token;
  const edgePort = await freePort();
  edge = spawn('C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe', [
    '--headless=new', '--disable-gpu', '--no-first-run', '--no-default-browser-check',
    '--remote-debugging-port=' + edgePort, '--user-data-dir=' + path.join(fixture, 'edge'),
    '--window-size=1280,800', url
  ], { windowsHide: true, stdio: 'ignore' });
  const target = await waitFor(async () => {
    const pages = await (await fetch('http://127.0.0.1:' + edgePort + '/json/list')).json();
    return pages.find(page => page.type === 'page' && page.url.includes('index.html'));
  }, 'Edge debug target');
  socket = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((resolve, reject) => { socket.addEventListener('open', resolve, { once: true }); socket.addEventListener('error', reject, { once: true }); });
  socket.addEventListener('message', event => {
    const data = JSON.parse(event.data);
    if (data.id && callbacks.has(data.id)) {
      const pending = callbacks.get(data.id);
      callbacks.delete(data.id);
      data.error ? pending.reject(new Error(data.error.message)) : pending.resolve(data.result);
    } else if (data.method === 'Runtime.exceptionThrown') errors.push(data.params.exceptionDetails.text);
  });
  await cdp('Runtime.enable');
  const aSelector = '.partner-item[data-partner-id="' + a.id + '"]';
  const bSelector = '.partner-item[data-partner-id="' + b.id + '"]';
  const exists = selector => evaluate('!!document.querySelector(' + JSON.stringify(selector) + ')');
  await waitFor(async () => await exists(aSelector) && await exists(bSelector), 'partner rows');
  await click(aSelector);
  await waitFor(() => evaluate('document.querySelector("#chatScroll").innerText.includes("合成测试消息")'), 'seeded history');
  await openMenu(bSelector);
  check('inactive partner menu', await evaluate('document.querySelector("#astralisContextMenu").innerText.includes("删除伙伴")'));
  await menuAction('删除伙伴');
  await modalOpen('glassConfirmOverlay');
  check('confirmation names correct partner', await evaluate('document.querySelector("#glassConfirmTitle").textContent.includes("验收伙伴乙")'));
  await waitFor(() => evaluate('document.activeElement?.id==="glassConfirmCancelBtn"'), 'danger confirmation safe focus');
  await cdp('Input.dispatchKeyEvent', { type: 'keyDown', key: 'Enter', code: 'Enter' });
  await waitFor(() => evaluate('!document.querySelector("#glassConfirmOverlay").classList.contains("open")'), 'keyboard cancel');
  check('cancel preserves partner', (await api('GET','/api/state')).partners.length === 2);

  const sidSelector = '.session-pill[data-session-id="' + a.sessionId + '"]';
  await openMenu(sidSelector);
  await menuAction('重命名会话');
  await modalOpen('glassPromptOverlay');
  await evaluate('document.querySelector("#glassPromptInput").value="右键测试会话"');
  await click('#glassPromptOkBtn');
  await waitFor(() => evaluate('document.querySelector(' + JSON.stringify(sidSelector) + ')?.innerText.includes("右键测试会话")'), 'renamed session');
  check('rename persisted', (await api('GET','/api/state')).partners.find(p=>p.id===a.id).sessions[0].title === '右键测试会话');

  await openMenu('.msg-row.user[data-message-id]');
  check('message has quote and memory actions', await evaluate('document.querySelector("#astralisContextMenu").innerText.includes("引用到输入框")&&document.querySelector("#astralisContextMenu").innerText.includes("保存为记忆")'));
  await menuAction('引用到输入框');
  check('quote displays source', await evaluate('document.querySelector("#composerQuoteText").textContent.includes("合成测试消息")'));
  await evaluate('Object.defineProperty(navigator,"clipboard",{configurable:true,value:{writeText:async t=>{window.testClipboard=t},readText:async()=>window.testClipboard}})');
  await openMenu('.msg-row.user[data-message-id]');
  await menuAction('复制整条消息');
  await waitFor(() => evaluate('window.testClipboard==="合成测试消息"'), 'copy message');
  check('message copy verified', true);
  await openMenu('.msg-row.user[data-message-id]');
  await menuAction('保存为记忆');
  await modalOpen('glassConfirmOverlay');
  await click('#glassConfirmOkBtn');
  await waitFor(async () => (await api('GET','/api/state')).partners.find(p=>p.id===a.id).memories.length === 2, 'memory saved');
  check('right-click save memory persisted', true);
  await evaluate('window.testClipboard="粘贴测试";const i=document.querySelector("#composerInput");i.value="ABC";i.focus();i.setSelectionRange(1,2)');
  await cdp('Input.dispatchKeyEvent', { type: 'keyDown', key: 'F10', code: 'F10', modifiers: 8 });
  await waitFor(() => evaluate('!document.querySelector("#astralisContextMenu").hidden'), 'keyboard input menu');
  await menuAction('粘贴');
  await waitFor(() => evaluate('document.querySelector("#composerInput").value==="A粘贴测试C"'), 'paste selection');
  check('composer selection paste verified', true);
  await evaluate('(()=>{const search=document.querySelector("#sidebarSearchInput");search.value="验收伙伴乙";search.dispatchEvent(new Event("input",{bubbles:true}))})()');
  await waitFor(async () => !await exists(aSelector) && await exists(bSelector), 'search filter');
  await openMenu(bSelector);
  check('filtered partner still has menu', await evaluate('document.querySelector("#astralisContextMenu").innerText.includes("删除伙伴")'));
  await cdp('Input.dispatchKeyEvent', { type: 'keyDown', key: 'Escape', code: 'Escape' });
  await evaluate('(()=>{const search=document.querySelector("#sidebarSearchInput");search.value="";search.dispatchEvent(new Event("input",{bubbles:true}))})()');
  await waitFor(() => exists(aSelector), 'clear search filter');

  await openMenu(bSelector);
  await menuAction('删除伙伴');
  await modalOpen('glassConfirmOverlay');
  await click('#glassConfirmOkBtn');
  await waitFor(async () => !await exists(bSelector), 'inactive partner removed');
  check('inactive delete retains current chat', await evaluate('document.querySelector("#headerName").textContent==="验收伙伴甲"&&document.querySelector("#chatScroll").innerText.includes("合成测试消息")'));
  await openMenu(sidSelector);
  await menuAction('删除会话');
  await modalOpen('glassConfirmOverlay');
  await click('#glassConfirmOkBtn');
  await waitFor(async () => !await exists(sidSelector), 'session removed');
  check('session deletion retains saved memory', (await api('GET','/api/state')).partners[0].memories.length === 2);
  check('session deletion clears stale message view', await evaluate('!document.querySelector("#chatScroll").innerText.includes("合成测试消息")'));

  await click('#partnerMoreBtn');
  check('header menu exists', await evaluate('!document.querySelector("#astralisContextMenu").hidden'));
  await cdp('Input.dispatchKeyEvent', { type: 'keyDown', key: 'Escape', code: 'Escape' });
  check('Escape closes menu', await evaluate('document.querySelector("#astralisContextMenu").hidden'));
  await evaluate('document.querySelector(' + JSON.stringify(aSelector) + ').dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,clientX:innerWidth-1,clientY:innerHeight-1}))');
  check('menu stays inside viewport', await evaluate('(()=>{const r=document.querySelector("#astralisContextMenu").getBoundingClientRect();return r.right<=innerWidth&&r.bottom<=innerHeight&&r.left>=0&&r.top>=0})()'));
  await menuAction('删除伙伴');
  await modalOpen('glassConfirmOverlay');
  await click('#glassConfirmOkBtn');
  await waitFor(() => evaluate('document.querySelector("#headerName").textContent==="暂无伙伴"'), 'empty account state');
  check('last partner clean empty UI', await evaluate('!document.querySelector(".session-pill")&&!document.querySelector(".msg-row")&&document.querySelector("#partnerMoreBtn").disabled'));
  check('database empty', (await api('GET','/api/state')).partners.length === 0);
  check('no JS exceptions', errors.length === 0);
  console.log(JSON.stringify({ passed: checks, errors }, null, 2));
} finally {
  socket?.close();
  await stopChild(edge);
  await stopChild(engine);
  if (staticServer) await new Promise(resolve => staticServer.close(resolve));
  const resolved = await fs.realpath(fixture).catch(() => null);
  if (resolved && path.dirname(resolved) === build && path.basename(resolved).startsWith('menu-test-')) {
    for (let retry = 0; retry < 5; retry++) {
      try { await fs.rm(resolved, { recursive: true, force: true }); break; }
      catch { await sleep(1000); }
    }
  }
}
