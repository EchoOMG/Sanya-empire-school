// Real-browser end-to-end test and fictional demo screenshots for the admin UI.
// Requires local Chrome/Chromium, Go toolchain, and the built Windows relay.
// Test admin credentials are randomly generated per run and never written to
// reports, logs, or screenshots.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import net from "node:net";
import crypto from "node:crypto";
import { spawn, spawnSync, execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(__dirname, "..");
const isWindows = process.platform === "win32";
const exeName = (name) => (isWindows ? name + ".exe" : name);
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

const screenshotsDir = process.env.ADMIN_UI_SCREENSHOT_DIR
  ? path.resolve(process.env.ADMIN_UI_SCREENSHOT_DIR)
  : path.join(repoRoot, "admin_ui", "screenshots");
const desktopWidth = Number.parseInt(process.env.ADMIN_UI_WIDTH || "1440", 10);
const desktopHeight = Number.parseInt(process.env.ADMIN_UI_HEIGHT || "1000", 10);
fs.mkdirSync(screenshotsDir, { recursive: true });
const logLines = [];
function logLine(text) {
  logLines.push(text);
  console.log(text);
}
let checks = 0;
function ok(condition, message) {
  if (!condition) {
    throw new Error("BROWSER CHECK FAILED: " + message);
  }
  checks++;
  logLine("[browser-ok] " + message);
}

function freePort() {
  return new Promise((resolve, reject) => {
    const srv = net.createServer();
    srv.unref();
    srv.on("error", reject);
    srv.listen(0, "127.0.0.1", () => {
      const port = srv.address().port;
      srv.close(() => resolve(port));
    });
  });
}

function killTree(child) {
  if (!child || child.exitCode !== null) {
    return;
  }
  try {
    if (isWindows) {
      spawnSync("taskkill", ["/PID", String(child.pid), "/T", "/F"], { stdio: "ignore" });
    } else {
      child.kill("SIGKILL");
    }
  } catch (ignore) {
    // best effort cleanup
  }
}

class CDP {
  constructor(wsUrl) {
    this.wsUrl = wsUrl;
    this.nextId = 1;
    this.pending = new Map();
    this.handlers = new Map();
  }
  connect() {
    return new Promise((resolve, reject) => {
      this.ws = new WebSocket(this.wsUrl);
      this.ws.addEventListener("open", () => resolve());
      this.ws.addEventListener("error", () => reject(new Error("CDP websocket connection failed")));
      this.ws.addEventListener("message", (event) => {
        let msg;
        try {
          msg = JSON.parse(String(event.data));
        } catch (ignore) {
          return;
        }
        if (msg.id) {
          const pending = this.pending.get(msg.id);
          if (!pending) {
            return;
          }
          this.pending.delete(msg.id);
          if (msg.error) {
            pending.reject(new Error(msg.error.message || "CDP command failed"));
          } else {
            pending.resolve(msg.result || {});
          }
        } else if (msg.method) {
          const cbs = this.handlers.get(msg.method) || [];
          for (const cb of cbs) {
            try {
              cb(msg.params || {});
            } catch (ignore) {
              // listener must not break protocol dispatch
            }
          }
        }
      });
    });
  }
  send(method, params = {}) {
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject });
      this.ws.send(JSON.stringify({ id, method, params }));
    });
  }
  on(method, cb) {
    if (!this.handlers.has(method)) {
      this.handlers.set(method, []);
    }
    this.handlers.get(method).push(cb);
  }
  close() {
    try {
      this.ws.close();
    } catch (ignore) {
      // ignore
    }
  }
}

const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "sanya-admin-e2e-"));
let relay = null;
let fixture = null;
let chrome = null;
let cdp = null;
let relayOut = "";
let relayErr = "";
let fixtureOut = "";
let fixtureErr = "";
let chromeErr = "";

