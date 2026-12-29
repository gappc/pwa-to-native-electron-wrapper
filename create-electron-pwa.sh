#!/usr/bin/env bash

set -e

ORIGINAL_PWD=$(pwd)
SCRIPT_DIR="$(dirname "$(readlink -f "$0")")"
CONFIG_FILE="${1:-example.config}"

show_help() {
    echo "Usage: $0 [config_file]"
    echo ""
    echo "Reads configuration parameters from a file (defaults to 'config')."
    echo "The configuration file must contain the following mandatory variables:"
    echo "  APP_NAME=\"Your App Name\""
    echo "  APP_URL=\"https://example.com/\""
    echo "  FOLDER_NAME=\"your-app-folder\""
    echo ""
    echo "Optional variables:"
    echo "  ICON_FILE=\"path/to/icon.png\""
    echo "  START_ON_LOGIN=\"true|false\""
    echo "  START_MINIMIZED=\"true|false\""
    echo "  INSTALL_AS_DESKTOP_APP=\"true|false\""
    echo "  INSTALL_DEPENDENCIES_AFTER_CREATION=\"true|false\""
    echo "  PROTOCOL_HANDLERS=\"protocol1 protocol2\" (e.g. \"teams https\")"
    echo "  DISABLE_WEBAUTHN=\"true|false\" (hide security-key sign-in; see README)"
    echo "  TRAY_LINKS=\"Label=https://...; Other=https://...\" (extra tray entries)"
    echo "  SAME_WINDOW_HOSTS=\"host1 host2\" (new windows to these hosts load in the main window)"
    echo "  TABS=\"Label=https://... extra.host; Other=https://...\" (sites side by side in tabs)"
    echo "  APP_LOG=\"true|false\" (log starts, window state, load and sign-in problems; see README)"
    exit 1
}

if [[ ! -f "$CONFIG_FILE" ]]; then
    echo "Error: Config file '$CONFIG_FILE' not found."
    echo ""
    show_help
fi

# Load configuration
source "$CONFIG_FILE"

# Validate mandatory parameters
if [[ -z "$APP_NAME" || -z "$APP_URL" || -z "$FOLDER_NAME" ]]; then
    echo "Error: Missing mandatory parameters in '$CONFIG_FILE'."
    echo ""
    show_help
fi