async function main() {
  const relayExe = process.env.RELAY_BIN
    ? path.resolve(process.env.RELAY_BIN)
    : path.join(repoRoot, "dist", exeName("sanya-relay-windows-amd64"));
  if (!fs.existsSync(relayExe)) {
    throw new Error("relay Windows build not found: " + relayExe);
  }
  const adminHashExe = path.join(tmpDir, exeName("adminhash"));
  const fixtureExe = path.join(tmpDir, exeName("adminfixture"));
  const goEnv = { ...process.env, GOSUMDB: "sum.golang.org https://sum.golang.google.cn" };
  execFileSync("go", ["build", "-trimpath", "-o", adminHashExe, "./cmd/adminhash"], { cwd: repoRoot, env: goEnv, stdio: "ignore" });
  execFileSync("go", ["build", "-trimpath", "-o", fixtureExe, "./cmd/adminfixture"], { cwd: repoRoot, env: goEnv, stdio: "ignore" });

  // Ephemeral admin credentials for this local test run.
  const adminUser = "admin";
  const adminPassword = crypto.randomBytes(24).toString("base64url");
  const wrongPassword = crypto.randomBytes(16).toString("base64url");
  const hashOutput = execFileSync(adminHashExe, ["-stdin", "-username", adminUser], { input: adminPassword, encoding: "utf8" });
  const hashLine = hashOutput.split(/\r?\n/).find((l) => l.startsWith("ADMIN_PASSWORD_HASH_B64="));
  if (!hashLine) {
    throw new Error("adminhash did not emit ADMIN_PASSWORD_HASH_B64");
  }
  const hashB64 = hashLine.slice("ADMIN_PASSWORD_HASH_B64=".length);

  const port = await freePort();
  const apiBase = "http://127.0.0.1:" + port;
  const browserBase = "http://localhost:" + port;

  relay = spawn(relayExe, [], {
    cwd: repoRoot,
    env: {
      ...process.env,
      LISTEN_ADDR: "127.0.0.1:" + port,
      DB_PATH: path.join(tmpDir, "app.db"),
      COOKIE_SECURE: "true",
      ADMIN_USERNAME: adminUser,
      ADMIN_PASSWORD_HASH_B64: hashB64,
      ADMIN_PASSWORD_HASH: "",
      ADMIN_SESSION_TTL_MIN: "480",
      ADMIN_IDLE_TIMEOUT_MIN: "30"
    },
    stdio: ["ignore", "pipe", "pipe"]
  });
  relay.stdout.on("data", (d) => { relayOut += String(d); });
  relay.stderr.on("data", (d) => { relayErr += String(d); });

  let healthy = false;
  for (let i = 0; i < 100; i++) {
    if (relay.exitCode !== null) {
      throw new Error("relay exited early: " + relayErr + relayOut);
    }
    try {
      const r = await fetch(apiBase + "/api/healthz");
      if (r.ok) {
        healthy = true;
        break;
      }
    } catch (ignore) {
      // still starting
    }
    await sleep(100);
  }
  if (!healthy) {
    throw new Error("relay did not become healthy: " + relayErr + relayOut);
  }

  fixture = spawn(fixtureExe, ["-base", apiBase], {
    cwd: repoRoot,
    env: { ...process.env, FIXTURE_ADMIN_USERNAME: adminUser, FIXTURE_ADMIN_PASSWORD: adminPassword },
    stdio: ["pipe", "pipe", "pipe"]
  });
  fixture.stdout.on("data", (d) => { fixtureOut += String(d); });
  fixture.stderr.on("data", (d) => { fixtureErr += String(d); });
  let fixtureReady = false;
  for (let i = 0; i < 600; i++) {
    if (fixture.exitCode !== null) {
      throw new Error("fixture exited early: " + fixtureErr + fixtureOut);
    }
    if (fixtureOut.includes("FIXTURE_READY")) {
      fixtureReady = true;
      break;
    }
    await sleep(100);
  }
  if (!fixtureReady) {
    throw new Error("fixture did not become ready: " + fixtureErr + fixtureOut);
  }
  const readyLine = fixtureOut.split(/\r?\n/).find((l) => l.includes("FIXTURE_READY"));
  logLine("[browser-setup] " + readyLine);

  const chromePath = process.env.CHROME_PATH || "C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe";
  const debugPort = await freePort();
  const profileDir = path.join(tmpDir, "chrome-profile");
  chrome = spawn(chromePath, [
    "--headless=new",
    "--disable-gpu",
    "--no-first-run",
    "--no-default-browser-check",
    "--disable-background-networking",
    "--disable-component-update",
    "--disable-sync",
    "--disable-extensions",
    "--disable-features=Translate,MediaRouter,OptimizationHints",
    "--hide-scrollbars",
    "--remote-allow-origins=*",
    "--remote-debugging-port=" + debugPort,
    "--user-data-dir=" + profileDir,
    "--window-size=" + desktopWidth + "," + desktopHeight,
    "about:blank"
  ], { stdio: ["ignore", "ignore", "pipe"] });
  chrome.stderr.on("data", (d) => { chromeErr += String(d); });

  let target = null;
  for (let i = 0; i < 150; i++) {
    try {
      const r = await fetch("http://127.0.0.1:" + debugPort + "/json/list");
      if (r.ok) {
        const list = await r.json();
        target = list.find((t) => t.type === "page" && t.webSocketDebuggerUrl);
        if (target) {
          break;
        }
      }
    } catch (ignore) {
      // Chrome still booting
    }
    await sleep(100);
  }
  if (!target) {
    throw new Error("Chrome CDP target not found: " + chromeErr.slice(-2000));
  }
  cdp = new CDP(target.webSocketDebuggerUrl);
  await cdp.connect();

  const jsExceptions = [];
  const consoleErrorCalls = [];
  const logErrors = [];
  cdp.on("Runtime.exceptionThrown", (p) => {
    jsExceptions.push((p.exceptionDetails && (p.exceptionDetails.exception?.description || p.exceptionDetails.text)) || "unknown exception");
  });
  cdp.on("Runtime.consoleAPICalled", (p) => {
    if (p.type === "error") {
      consoleErrorCalls.push((p.args || []).map((a) => a.value ?? a.description ?? "").join(" "));
    }
  });
  cdp.on("Log.entryAdded", (p) => {
    const e = p.entry || {};
    if (e.level === "error") {
      logErrors.push({ source: e.source || "", text: e.text || "", url: e.url || "" });
    }
  });

  await cdp.send("Page.enable");
  await cdp.send("Runtime.enable");
  await cdp.send("Log.enable");
  await cdp.send("Network.enable");
  await cdp.send("Emulation.setDeviceMetricsOverride", { width: desktopWidth, height: desktopHeight, deviceScaleFactor: 1, mobile: false });

  async function evaluate(expression) {
    const r = await cdp.send("Runtime.evaluate", { expression, returnByValue: true, awaitPromise: true });
    if (r.exceptionDetails) {
      throw new Error("page evaluation failed: " + (r.exceptionDetails.exception?.description || r.exceptionDetails.text));
    }
    return r.result ? r.result.value : undefined;
  }

  async function waitFor(description, expression, timeoutMs = 10000, intervalMs = 100) {
    const start = Date.now();
    let last;
    while (Date.now() - start < timeoutMs) {
      try {
        last = await evaluate(expression);
        if (last) {
          return last;
        }
      } catch (err) {
        last = String(err.message || err);
      }
      await sleep(intervalMs);
    }
    throw new Error("timeout waiting for " + description + " (last=" + JSON.stringify(last) + ")");
  }

  async function setField(selector, value) {
    const result = await evaluate("(() => { const el = document.querySelector(" + JSON.stringify(selector) + "); if (!el) return 'missing'; if (el.disabled) return 'disabled'; el.focus(); el.value = " + JSON.stringify(value) + "; el.dispatchEvent(new Event('input', { bubbles: true })); return 'ok'; })()");
    if (result !== "ok") {
      throw new Error("setField " + selector + ": " + result);
    }
  }

  async function clickSelector(selector) {
    const result = await evaluate("(() => { const el = document.querySelector(" + JSON.stringify(selector) + "); if (!el) return 'missing'; if (el.disabled) return 'disabled'; el.click(); return 'ok'; })()");
    if (result !== "ok") {
      throw new Error("clickSelector " + selector + ": " + result);
    }
  }

  async function clickRowAction(username, action) {
    const result = await evaluate("(() => { const rows = Array.from(document.querySelectorAll('#users-body tr')); const row = rows.find(tr => (tr.querySelector('.user-name')?.textContent || '') === " + JSON.stringify(username) + "); if (!row) return 'no-row'; const btn = row.querySelector('button[data-action=" + JSON.stringify(action) + "]'); if (!btn) return 'no-button'; if (btn.disabled) return 'disabled'; btn.click(); return 'ok'; })()");
    if (result !== "ok") {
      throw new Error("clickRowAction " + username + "/" + action + ": " + result);
    }
  }

  async function screenshot(name, fullPage = false) {
    // Let short CSS panel/modal open animations finish so captures never show
    // a mid-transition frame (e.g. a half-opacity confirmation dialog).
    await sleep(220);
    let lastErr = null;
    for (let attempt = 0; attempt < 6; attempt++) {
      try {
        const params = { format: "png" };
        if (fullPage) {
          const metrics = await cdp.send("Page.getLayoutMetrics");
          const size = metrics.cssContentSize;
          params.captureBeyondViewport = true;
          params.clip = { x: 0, y: 0, width: Math.ceil(size.width), height: Math.ceil(size.height), scale: 1 };
        }
        const shot = await cdp.send("Page.captureScreenshot", params);
        fs.writeFileSync(path.join(screenshotsDir, name), Buffer.from(shot.data, "base64"));
        return;
      } catch (err) {
        lastErr = err;
        await sleep(250);
      }
    }
    throw lastErr || new Error("screenshot failed");
  }

  async function waitToastsGone() {
    await waitFor("toasts auto-dismiss", "document.getElementById('toast-stack').children.length === 0", 8000, 100);
  }

  async function checkMechanicalStyles(label) {
    const audit = await evaluate("(() => { const sels = '.login-card,.login-grid,.machine-plate,.field-code,.panel,.stat-card,.btn,.btn-estop,.seg-btn,.segmented,.search-wrap input,.user-avatar,.badge,.mini-badge,.ip-entry,.ip-flag,.modal,.modal-icon,.modal-fixed-note,.icon-btn,.toast,.service-bar'; const bad = []; let checked = 0; let maxRadius = 0; for (const el of document.querySelectorAll(sels)) { const cs = getComputedStyle(el); for (const m of String(cs.borderRadius || '0').matchAll(/[0-9.]+/g)) { const v = parseFloat(m[0]); checked++; if (v > maxRadius) maxRadius = v; if (v > 2.01) bad.push('radius:' + el.className + ':' + cs.borderRadius); } const bf = cs.backdropFilter || cs.webkitBackdropFilter || 'none'; if (bf !== 'none' && bf !== '') bad.push('backdrop:' + el.className + ':' + bf); } return { checked, maxRadius, bad, glass: document.querySelectorAll('.glass').length }; })()");
    ok(audit.bad.length === 0 && audit.glass === 0 && audit.maxRadius <= 2.01, "mechanical style audit (" + label + "): " + audit.checked + " radii checked, max=" + audit.maxRadius + "px, no glass/backdrop-filter");
  }

  async function checkDesktopWidth(width, height, label) {
    await cdp.send("Emulation.setDeviceMetricsOverride", { width, height, deviceScaleFactor: 1, mobile: false });
    await sleep(260);
    const m = await evaluate("(() => { const cards = Array.from(document.querySelectorAll('.stats-grid .stat-card')).map(el => el.getBoundingClientRect()); const top = document.querySelector('.topbar').getBoundingClientRect(); const hero = document.querySelector('.hero-row').getBoundingClientRect(); return { innerWidth: window.innerWidth, scrollWidth: document.documentElement.scrollWidth, cards: cards.length, cardsInside: cards.every(r => r.left >= -0.5 && r.right <= window.innerWidth + 0.5), topInside: top.left >= -0.5 && top.right <= window.innerWidth + 0.5, heroInside: hero.left >= -0.5 && hero.right <= window.innerWidth + 0.5 }; })()");
    ok(m.scrollWidth <= m.innerWidth + 1 && m.cards === 4 && m.cardsInside && m.topInside && m.heroInside, "desktop " + label + " " + width + "x" + height + ": no overflow; topbar, hero and 4 stat cards fit viewport (scrollWidth=" + m.scrollWidth + ")");
  }

  // 1. First visit shows login screen without an error banner.
  await cdp.send("Page.navigate", { url: browserBase + "/admin/" });
  await waitFor("initial login view", "document.readyState === 'complete' && !document.getElementById('login-view').classList.contains('hidden')", 15000);
  ok((await evaluate("document.title")) === "三亚中学校园在线 · 管理后台", "page title is 三亚中学校园在线 · 管理后台");
  ok((await evaluate("document.getElementById('login-error').classList.contains('hidden')")) === true, "first visit shows no stale login error");
  await screenshot("01-login.png");

  // 2. Wrong password -> Chinese error, then correct password -> dashboard.
  await setField("#login-username", adminUser);
  await setField("#login-password", wrongPassword);
  await clickSelector("#login-submit");
  await waitFor("wrong-password Chinese error", "(() => { const e = document.getElementById('login-error'); return !e.classList.contains('hidden') && e.textContent.includes('管理员用户名或密码错误'); })()", 12000);
  ok(true, "wrong admin password shows Chinese credentials error");
  ok((await evaluate("!document.getElementById('login-submit').disabled && document.getElementById('login-password').value === ''")) === true, "login form re-enabled and password cleared after failure");
  await screenshot("02-login-error.png");

  await setField("#login-password", adminPassword);
  await clickSelector("#login-submit");
  await waitFor("dashboard initial data", "!document.getElementById('app-view').classList.contains('hidden') && document.getElementById('stat-total').textContent.trim() === '8' && document.getElementById('stat-online').textContent.trim() === '4' && document.querySelectorAll('#users-body tr').length === 8", 20000);
  ok(true, "correct admin password opens dashboard with 8 fictional users and 4 online");

  // 3. Admin cookie security and web-storage hygiene.
  const cookies = (await cdp.send("Network.getCookies", { urls: [browserBase + "/admin/"] })).cookies;
  const adminCookie = cookies.find((c) => c.name === "__Host-sidadmin");
  ok(adminCookie && adminCookie.httpOnly === true && adminCookie.secure === true && adminCookie.sameSite === "Strict" && adminCookie.path === "/" && adminCookie.domain === "localhost", "browser stored __Host-sidadmin as HttpOnly/Secure/SameSite=Strict/Path=/ host-only");
  const snap = await evaluate("(() => { const txt = id => document.getElementById(id).textContent.trim(); const app = document.getElementById('app-view'); return { total: txt('stat-total'), online: txt('stat-online'), onlineSub: txt('stat-online-sub'), room: txt('stat-room'), roomSub: txt('stat-room-sub'), banned: txt('stat-banned'), admin: txt('admin-name'), rows: document.querySelectorAll('#users-body tr').length, auditRows: document.querySelectorAll('#audit-body tr').length, bodyText: app.innerText, scriptNodes: document.querySelectorAll('#users-body script, #audit-body script').length, xssType: typeof window.__xss, cookieVisible: document.cookie, localLen: localStorage.length, sessionLen: sessionStorage.length, hasPassword: app.innerText.includes(" + JSON.stringify(adminPassword) + ") }; })()");
  ok(snap.total === "8" && snap.online === "4" && snap.room === "2" && snap.banned === "1", "top stat cards show total=8, online=4, inRoom=2, banned=1");
  ok(snap.onlineSub.includes("连接 4 条") && snap.roomSub.includes("房间 1 个") && snap.roomSub.includes("连接 4 条"), "online/room cards include WS connections and room count");
  ok(snap.onlineSub.includes("4 条") && snap.roomSub.includes("1 个"), "connection and room counters match fixture");
  ok(snap.admin === "admin" && snap.rows === 8 && snap.auditRows >= 1, "admin name shown, 8 user rows and seeded audit row rendered");
  ok(snap.xssType === "undefined" && snap.scriptNodes === 0, "server strings created no script nodes; window.__xss stays undefined");
  ok(snap.bodyText.includes("<script>window.__xss=1</script> 演示：多次违规"), "script-looking ban reason is displayed as literal text via textContent");
  ok(snap.cookieVisible.indexOf("sidadmin") === -1 && snap.localLen === 0 && snap.sessionLen === 0, "HttpOnly admin cookie not readable from JS; localStorage and sessionStorage empty");
  ok(snap.hasPassword === false, "admin password never appears in rendered dashboard");
  const ipSnap = await evaluate("(() => { const rowOf = name => Array.from(document.querySelectorAll('#users-body tr')).find(tr => tr.querySelector('.user-name')?.textContent === name); const lin = rowOf('demo_linxia'); const su = rowOf('demo_suqing'); const headers = Array.from(document.querySelectorAll('.users-table thead th')).map(th => th.textContent.trim()); const linIPs = lin ? Array.from(lin.querySelectorAll('.ip-entry')).map(e => ({ ip: e.querySelector('.ip-addr')?.textContent || '', text: e.innerText })) : []; return { headers, linText: lin ? lin.innerText : '', linIPs, suIPs: su ? Array.from(su.querySelectorAll('.ip-entry')).map(e => e.innerText) : [], tableHasLoopback: document.getElementById('users-body').innerText.includes('127.0.0.1'), ipScripts: document.querySelectorAll('#users-body .ip-cell script').length }; })()");
  ok(ipSnap.headers.includes("IP 地址") && ipSnap.linIPs.length === 3 && ipSnap.linIPs[0].ip === "2001:db8:10::21" && ipSnap.linIPs[0].text.includes("最新") && ipSnap.linIPs[0].text.includes("WS 建立"), "IP column is present and shows latest fixture IP first with source label (demo_linxia: ws IPv6)");
  ok(ipSnap.linText.includes("203.0.113.10") && ipSnap.linText.includes("198.51.100.21") && ipSnap.linText.includes("2001:db8:10::21") && ipSnap.linText.includes("注册") && ipSnap.linText.includes("登录"), "all distinct IPv4/IPv6 history for demo_linxia is visible with source annotations");
  ok(ipSnap.suIPs.length === 1 && ipSnap.suIPs[0].includes("203.0.113.13") && ipSnap.suIPs[0].includes("2 次"), "repeat IP stays one row and shows seen count (demo_suqing: 2 次)");
  ok(ipSnap.tableHasLoopback === false && ipSnap.ipScripts === 0, "fixture IP column uses documentation IPs only and contains no injected script nodes");
  await checkMechanicalStyles("dashboard");
  const desktopSizes = [[desktopWidth, desktopHeight, "target"], [1440, 900, "regression"], [1600, 1000, "regression"]];
  const seenSizes = new Set();
  for (const [w, h, label] of desktopSizes) {
    const key = w + "x" + h;
    if (seenSizes.has(key)) {
      continue;
    }
    seenSizes.add(key);
    await checkDesktopWidth(w, h, label);
  }
  await cdp.send("Emulation.setDeviceMetricsOverride", { width: desktopWidth, height: desktopHeight, deviceScaleFactor: 1, mobile: false });
  await sleep(300);
  await screenshot("03-dashboard.png", true);

  // 4. Search and status filter are instant client-side operations.
  await setField("#user-search", "lin");
  await waitFor("search filter", "document.querySelectorAll('#users-body tr').length === 1 && document.querySelector('#users-body tr .user-name').textContent === 'demo_linxia'", 3000);
  ok(true, "search by username filters to demo_linxia");
  await setField("#user-search", "999");
  await waitFor("empty filter state", "!document.getElementById('users-empty').classList.contains('hidden') && document.getElementById('users-empty-title').textContent.includes('没有符合条件')", 3000);
  ok(true, "empty search state explains that no users match");
  await setField("#user-search", "");
  await clickSelector('.seg-btn[data-filter="online"]');
  await waitFor("online filter", "document.querySelectorAll('#users-body tr').length === 4", 3000);
  ok(true, "online filter shows 4 users");
  await clickSelector('.seg-btn[data-filter="banned"]');
  await waitFor("banned filter", "document.querySelectorAll('#users-body tr').length === 1 && document.querySelector('#users-body tr .user-name').textContent === 'demo_hechuan'", 3000);
  ok(true, "banned filter shows only demo_hechuan");
  await clickSelector('.seg-btn[data-filter="all"]');
  await waitFor("all filter", "document.querySelectorAll('#users-body tr').length === 8", 3000);
  ok(true, "filter reset back to all 8 users");

  // 5. Pure polling: drop one fixture WS via fixture stdin; UI must reflect within <=2s poll window.
  fixture.stdin.write("close demo_songwei\n");
  const pollStart = Date.now();
  await waitFor("polling reflects WS disconnect", "document.getElementById('stat-online').textContent.trim() === '3' && document.getElementById('stat-online-sub').textContent.includes('3 条') && (() => { const row = Array.from(document.querySelectorAll('#users-body tr')).find(tr => tr.querySelector('.user-name')?.textContent === 'demo_songwei'); return row && row.innerText.includes('离线'); })()", 5000, 50);
  const pollElapsed = Date.now() - pollStart;
  ok(pollElapsed <= 2500, "2s auto polling reflected external WS disconnect in " + pollElapsed + " ms");
  ok((await evaluate("document.getElementById('stat-room').textContent.trim() === '2'")) === true, "room stats unchanged by idle WS disconnect");

  // 6. Kick demo_zhouan through confirmation modal with reason.
  await clickRowAction("demo_zhouan", "kick");
  await waitFor("kick modal", "!document.getElementById('modal-backdrop').classList.contains('hidden') && document.getElementById('modal-title').textContent === '确认踢出用户'", 3000);
  const kickModal = await evaluate("(() => ({ title: document.getElementById('modal-title').textContent, target: document.getElementById('modal-target').textContent, impact: document.getElementById('modal-impact').textContent, hint: document.getElementById('reason-hint').textContent, confirm: document.getElementById('modal-confirm').textContent }))()");
  ok(kickModal.target === "demo_zhouan" && kickModal.impact.includes("断开") && kickModal.impact.includes("注销") && kickModal.impact.includes("重新登录") && kickModal.hint.includes("选填"), "kick confirmation shows target and session-revoke impact before applying");
  await setField("#modal-reason", "演示：测试踢出");
  await screenshot("04-kick-confirm.png");
  await clickSelector("#modal-confirm");
  await waitFor("kick applied", "document.getElementById('modal-backdrop').classList.contains('hidden') && document.getElementById('stat-online').textContent.trim() === '2' && document.getElementById('stat-online-sub').textContent.includes('2 条') && (() => { const row = Array.from(document.querySelectorAll('#users-body tr')).find(tr => tr.querySelector('.user-name')?.textContent === 'demo_zhouan'); return row && row.querySelector('.online-text')?.textContent === '离线' && row.querySelectorAll('.mini-badge').length === 0; })()", 8000);
  const kickAudit = await evaluate("(() => { const row = document.querySelector('#audit-body tr'); return row ? row.innerText : ''; })()");
  ok(kickAudit.includes("demo_zhouan") && kickAudit.includes("演示：测试踢出") && kickAudit.includes("踢出"), "kick immediately lowers stats and adds audit row with reason");
  const kickToast = await evaluate("document.getElementById('toast-stack').innerText");
  ok(kickToast.includes("已踢出 demo_zhouan"), "kick success toast names the target user");
  await waitToastsGone();

  // 7. Ban demo_linxia: empty reason blocked client-side, then confirm and verify.
  await clickRowAction("demo_linxia", "ban");
  await waitFor("ban modal", "!document.getElementById('modal-backdrop').classList.contains('hidden') && document.getElementById('modal-title').textContent === '确认封禁账号'", 3000);
  const banModal = await evaluate("(() => ({ target: document.getElementById('modal-target').textContent, impact: document.getElementById('modal-impact').textContent, hint: document.getElementById('reason-hint').textContent }))()");
  ok(banModal.target === "demo_linxia" && banModal.hint.includes("必填") && banModal.impact.includes("禁止其登录"), "ban confirmation shows target, required reason and ban-until-unban impact");
  await clickSelector("#modal-confirm");
  await waitFor("ban empty reason validation", "!document.getElementById('modal-error').classList.contains('hidden') && document.getElementById('modal-error').textContent.includes('请填写封禁原因')", 2500);
  ok((await evaluate("!document.getElementById('modal-backdrop').classList.contains('hidden')")) === true, "empty ban reason is rejected client-side without closing modal");
  await setField("#modal-reason", "演示封禁：破坏课堂秩序");
  await screenshot("05-ban-confirm.png");
  await clickSelector("#modal-confirm");
  await waitFor("ban applied", "document.getElementById('modal-backdrop').classList.contains('hidden') && document.getElementById('stat-banned').textContent.trim() === '2' && document.getElementById('stat-online').textContent.trim() === '1' && document.getElementById('stat-room').textContent.trim() === '1' && document.getElementById('stat-online-sub').textContent.includes('1 条') && (() => { const row = Array.from(document.querySelectorAll('#users-body tr')).find(tr => tr.querySelector('.user-name')?.textContent === 'demo_linxia'); return row && row.innerText.includes('已封禁') && row.innerText.includes('演示封禁：破坏课堂秩序') && !!row.querySelector('button[data-action=\"unban\"]') && !row.querySelector('button[data-action=\"kick\"]'); })()", 8000);
  const banAudit = await evaluate("document.querySelector('#audit-body tr').innerText");
  ok(banAudit.includes("demo_linxia") && banAudit.includes("演示封禁：破坏课堂秩序") && banAudit.includes("封禁"), "ban updates table/stats immediately and writes audit row");
  ok((await evaluate("document.getElementById('toast-stack').innerText")).includes("已封禁 demo_linxia"), "ban success toast names the target user");
  await checkMechanicalStyles("ban-applied-modal-hidden-toast");
  await screenshot("05b-ban-applied-toast.png", true);
  await waitToastsGone();

  // 8. Unban demo_hechuan, confirm normal state returns and XSS-looking data stayed inert.
  await clickRowAction("demo_hechuan", "unban");
  await waitFor("unban modal", "!document.getElementById('modal-backdrop').classList.contains('hidden') && document.getElementById('modal-title').textContent === '确认解除封禁'", 3000);
  ok((await evaluate("document.getElementById('modal-impact').textContent")).includes("不会自动登录"), "unban confirmation explains old sessions are not restored");
  await setField("#modal-reason", "演示：复核后解封");
  await clickSelector("#modal-confirm");
  await waitFor("unban applied", "document.getElementById('modal-backdrop').classList.contains('hidden') && document.getElementById('stat-banned').textContent.trim() === '1' && (() => { const row = Array.from(document.querySelectorAll('#users-body tr')).find(tr => tr.querySelector('.user-name')?.textContent === 'demo_hechuan'); return row && row.innerText.includes('正常') && !row.innerText.includes('已封禁') && !!row.querySelector('button[data-action=\"ban\"]') && !!row.querySelector('button[data-action=\"kick\"]'); })()", 8000);
  const after = await evaluate("(() => ({ xssType: typeof window.__xss, scriptNodes: document.querySelectorAll('#users-body script, #audit-body script').length, auditRows: document.querySelectorAll('#audit-body tr').length, auditText: document.getElementById('audit-body').innerText, toast: document.getElementById('toast-stack').innerText, total: document.getElementById('stat-total').textContent.trim(), banned: document.getElementById('stat-banned').textContent.trim() }))()");
  ok(after.xssType === "undefined" && after.scriptNodes === 0, "script-looking reason remained inert after ban/unban table re-renders");
  ok(after.auditRows === 4 && after.auditText.includes("解封") && after.auditText.includes("演示：复核后解封") && after.total === "8" && after.banned === "1", "audit trail shows 4 newest actions; unban does not change total users");
  ok(after.toast.includes("已解除 demo_hechuan 的封禁"), "unban success toast names the target user");
  await waitToastsGone();
  await screenshot("06-after-actions.png", true);

  // 8b. Global service kill switch: emergency-stop button, confirmation,
  // offline state + toast + audit, restore, and old connections stay dead.
  const serviceInit = await evaluate("(() => ({ offline: document.getElementById('service-bar').classList.contains('is-offline'), kicker: document.getElementById('service-kicker').textContent, label: document.getElementById('service-toggle-label').textContent, online: document.getElementById('stat-online').textContent.trim() }))()");
  ok(serviceInit.offline === false && serviceInit.kicker.includes("SERVICE ONLINE // 联机服务运行中") && serviceInit.label === "一键下线" && serviceInit.online === "1", "service control bar starts online with emergency-stop button 一键下线");

  await clickSelector("#service-toggle-btn");
  await waitFor("service offline modal", "!document.getElementById('modal-backdrop').classList.contains('hidden') && document.getElementById('modal-title').textContent === '确认下线联机服务'", 3000);
  const offlineModal = await evaluate("(() => ({ target: document.getElementById('modal-target').textContent, uid: document.getElementById('modal-uid').textContent, impact: document.getElementById('modal-impact').textContent, fixed: document.getElementById('modal-fixed-reason').textContent, noteVisible: !document.getElementById('modal-service-note').classList.contains('hidden'), reasonHidden: document.getElementById('modal-reason').classList.contains('hidden'), confirm: document.getElementById('modal-confirm').textContent, iconClass: document.getElementById('modal-icon').className }))()");
  ok(offlineModal.target === "全站所有玩家" && offlineModal.uid === "SCOPE // GLOBAL" && offlineModal.impact.includes("将立即断开所有在线玩家、注销全部玩家登录会话并阻止新注册/登录/联机；管理员后台不受影响。") && offlineModal.noteVisible && offlineModal.fixed === "管理员一键下线" && offlineModal.reasonHidden && offlineModal.confirm === "确认下线" && offlineModal.iconClass.includes("tone-ban"), "one-click offline confirmation explains global player impact, admin immunity and fixed system audit reason");
  await screenshot("10-service-offline-confirm.png");
  await clickSelector("#modal-confirm");
  await waitFor("service offline applied", "document.getElementById('modal-backdrop').classList.contains('hidden') && document.getElementById('service-bar').classList.contains('is-offline') && document.getElementById('service-kicker').textContent.includes('SERVICE OFFLINE // 联机已下线') && document.getElementById('stat-online').textContent.trim() === '0' && document.getElementById('stat-room').textContent.trim() === '0' && document.getElementById('stat-online-sub').textContent.includes('0 条') && document.getElementById('service-toggle-label').textContent === '恢复联机'", 8000);
  const offlineState = await evaluate("(() => { const rows = Array.from(document.querySelectorAll('#users-body tr')); return { kicker: document.getElementById('service-kicker').textContent, detail: document.getElementById('service-detail').textContent, label: document.getElementById('service-toggle-label').textContent, toast: document.getElementById('toast-stack').innerText, topAudit: document.querySelector('#audit-body tr')?.innerText || '', auditRows: document.querySelectorAll('#audit-body tr').length, total: document.getElementById('stat-total').textContent.trim(), banned: document.getElementById('stat-banned').textContent.trim(), onlineRows: rows.filter(r => r.querySelector('.online-text')?.textContent === '在线').length, badges: document.querySelectorAll('#users-body .mini-badge').length, xss: typeof window.__xss, scripts: document.querySelectorAll('#users-body script, #audit-body script').length }; })()");
  ok(offlineState.kicker === "SERVICE OFFLINE // 联机已下线" && offlineState.detail.includes("下线时间") && offlineState.detail.includes("管理员后台保持可用") && offlineState.label === "恢复联机" && offlineState.toast.includes("联机服务已下线"), "offline state shows SERVICE OFFLINE strip, offline time, 恢复联机 button and success toast");
  ok(offlineState.auditRows === 5 && offlineState.topAudit.includes("一键下线") && offlineState.topAudit.includes("全站") && offlineState.topAudit.includes("管理员一键下线") && offlineState.topAudit.includes("SCOPE // GLOBAL") && !offlineState.topAudit.includes("#null") && offlineState.xss === "undefined" && offlineState.scripts === 0, "service_offline audit row shows 全站/fixed reason without #null and stays text-safe");
  ok(offlineState.onlineRows === 0 && offlineState.badges === 0 && offlineState.total === "8" && offlineState.banned === "1", "offline clears all online counts/badges while keeping account totals and banned state visible");
  await checkMechanicalStyles("service-offline-toast");
  await screenshot("11-service-offline-toast-audit.png", true);
  await waitToastsGone();
  await screenshot("12-service-offline-clean.png", true);

  await clickSelector("#service-toggle-btn");
  await waitFor("service online modal", "!document.getElementById('modal-backdrop').classList.contains('hidden') && document.getElementById('modal-title').textContent === '确认恢复联机服务'", 3000);
  const onlineModal = await evaluate("(() => ({ target: document.getElementById('modal-target').textContent, impact: document.getElementById('modal-impact').textContent, fixed: document.getElementById('modal-fixed-reason').textContent, confirm: document.getElementById('modal-confirm').textContent, iconClass: document.getElementById('modal-icon').className }))()");
  ok(onlineModal.target === "全站所有玩家" && onlineModal.impact.includes("旧会话不会恢复") && onlineModal.impact.includes("重新登录") && onlineModal.fixed === "管理员一键恢复联机" && onlineModal.confirm === "确认恢复联机" && onlineModal.iconClass.includes("tone-unban"), "restore confirmation explains old sessions are not revived and uses fixed restore audit reason");
  await screenshot("13-service-online-confirm.png");
  await clickSelector("#modal-confirm");
  await waitFor("service online applied", "document.getElementById('modal-backdrop').classList.contains('hidden') && !document.getElementById('service-bar').classList.contains('is-offline') && document.getElementById('service-kicker').textContent.includes('SERVICE ONLINE // 联机服务运行中') && document.getElementById('service-toggle-label').textContent === '一键下线' && document.getElementById('stat-online').textContent.trim() === '0' && document.getElementById('stat-total').textContent.trim() === '8' && document.getElementById('stat-banned').textContent.trim() === '1'", 8000);
  const onlineState = await evaluate("(() => { const rows = Array.from(document.querySelectorAll('#users-body tr')); return { kicker: document.getElementById('service-kicker').textContent, detail: document.getElementById('service-detail').textContent, label: document.getElementById('service-toggle-label').textContent, toast: document.getElementById('toast-stack').innerText, topAudit: document.querySelector('#audit-body tr')?.innerText || '', auditRows: document.querySelectorAll('#audit-body tr').length, onlineRows: rows.filter(r => r.querySelector('.online-text')?.textContent === '在线').length, xss: typeof window.__xss }; })()");
  ok(onlineState.kicker === "SERVICE ONLINE // 联机服务运行中" && onlineState.label === "一键下线" && onlineState.toast.includes("联机服务已恢复"), "restore returns bar/button to online state and shows success toast");
  ok(onlineState.auditRows === 6 && onlineState.topAudit.includes("恢复联机") && onlineState.topAudit.includes("全站") && onlineState.topAudit.includes("管理员一键恢复联机") && onlineState.topAudit.includes("SCOPE // GLOBAL") && !onlineState.topAudit.includes("#null") && onlineState.xss === "undefined", "service_online audit row uses 全站 and fixed reason; XSS probe remains inert");
  ok(onlineState.onlineRows === 0, "after recovery old player connections are gone; online count restarts from zero until players log in again");
  await screenshot("14-service-online-restored.png", true);
  await waitToastsGone();

  // 9. Responsive mobile viewport check and screenshot (including IP column).
  await cdp.send("Emulation.setDeviceMetricsOverride", { width: 390, height: 844, deviceScaleFactor: 1, mobile: true });
  await sleep(400);
  const mobileMetrics = await evaluate("(() => { const bar = document.getElementById('service-bar').getBoundingClientRect(); const btn = document.getElementById('service-toggle-btn').getBoundingClientRect(); return { innerWidth: window.innerWidth, scrollWidth: document.documentElement.scrollWidth, appVisible: !document.getElementById('app-view').classList.contains('hidden'), barInside: bar.left >= -0.5 && bar.right <= window.innerWidth + 0.5, btnInside: btn.left >= -0.5 && btn.right <= window.innerWidth + 0.5 && btn.height >= 36 }; })()");
  ok(mobileMetrics.appVisible === true && mobileMetrics.scrollWidth <= mobileMetrics.innerWidth + 1 && mobileMetrics.barInside && mobileMetrics.btnInside, "mobile 390px layout has no horizontal page overflow and service bar/button fit (scrollWidth=" + mobileMetrics.scrollWidth + ")");
  await screenshot("07-mobile.png");
  await evaluate("(() => { const wrap = document.querySelector('.users-panel .table-wrap'); const target = Array.from(wrap.querySelectorAll('thead th')).find(th => th.textContent.trim() === 'IP 地址'); wrap.scrollLeft = Math.max(0, target.offsetLeft - 16); wrap.scrollIntoView({ block: 'start' }); window.scrollBy(0, -72); return wrap.scrollLeft; })()");
  await sleep(350);
  const mobileIP = await evaluate("(() => { const wrap = document.querySelector('.users-panel .table-wrap'); const row = Array.from(document.querySelectorAll('#users-body tr')).find(tr => tr.querySelector('.user-name')?.textContent === 'demo_linxia'); const cell = row ? row.querySelector('.ip-cell') : null; const wr = wrap.getBoundingClientRect(); const cr = cell ? cell.getBoundingClientRect() : null; return { innerWidth: window.innerWidth, scrollWidth: document.documentElement.scrollWidth, scrollLeft: wrap.scrollLeft, text: cell ? cell.innerText : '', cellVisible: !!cell && cr.width > 100 && cr.left >= wr.left - 2 && cr.right <= wr.right + 2 && cr.right <= window.innerWidth + 0.5 }; })()");
  ok(mobileIP.scrollWidth <= mobileIP.innerWidth + 1 && mobileIP.scrollLeft > 100 && mobileIP.cellVisible && mobileIP.text.includes("2001:db8:10::21") && mobileIP.text.includes("198.51.100.21") && mobileIP.text.includes("203.0.113.10"), "mobile 390px IP column is reachable via table-local horizontal scroll with all IPv6/IPv4 history readable and no page overflow");
  await screenshot("07b-mobile-ip-column.png");
  await cdp.send("Emulation.setDeviceMetricsOverride", { width: desktopWidth, height: desktopHeight, deviceScaleFactor: 1, mobile: false });
  await sleep(250);

  // 10. Removing the HttpOnly cookie makes the next 2s poll hit 401 and auto-return to login.
  await cdp.send("Network.deleteCookies", { name: "__Host-sidadmin", url: browserBase + "/" });
  const lostStart = Date.now();
  await waitFor("401 auto-return to login", "!document.getElementById('login-view').classList.contains('hidden') && document.getElementById('app-view').classList.contains('hidden') && document.getElementById('login-error').textContent.includes('会话已过期，请重新登录')", 6000, 50);
  const lostElapsed = Date.now() - lostStart;
  ok(lostElapsed <= 3200, "401 from polling returned to login automatically with expired-session message in " + lostElapsed + " ms");
  ok((await evaluate("document.getElementById('login-password').value === '' && !document.getElementById('login-submit').disabled")) === true, "expired-session login form is empty and usable");
  await screenshot("08-session-expired.png");

  // 10b. The login screen itself must also fit a 390px mobile viewport.
  await cdp.send("Emulation.setDeviceMetricsOverride", { width: 390, height: 844, deviceScaleFactor: 1, mobile: true });
  await sleep(300);
  const mobileLogin = await evaluate("(() => { const form = document.getElementById('login-form').getBoundingClientRect(); const user = document.getElementById('login-username').getBoundingClientRect(); const pass = document.getElementById('login-password').getBoundingClientRect(); return { innerWidth: window.innerWidth, scrollWidth: document.documentElement.scrollWidth, formInside: form.left >= -0.5 && form.right <= window.innerWidth + 0.5 && form.width > 200, inputsInside: user.left >= -0.5 && user.right <= window.innerWidth + 0.5 && pass.left >= -0.5 && pass.right <= window.innerWidth + 0.5, visible: !document.getElementById('login-view').classList.contains('hidden') }; })()");
  ok(mobileLogin.visible && mobileLogin.scrollWidth <= mobileLogin.innerWidth + 1 && mobileLogin.formInside && mobileLogin.inputsInside, "mobile 390px login terminal: no overflow and form/inputs fit viewport (scrollWidth=" + mobileLogin.scrollWidth + ")");
  await screenshot("09-login-mobile.png");
  await cdp.send("Emulation.setDeviceMetricsOverride", { width: desktopWidth, height: desktopHeight, deviceScaleFactor: 1, mobile: false });
  await sleep(200);

  // 11. Browser error channels: no uncaught JS exceptions, no console.error calls.
  // Expected 401 network messages from the deliberate bad-login/expiry tests are
  // recorded separately from application-level console errors.
  const jsBad = jsExceptions.filter(Boolean);
  const consoleBad = consoleErrorCalls.filter(Boolean);
  logLine("[browser-info] uncaughtExceptions=" + jsBad.length + " consoleErrorCalls=" + consoleBad.length + " browserLogErrorEntries=" + logErrors.length);
  for (const le of logErrors) {
    logLine("[browser-info] logEntry source=" + le.source + " url=" + le.url.replace(browserBase, "") + " text=" + le.text);
  }
  ok(jsBad.length === 0, "no uncaught JavaScript exceptions in the browser");
  ok(consoleBad.length === 0, "no console.error calls from the admin UI");
  const expected401Paths = ["/api/admin/me", "/api/admin/login", "/api/admin/overview", "/api/admin/users", "/api/admin/audit?limit=50"];
  const unexpectedLogErrors = logErrors.filter((e) => {
    if (e.source !== "network" || !e.text.includes("401") || !e.url.startsWith(browserBase)) {
      return true;
    }
    try {
      const u = new URL(e.url);
      return !expected401Paths.includes(u.pathname + u.search);
    } catch (ignore) {
      return true;
    }
  });
  ok(unexpectedLogErrors.length === 0, "browser network log contains only expected 401 responses from deliberate auth checks (" + logErrors.length + " entries; no application errors)");

  logLine("BROWSER TEST PASS: " + checks + " checks; fake demo fixtures only; screenshots written to " + path.relative(repoRoot, screenshotsDir).replace(/\\/g, "/") + "/");
}

try {
  await main();
} catch (err) {
  console.error("BROWSER TEST FAILED:", err && err.stack ? err.stack : err);
  if (relayOut || relayErr) {
    console.error("--- relay log tail ---\n" + (relayOut + relayErr).slice(-2500));
  }
  if (fixtureOut || fixtureErr) {
    console.error("--- fixture log tail ---\n" + (fixtureOut + fixtureErr).slice(-2500));
  }
  process.exitCode = 1;
} finally {
  try { cdp?.close(); } catch (ignore) { /* ignore */ }
  killTree(chrome);
  killTree(fixture);
  killTree(relay);
  await sleep(350);
  try { fs.writeFileSync(path.join(screenshotsDir, "browser-test.log"), logLines.join("\n") + "\n"); } catch (ignore) { /* ignore */ }
  try { fs.rmSync(tmpDir, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 }); } catch (ignore) { /* ignore */ }
}