# Resolve ICON_FILE path to absolute
if [[ -n "$ICON_FILE" && "$ICON_FILE" != /* ]]; then
    ICON_FILE="$(pwd)/$ICON_FILE"
fi

# The .desktop basename ties three things together: the XDG application ID
# Electron reports on Wayland, WM_CLASS on X11, and the app URI it broadcasts for
# Unity launcher badges. If any of them disagrees with the installed file, the
# badge silently does nothing, so derive the name once and reuse it everywhere.
DESKTOP_BASE="${APP_NAME// /_}"
DESKTOP_FILE="$DESKTOP_BASE.desktop"

# Clean output folder if it exists
if [[ -d "app/$FOLDER_NAME" ]]; then
    echo "Cleaning existing output folder: app/$FOLDER_NAME"
    rm -rf "app/$FOLDER_NAME"
fi

echo "Creating project: app/$FOLDER_NAME"
mkdir -p "app/$FOLDER_NAME"
cd "app/$FOLDER_NAME"

# ---------------- package.json ----------------

# electron >= 45 has no install script; its binary is fetched separately after
# npm install (see the dependency step below).
cat <<EOF > package.json
{
  "name": "$FOLDER_NAME",
  "version": "1.0.0",
  "main": "main.js",
  "description": "Reusable PWA wrapper with tray support",
  "scripts": {
    "start": "electron . --no-sandbox"
  },
  "dependencies": {
    "electron": "^45.0.0"
  }
}
EOF

# ---------------- main.js ----------------

cat <<EOF > main.js
const { app, BrowserWindow, Tray, Menu, session, desktopCapturer, dialog } = require('electron');
const path = require('path');
const persistSessionCookies = require('./persist-session-cookies');
const handleDisplayMedia = require('./display-media');
const trayLinkItems = require('./tray-links');
const makeWindowOpenHandler = require('./window-open');
const { configuredTabs, createTabs, tabSessions } = require('./tabs');
const appLog = require('./app-log');

const APP_NAME = "$APP_NAME";
const APP_URL = "$APP_URL";
const START_MINIMIZED = "${START_MINIMIZED:-false}";
const PROTOCOL_HANDLERS = "${PROTOCOL_HANDLERS:-}";
const TABS = configuredTabs();
let mainWindow = null;
let tray = null;
let tabs = null;

// Loads url in the app: in the tab that owns it when TABS is set.
function loadInApp(url) {
  if (tabs) tabs.load(url);
  else mainWindow.loadURL(url);
}

function showUnread(unreadCount) {
  if (tray) tray.setToolTip(unreadCount > 0 ? \`${APP_NAME} (\${unreadCount} unread)\` : APP_NAME);
  if (app.setBadgeCount) app.setBadgeCount(unreadCount);
}

function getUrlFromArgs(args) {
  return args.find(arg => {
    try {
      const url = new URL(arg);
      return arg.startsWith('https://') || (PROTOCOL_HANDLERS && PROTOCOL_HANDLERS.split(' ').some(p => arg.startsWith(p + ':')));
    } catch {
      return false;
    }
  });
}

function handleUrl(url) {
  if (!url || !mainWindow) return;
  const isTrusted = url.startsWith('https://') || (PROTOCOL_HANDLERS && PROTOCOL_HANDLERS.split(' ').some(p => url.startsWith(p + ':')));
  if (isTrusted) {
     try {
       const parsedUrl = new URL(url);
       if (parsedUrl.protocol !== 'https:') {
         parsedUrl.protocol = 'https:';
         url = parsedUrl.toString();
       }
     } catch (e) {}

     loadInApp(url);
     if (mainWindow.isMinimized()) mainWindow.restore();
     mainWindow.show();
     mainWindow.focus();
  }
}

function createWindow() {
  mainWindow = new BrowserWindow({
    width: 1000,
    height: 800,
    show: false,
    icon: path.join(__dirname, 'icon.png'),
    autoHideMenuBar: true,
    backgroundColor: '#1f1f1f',
    webPreferences: {
      // With tabs the window's own page is the tab bar; the sites run in views.
      preload: path.join(__dirname, TABS.length ? 'tabbar-preload.js' : 'preload.js')
    }
  });

  appLog.watch(mainWindow);
  mainWindow.setMenu(null);

  if (TABS.length) {
    mainWindow.loadFile(path.join(__dirname, 'tabbar.html'));
    tabs = createTabs(mainWindow, {
      tabs: TABS,
      preload: path.join(__dirname, 'preload.js'),
      startUrl: getUrlFromArgs(process.argv),
      onChange: ({ unread, title }) => {
        if (title) mainWindow.setTitle(title);
        showUnread(unread);
      }
    });
  } else {
    mainWindow.webContents.setWindowOpenHandler(makeWindowOpenHandler(
      () => mainWindow.webContents.getURL(),
      url => mainWindow.loadURL(url)
    ));

    const startUrl = getUrlFromArgs(process.argv) || APP_URL;
    mainWindow.loadURL(startUrl);

    mainWindow.on('page-title-updated', (event, title) => {
      const match = title.match(/^\((\d+)\)/);
      showUnread(match ? parseInt(match[1], 10) : 0);
    });
  }

  // START_MINIMIZED applies only to the start at login: the autostart entry
  // passes --start-minimized, the app-menu entry does not. Otherwise a start
  // from the app menu would also stay hidden in the tray.
  mainWindow.once('ready-to-show', () => {
    const startHidden = START_MINIMIZED === "true" && process.argv.includes('--start-minimized');
    if (!startHidden) {
      mainWindow.show();
    }
  });

  mainWindow.on('close', (event) => {
    if (!app.isQuiting) {
      event.preventDefault();
      mainWindow.hide();
    }
  });
}

function createTray() {
  tray = new Tray(path.join(__dirname, 'icon.png'));

  const contextMenu = Menu.buildFromTemplate([
    { label: APP_NAME, click: () => mainWindow.show() },
    ...trayLinkItems(url => {
      loadInApp(url);
      mainWindow.show();
      mainWindow.focus();
    }),
    { type: 'separator' },
    {
      label: 'Quit',
      click: () => {
        app.isQuiting = true;
        app.quit();
      }
    }
  ]);

  tray.setToolTip(APP_NAME);
  tray.setContextMenu(contextMenu);

  tray.on('click', () => {
    if (mainWindow.isVisible()) {
      mainWindow.hide();
    } else {
      mainWindow.show();
    }
  });
}

app.setName("$FOLDER_NAME");

// On logout or power-off systemd sends SIGTERM to all of the app's processes at
// once. The GPU helper dies, Chromium cannot relaunch it and would abort with
// "GPU process isn't usable" instead of finishing its clean shutdown.
app.commandLine.appendSwitch('disable-gpu-process-crash-limit');

// Closing the window only hides it (see createWindow). A quit started by the
// system (SIGTERM, logout) must not be cancelled by that.
app.on('before-quit', () => {
  app.isQuiting = true;
});

// Must match the installed .desktop filename and be set before 'ready'. Electron
// would otherwise infer a name from setName() above, and that inferred value is
// what it broadcasts for Unity launcher badges. If it names a .desktop file that
// does not exist, setBadgeCount() still returns true but no badge ever appears.
app.setDesktopName("$DESKTOP_FILE");

const gotLock = app.requestSingleInstanceLock();
appLog.begin(app, gotLock);

if (!gotLock) {
  app.quit();
} else {
  app.on('second-instance', (event, commandLine) => {
    appLog.secondInstance(mainWindow);
    if (mainWindow) {
      if (mainWindow.isMinimized()) mainWindow.restore();
      const url = getUrlFromArgs(commandLine);
      if (url) {
        handleUrl(url);
      } else {
        mainWindow.show();
      }
    }
  });

  app.on('open-url', (event, url) => {
    event.preventDefault();
    handleUrl(url);
  });

  app.whenReady().then(() => {
    // Every session a page runs in: one per tab, or the default one.
    const sessions = TABS.length ? tabSessions(TABS) : [session.defaultSession];
    for (const s of sessions) {
      persistSessionCookies(s.cookies);
      appLog.watchCookies(s.cookies);
      handleDisplayMedia({ session: s, desktopCapturer, dialog, getWindow: () => mainWindow });
    }

    // A plain Chrome user agent with the Chromium version electron really ships.
    const chromeMajor = process.versions.chrome.split('.')[0];
    app.userAgentFallback = \`Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/\${chromeMajor}.0.0.0 Safari/537.36\`;

    if (PROTOCOL_HANDLERS) {
      PROTOCOL_HANDLERS.split(' ').forEach(protocol => {
        if (protocol && !app.isDefaultProtocolClient(protocol)) {
          app.setAsDefaultProtocolClient(protocol);
        }
      });
    }

    createWindow();
    createTray();
  });
}

app.on('activate', () => {
  if (mainWindow) mainWindow.show();
});
EOF

# ---------------- app-log.js ----------------

cat <<EOF > app-log.js
const ENABLED = "${APP_LOG:-false}" === "true";
EOF
cat <<'EOF' >> app-log.js

// App log: records what is needed to analyse a problem afterwards, e.g. a start
// that shows no window or a sign-in that is suddenly gone. Enabled with
// APP_LOG="true"; written to app.log in the app's user-data folder
// (~/.config/<FOLDER_NAME>/).
//
// Sign-in URLs carry tokens and page titles carry names, so neither is ever
// written: pages appear as host names only, cookies as name and domain without
// their value. Focus changes are recorded only for a short time after a start,
// so the log does not become a record of when the app is used.

const fs = require('fs');
const path = require('path');

const MAX_BYTES = 1024 * 1024;
const TRIM_EVERY = 500;
const WATCH_MS = 30 * 1000;
const REPEAT_MS = 60 * 1000;
const SNAPSHOTS_MS = [1000, 5000, 15000];
const START_EVENTS = ['ready-to-show', 'show', 'hide', 'focus', 'blur', 'minimize', 'restore'];
const BLOCK_CHECK_MS = 1000;
const BLOCKED_MS = 2000;

let file = null;
let watchUntil = 0;
let writes = 0;
const recent = new Map();

function hostOf(url) {
  try {
    const { protocol, host } = new URL(url);
    return host || protocol;
  } catch { return 'invalid URL'; }
}

function state(win) {
  if (!win) return 'no window';
  if (win.isDestroyed()) return 'window destroyed';
  return `visible=${win.isVisible()} focused=${win.isFocused()} minimized=${win.isMinimized()}`;
}

// Logging must never keep the app from working.
function write(message) {
  if (!file) return;
  try {
    fs.appendFileSync(file, `${new Date().toISOString()} pid=${process.pid} ${message}\n`, { mode: 0o600 });
    if (++writes % TRIM_EVERY === 0) trim();
  } catch {}
}

// For events that can come in floods (retries): the same message at most once
// per minute.
function writeOnce(message) {
  const now = Date.now();
  if (now - (recent.get(message) ?? -Infinity) < REPEAT_MS) return;
  if (recent.size > 1000) recent.clear();
  recent.set(message, now);
  write(message);
}

// Keeps the newer half once the file is too large.
function trim() {
  try {
    if (fs.statSync(file).size <= MAX_BYTES) return;
    const lines = fs.readFileSync(file, 'utf8').split('\n');
    fs.writeFileSync(file, lines.slice(Math.floor(lines.length / 2)).join('\n'));
  } catch {}
}

function snapshots(win) {
  watchUntil = Date.now() + WATCH_MS;
  for (const ms of SNAPSHOTS_MS) {
    setTimeout(() => write(`after ${ms}ms: ${state(win)}`), ms);
  }
}

function watchPage(contents) {
  const id = `page ${contents.id}`;
  contents.on('did-navigate', (event, url, status) => {
    writeOnce(`${id} opened ${hostOf(url)} status=${status}`);
  });
  // Sub-frames too: sites renew a sign-in in a hidden frame.
  contents.on('did-fail-load', (event, code, description, url, isMainFrame) => {
    if (code === -3) return; // ERR_ABORTED: replaced by another navigation
    writeOnce(`${id} failed to load ${hostOf(url)}: ${description || code} main-frame=${isMainFrame}`);
  });
  contents.on('render-process-gone', (event, details) => {
    write(`${id} process gone: ${details.reason} exit-code=${details.exitCode}`);
  });
  contents.on('unresponsive', () => write(`${id} unresponsive`));
  contents.on('responsive', () => write(`${id} responsive again`));
}

// A blocked main process cannot show a window or answer a second start.
function watchBlocking() {
  let last = Date.now();
  setInterval(() => {
    const late = Date.now() - last - BLOCK_CHECK_MS;
    last = Date.now();
    if (late > BLOCKED_MS) write(`main process did not run for ${late}ms (blocked or suspended)`);
  }, BLOCK_CHECK_MS).unref();
}

function begin(app, gotLock) {
  if (!ENABLED) return;
  file = path.join(app.getPath('userData'), 'app.log');
  if (!gotLock) {
    write('start: already running, handing over');
    return;
  }
  trim();
  const hidden = process.argv.includes('--start-minimized');
  write(`start: first instance, start-minimized=${hidden} uptime=${Math.round(process.uptime() * 1000)}ms`);

  app.on('web-contents-created', (event, contents) => watchPage(contents));
  app.on('child-process-gone', (event, details) => {
    writeOnce(`${details.type} process gone: ${details.reason} exit-code=${details.exitCode}`);
  });
  app.on('before-quit', () => write('quit requested'));
  app.on('quit', (event, code) => write(`quit exit-code=${code}`));
  watchBlocking();
  app.whenReady().then(() => {
    const { powerMonitor } = require('electron');
    powerMonitor.on('suspend', () => write('computer suspends'));
    powerMonitor.on('resume', () => write('computer resumed'));
  });
}

function watch(win) {
  if (!file) return;
  write('window created');
  for (const name of START_EVENTS) {
    win.on(name, () => {
      if (Date.now() < watchUntil) write(`window ${name}: ${state(win)}`);
    });
  }
  snapshots(win);
}

// Lost cookies explain a lost sign-in. Replaced ones are normal and skipped.
function watchCookies(cookies) {
  if (!file) return;
  cookies.on('changed', (event, cookie, cause, removed) => {
    if (removed && cause !== 'overwrite') writeOnce(`cookie removed: ${cookie.name} ${cookie.domain} (${cause})`);
  });
}

function secondInstance(win) {
  if (!file) return;
  write(`second start received: ${state(win)}`);
  if (win) snapshots(win);
}

module.exports = { begin, watch, watchCookies, secondInstance };
EOF

# ---------------- persist-session-cookies.js ----------------

cat <<'EOF' > persist-session-cookies.js
// Electron never writes session cookies (cookies without an expiry) to disk, so
// they are gone after every restart. Some web apps rely on them surviving, the
// way a browser with "continue where you left off" keeps them. Microsoft Teams,
// for example, keeps the key that encrypts its saved login tokens in one
// (msal.cache.encryption). Losing it forces a new sign-in after every reboot.
//
// Fix: whenever a session cookie is stored, store it again with a long expiry.
// Deleting cookies (e.g. on logout) still works as before.

// Chromium caps cookie lifetimes at 400 days.
const LIFETIME_SECONDS = 400 * 24 * 60 * 60;

function toPersistent(cookie) {
  const host = cookie.domain.replace(/^\./, '');
  const details = {
    url: `${cookie.secure ? 'https' : 'http'}://${host}${cookie.path || '/'}`,
    name: cookie.name,
    value: cookie.value,
    path: cookie.path,
    secure: cookie.secure,
    httpOnly: cookie.httpOnly,
    sameSite: cookie.sameSite,
    expirationDate: Date.now() / 1000 + LIFETIME_SECONDS
  };
  // Leaving out domain keeps a host-only cookie host-only.
  if (!cookie.hostOnly) details.domain = cookie.domain;
  return details;
}

module.exports = function persistSessionCookies(cookies) {
  cookies.on('changed', (event, cookie, cause, removed) => {
    if (removed || !cookie.session) return;
    cookies.set(toPersistent(cookie))
      .then(() => cookies.flushStore())
      .catch(err => console.warn(`Could not persist cookie ${cookie.name}: ${err.message}`));
  });
};
EOF

# ---------------- tabs.js ----------------

cat <<EOF > tabs.js
const TABS = "${TABS:-}";
EOF
cat <<'EOF' >> tabs.js

// Tabs: several sites side by side in one window, each in its own view that
// keeps running in the background (notifications, presence). Configured as
// TABS="Label=https://start.url/ extra.host other.host; Label=https://...".
// A tab owns the host of its URL plus the extra hosts. The first tab uses the
// default session, so an existing sign-in stays; every other tab gets its own
// persistent session, so the sign-ins of the tabs never mix.
// Without TABS the app shows a single page as before.

const BAR_HEIGHT = 34;

function slug(label) {
  return label.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '') || 'tab';
}

function parseTabs(value) {
  const tabs = [];
  for (const entry of value.split(';')) {
    const i = entry.indexOf('=');
    if (i < 0) continue;
    const label = entry.slice(0, i).trim();
    const [url, ...extraHosts] = entry.slice(i + 1).trim().split(/\s+/);
    let parsed;
    try { parsed = new URL(url); } catch { continue; }
    if (!label || !/^https?:$/.test(parsed.protocol)) continue;
    tabs.push({
      label,
      url,
      protocol: parsed.protocol,
      hosts: [parsed.host, ...extraHosts],
      partition: tabs.length === 0 ? null : `persist:tab-${slug(label)}`
    });
  }
  return tabs;
}

function configuredTabs() {
  return parseTabs(TABS);
}

// Index of the tab that owns url, or -1.
function tabIndexForUrl(tabs, url) {
  let parsed;
  try { parsed = new URL(url); } catch { return -1; }
  return tabs.findIndex(t => t.protocol === parsed.protocol && t.hosts.includes(parsed.host));
}

function unreadFromTitle(title) {
  const match = /^\((\d+)\)/.exec(title || '');
  return match ? parseInt(match[1], 10) : 0;
}

// Fills win (a BrowserWindow showing tabbar.html) with one view per tab.
// onChange({ unread, title }) reports the total unread count and the title of
// the active tab. Returns { load(url), sessions }.
function createTabs(win, { tabs, preload, startUrl, onChange }) {
  const { WebContentsView, ipcMain, session } = require('electron');
  const sessionOf = t => t.partition ? session.fromPartition(t.partition) : session.defaultSession;
  const titles = tabs.map(t => t.label);
  let active = 0;

  const views = tabs.map((tab, index) => {
    const view = new WebContentsView({
      webPreferences: { preload, partition: tab.partition || undefined, backgroundThrottling: false }
    });
    view.setBackgroundColor('#1f1f1f');
    view.webContents.on('page-title-updated', (event, title) => {
      titles[index] = title;
      update();
    });
    // A new window to a page another tab owns opens in that tab. Everything
    // else (sign-in pop-ups, pop-outs) stays a window, in this tab's session.
    view.webContents.setWindowOpenHandler(({ url }) => {
      const target = tabIndexForUrl(tabs, url);
      if (target < 0 || target === index) return { action: 'allow' };
      select(target);
      views[target].webContents.loadURL(url);
      return { action: 'deny' };
    });
    win.contentView.addChildView(view);
    view.webContents.loadURL(tab.url);
    return view;
  });

  function layout() {
    const { width, height } = win.getContentBounds();
    for (const view of views) {
      view.setBounds({ x: 0, y: BAR_HEIGHT, width, height: Math.max(0, height - BAR_HEIGHT) });
    }
  }

  function update() {
    const unread = titles.map(unreadFromTitle);
    win.webContents.send('tabs:state', {
      active,
      tabs: tabs.map((t, i) => ({ label: t.label, unread: unread[i] }))
    });
    onChange({ unread: unread.reduce((a, b) => a + b, 0), title: titles[active] });
  }

  function select(index) {
    active = index;
    views.forEach((view, i) => view.setVisible(i === index));
    views[index].webContents.focus();
    update();
  }

  function load(url) {
    const index = tabIndexForUrl(tabs, url);
    const target = index < 0 ? active : index;
    select(target);
    views[target].webContents.loadURL(url);
  }

  ipcMain.on('tabs:ready', event => {
    if (event.sender === win.webContents) update();
  });
  ipcMain.on('tabs:select', (event, index) => {
    if (event.sender === win.webContents && Number.isInteger(index) && index >= 0 && index < views.length) {
      select(index);
    }
  });

  win.on('resize', layout);
  win.on('show', layout);
  win.on('focus', () => views[active].webContents.focus());
  // The window's own page is the tab bar; the title comes from the active tab.
  win.on('page-title-updated', event => event.preventDefault());

  layout();
  select(0);
  if (startUrl) load(startUrl);

  return { load, views };
}

// The sessions the tabs use, so handlers can be set before any tab loads.
function tabSessions(tabs) {
  const { session } = require('electron');
  const all = tabs.map(t => t.partition ? session.fromPartition(t.partition) : session.defaultSession);
  return [...new Set(all)];
}

module.exports = { configuredTabs, parseTabs, tabIndexForUrl, unreadFromTitle, createTabs, tabSessions, BAR_HEIGHT };
EOF

cat <<'EOF' > tabbar-preload.js
// Bridge between the tab bar page and the main process.
const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('tabs', {
  onState: callback => ipcRenderer.on('tabs:state', (event, state) => callback(state)),
  select: index => ipcRenderer.send('tabs:select', index),
  ready: () => ipcRenderer.send('tabs:ready')
});
EOF

cat <<'EOF' > tabbar.html
<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'self'">
<title>Tabs</title>
<style>
  :root { --bg: #141414; --fg: #adadad; --fg-active: #ffffff; --hover: #262626; --accent: #7f85f5; --badge: #c4314b; }
  @media (prefers-color-scheme: light) {
    :root { --bg: #ebebeb; --fg: #616161; --fg-active: #242424; --hover: #dcdcdc; --accent: #5b5fc7; }
  }
  html, body { margin: 0; height: 34px; overflow: hidden; background: var(--bg); }
  body { font: 13px system-ui, sans-serif; user-select: none; }
  nav { display: flex; height: 100%; padding: 0 8px; gap: 2px; }
  button {
    display: flex; align-items: center; gap: 6px; height: 100%; padding: 0 14px;
    border: 0; border-bottom: 2px solid transparent; background: none;
    color: var(--fg); font: inherit; cursor: pointer;
  }
  button:hover { background: var(--hover); }
  button[aria-selected="true"] { color: var(--fg-active); border-bottom-color: var(--accent); font-weight: 600; }
  .badge {
    min-width: 16px; padding: 0 5px; border-radius: 8px; box-sizing: border-box;
    background: var(--badge); color: #fff; font-size: 11px; font-weight: 600; line-height: 16px; text-align: center;
  }
</style>
</head>
<body>
<nav id="tabs" role="tablist"></nav>
<script src="tabbar.js"></script>
</body>
</html>
EOF

cat <<'EOF' > tabbar.js
const nav = document.getElementById('tabs');

window.tabs.onState(({ active, tabs }) => {
  nav.replaceChildren(...tabs.map((tab, index) => {
    const button = document.createElement('button');
    button.setAttribute('role', 'tab');
    button.setAttribute('aria-selected', String(index === active));
    button.append(tab.label);
    if (tab.unread > 0) {
      const badge = document.createElement('span');
      badge.className = 'badge';
      badge.textContent = tab.unread > 99 ? '99+' : String(tab.unread);
      button.append(badge);
    }
    button.addEventListener('click', () => window.tabs.select(index));
    return button;
  }));
});

window.tabs.ready();
EOF

# ---------------- window-open.js ----------------

cat <<EOF > window-open.js
const SAME_WINDOW_HOSTS = "${SAME_WINDOW_HOSTS:-}";
EOF
cat <<'EOF' >> window-open.js

// Some sites open another part of themselves in a new tab. Personal Teams, for
// example, opens an organization (teams.microsoft.com) that way. In Electron a
// new tab becomes a second window with no tray or badge handling, so a new
// window to one of SAME_WINDOW_HOSTS loads in the main window instead, as long
// as its host differs from the current page's (switching between parts).
// New windows to the same host (pop-outs) and to other hosts (sign-in pop-ups,
// which talk back to their opener) stay windows.
const hosts = SAME_WINDOW_HOSTS.split(/\s+/).filter(Boolean);

function hostOf(url) {
  try { return new URL(url).host; } catch { return ''; }
}

module.exports = function makeWindowOpenHandler(getCurrentUrl, loadInMainWindow) {
  return ({ url }) => {
    const target = hostOf(url);
    const switchesPart = url.startsWith('https://') && hosts.includes(target)
      && target !== hostOf(getCurrentUrl());
    if (!switchesPart) return { action: 'allow' };
    loadInMainWindow(url);
    return { action: 'deny' };
  };
};
EOF

# ---------------- tray-links.js ----------------

cat <<EOF > tray-links.js
const TRAY_LINKS = "${TRAY_LINKS:-}";
EOF
cat <<'EOF' >> tray-links.js

// Extra tray-menu entries that load a URL in the main window, configured as
// TRAY_LINKS="Label=https://...; Other label=https://...". The window has no
// address bar or back button, so this is the way to reach parts of a site the
// site itself offers no link to (e.g. personal Teams from Teams for
// organizations). Only https URLs are accepted.
function parse(value) {
  return value.split(';').map(entry => {
    const i = entry.indexOf('=');
    return i < 0 ? null : { label: entry.slice(0, i).trim(), url: entry.slice(i + 1).trim() };
  }).filter(link => link && link.label && link.url.startsWith('https://'));
}

module.exports = function trayLinkItems(open) {
  return parse(TRAY_LINKS).map(({ label, url }) => ({ label, click: () => open(url) }));
};
EOF

# ---------------- display-media.js ----------------

cat <<'EOF' > display-media.js
// Screen sharing. Electron has no built-in screen picker: unless the app
// registers a display-media request handler, every
// navigator.mediaDevices.getDisplayMedia() call fails with "NotSupportedError",
// so "Share screen" in Teams, Meet and similar apps does nothing.
//
// On Wayland, desktopCapturer.getSources() opens the desktop's own picker
// (xdg-desktop-portal, PipeWire) and returns only the source the user chose, so
// a single source is used as is. On X11 it returns every screen and window
// without asking, so a small dialog lets the user pick one.
// System audio is not offered: Electron supports loopback audio on Windows only.

function pickSource(sources, dialog, win) {
  if (sources.length <= 1) return Promise.resolve(sources[0]);
  const buttons = sources.map(s => s.name).concat('Cancel');
  const options = {
    type: 'question',
    title: 'Share screen',
    message: 'What do you want to share?',
    buttons,
    cancelId: buttons.length - 1,
    noLink: true
  };
  const shown = win ? dialog.showMessageBox(win, options) : dialog.showMessageBox(options);
  return shown.then(({ response }) => sources[response]);
}

module.exports = function handleDisplayMedia({ session, desktopCapturer, dialog, getWindow }) {
  session.setDisplayMediaRequestHandler((request, callback) => {
    desktopCapturer.getSources({ types: ['screen', 'window'] })
      .then(sources => pickSource(sources, dialog, getWindow()))
      // callback() without an argument denies the request; callback({}) would
      // throw "Video was requested, but no video stream was provided".
      .then(source => source ? callback({ video: source }) : callback())
      .catch(err => {
        console.warn(`Screen sharing failed: ${err.message}`);
        callback();
      });
  });
};
EOF

# ---------------- preload.js ----------------

cat <<EOF > preload.js
const DISABLE_WEBAUTHN = "${DISABLE_WEBAUTHN:-false}";
EOF
cat <<'EOF' >> preload.js
const { contextBridge } = require('electron');

// Security keys (WebAuthn). Electron on Linux has no dialog to ask for a
// security key's PIN, and sign-ins that require it (Microsoft always does)
// make navigator.credentials.get() hang forever: no prompt, no error, and the
// page never offers another sign-in method. With DISABLE_WEBAUTHN the page
// sees no WebAuthn support, and any request it makes anyway is rejected at once
// as if the user had cancelled, so it falls back to OTP, an authenticator app
// or a password. Runs in the page's own world, before its scripts.
function disableWebAuthn() {
  delete window.PublicKeyCredential;
  const credentials = navigator.credentials;
  if (!credentials) return;
  for (const method of ['get', 'create']) {
    const original = credentials[method].bind(credentials);
    credentials[method] = (options) => options && options.publicKey
      ? Promise.reject(new DOMException('Security keys are not supported in this app.', 'NotAllowedError'))
      : original(options);
  }
}

if (DISABLE_WEBAUTHN === 'true') {
  contextBridge.executeInMainWorld({ func: disableWebAuthn });
}
EOF

# ---------------- icon.png ----------------

if [[ -n "$ICON_FILE" && -f "$ICON_FILE" ]]; then
    cp "$ICON_FILE" icon.png
elif [[ -f "$SCRIPT_DIR/default-icon.png" ]]; then
    echo "No custom icon provided or file not found, using default-icon.png"
    cp "$SCRIPT_DIR/default-icon.png" icon.png
else
    echo "Warning: No custom icon provided and default-icon.png not found, creating empty icon.png"
    touch icon.png
fi

# ---------------- .desktop ----------------

APP_DIR="$(pwd)"

MIME_TYPES=""
if [[ -n "$PROTOCOL_HANDLERS" ]]; then
    for protocol in $PROTOCOL_HANDLERS; do
        MIME_TYPES+="x-scheme-handler/$protocol;"
    done
fi

cat <<EOF > "$DESKTOP_FILE"
[Desktop Entry]
Name=$APP_NAME
Exec=$APP_DIR/node_modules/electron/dist/electron $APP_DIR --no-sandbox %u
Terminal=false
Type=Application
Icon=$APP_DIR/icon.png
StartupWMClass=$DESKTOP_BASE
Categories=Network;WebBrowser;
$( [[ -n "$MIME_TYPES" ]] && echo "MimeType=$MIME_TYPES" )
EOF

# The autostart entry is the same, except that it asks for a hidden start when
# START_MINIMIZED is set. It is installed under the same filename.
if [[ "$START_MINIMIZED" == "true" ]]; then
    sed 's| --no-sandbox %u$| --no-sandbox --start-minimized %u|' "$DESKTOP_FILE" > autostart.desktop
else
    cp "$DESKTOP_FILE" autostart.desktop
fi

# ---------------- README ----------------

cat <<EOF > README.md
# $APP_NAME - electron wrapper around $APP_URL

Next steps:

1. Install dependencies:
   npm install

2. Run the app:
   npm start

Optional (Desktop integration for launcher and badges):
To install the desktop shortcut so it appears in your launcher, run:

\`\`\`bash
mkdir -p ~/.local/share/applications/
cp "$DESKTOP_FILE" ~/.local/share/applications/
chmod +x ~/.local/share/applications/"$DESKTOP_FILE"
update-desktop-database ~/.local/share/applications/
\`\`\`

Then you can launch "$APP_NAME" directly from your app menu!

Optional (Autostart on login):

\`\`\`bash
mkdir -p ~/.config/autostart/
cp autostart.desktop ~/.config/autostart/"$DESKTOP_FILE"
\`\`\`

Optional (GNOME tray support, recommended for Ubuntu 24.10 and 25.10):
To ensure the tray icon is visible in the top bar, you may need the AppIndicator extension:
sudo apt install gnome-shell-extension-appindicator libayatana-appindicator3-1

Screen sharing:
Sharing a screen or window (e.g. "Share" in a Teams call) works. On Wayland the desktop's own picker opens (xdg-desktop-portal, needs PipeWire); on X11 a small dialog lists your screens and windows. System audio cannot be shared on Linux.

Security keys (YubiKey etc.):
Electron on Linux cannot ask for a security key's PIN, so sign-ins that need one (e.g. Microsoft) hang with no dialog. With DISABLE_WEBAUTHN="true" the app hides security-key sign-in, and the site offers other methods (OTP, authenticator app, password) instead.

Tray links:
If TRAY_LINKS is set, the tray menu has one entry per link that loads its URL in the app window, e.g. to switch between personal Teams and Teams for organizations.
If TABS is set, the window shows a tab bar with one tab per site. All tabs keep running in the background (notifications, presence); each has its own sign-in. The app badge shows the sum of all tabs' unread counts.
If SAME_WINDOW_HOSTS is set, a new window the site opens to one of these hosts loads in the app window instead, when it leads to a different host than the current page (e.g. personal Teams opening an organization).

App log:
With APP_LOG="true" the app writes ~/.config/$FOLDER_NAME/app.log, so that problems (no window after a start, a lost sign-in, pages that do not load) can be analysed afterwards. It records starts, window state, visited and failed host names, crashes, suspend/resume and removed cookies (name and domain). It never records full URLs, titles, cookie values or page contents, stays on this computer and is trimmed at about 1 MB.

Optional (Deep Linking & Protocol Handlers):
If PROTOCOL_HANDLERS was set, the app registers these protocols with the OS. For full system-wide interception of HTTPS links (like Teams or ClickUp links in Thunderbird), you can configure a smart router script. See the root project README for advanced routing setup.

Config:

* APP_NAME: $APP_NAME
* APP_URL: $APP_URL
* START_ON_LOGIN: ${START_ON_LOGIN:-false}
* START_MINIMIZED: ${START_MINIMIZED:-false}
* INSTALL_AS_DESKTOP_APP: ${INSTALL_AS_DESKTOP_APP:-false}
* PROTOCOL_HANDLERS: ${PROTOCOL_HANDLERS:-none}
* DISABLE_WEBAUTHN: ${DISABLE_WEBAUTHN:-false}
* TRAY_LINKS: ${TRAY_LINKS:-none}
* SAME_WINDOW_HOSTS: ${SAME_WINDOW_HOSTS:-none}
* TABS: ${TABS:-none}
* APP_LOG: ${APP_LOG:-false}
EOF

# Dependencies are installed before the launcher entries so that a failed install
# never leaves behind a shortcut pointing at a binary that does not exist.
if [[ "$INSTALL_DEPENDENCIES_AFTER_CREATION" == "true" ]]; then
    echo "Installing dependencies..."
    npm install

    # electron >= 45 downloads its binary on first use through its node wrapper,
    # but the .desktop entry runs dist/electron directly, so fetch it now.
    node node_modules/electron/install.js

    # The download can fail to unpack while still exiting 0, leaving
    # node_modules/electron without the actual binary.
    if [[ ! -x "node_modules/electron/dist/electron" ]]; then
        ELECTRON_VERSION="$(node -p "require('./node_modules/electron/package.json').version" 2>/dev/null || echo "<version>")"
        echo ""
        echo "Error: electron was installed but its binary is missing:"
        echo "  $APP_DIR/node_modules/electron/dist/electron"
        echo ""
        echo "electron's installer failed to download or unpack its archive."
        echo "Retry the download with:"
        echo "  cd app/$FOLDER_NAME && node node_modules/electron/install.js"
        echo ""
        echo "Or extract the cached archive by hand:"
        echo "  cd app/$FOLDER_NAME/node_modules/electron"
        echo "  unzip -q ~/.cache/electron/*/electron-v$ELECTRON_VERSION-linux-x64.zip -d dist"
        echo "  printf 'electron' > path.txt"
        echo ""
        echo "Launcher entries were not installed. Re-run this script once electron unpacks correctly."
        exit 1
    fi
fi

if [[ "$START_ON_LOGIN" == "true" ]]; then
    mkdir -p ~/.config/autostart/
    cp autostart.desktop ~/.config/autostart/"$DESKTOP_FILE"
    echo "Autostart configured: the app will start automatically on login."
fi

if [[ "$INSTALL_AS_DESKTOP_APP" == "true" ]]; then
    mkdir -p ~/.local/share/applications/
    cp "$DESKTOP_FILE" ~/.local/share/applications/
    update-desktop-database ~/.local/share/applications/
    echo "Desktop shortcut installed: you can now launch '$APP_NAME' from your app menu."
fi

echo "Done!"
cd "$ORIGINAL_PWD"

echo "Now run:"
echo "  cd app/$FOLDER_NAME"
if [[ "$INSTALL_DEPENDENCIES_AFTER_CREATION" != "true" ]]; then
    echo "  npm install"
fi
echo "  npm start"
