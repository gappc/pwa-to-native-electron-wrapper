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
const { app, BrowserWindow, Tray, Menu, session } = require('electron');
const path = require('path');
const persistSessionCookies = require('./persist-session-cookies');

const APP_NAME = "$APP_NAME";
const APP_URL = "$APP_URL";
const START_MINIMIZED = "${START_MINIMIZED:-false}";
const PROTOCOL_HANDLERS = "${PROTOCOL_HANDLERS:-}";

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

     mainWindow.loadURL(url);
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
    webPreferences: {
      preload: path.join(__dirname, 'preload.js')
    }
  });

  mainWindow.setMenu(null);
  
  const startUrl = getUrlFromArgs(process.argv) || APP_URL;
  mainWindow.loadURL(startUrl);

  mainWindow.on('page-title-updated', (event, title) => {
    const match = title.match(/^\((\d+)\)/);
    if (match) {
      const unreadCount = parseInt(match[1], 10);
      if (tray) tray.setToolTip(\`${APP_NAME} (\${unreadCount} unread)\`);
      if (app.setBadgeCount) app.setBadgeCount(unreadCount);
    } else {
      if (tray) tray.setToolTip(APP_NAME);
      if (app.setBadgeCount) app.setBadgeCount(0);
    }
  });

  mainWindow.once('ready-to-show', () => {
    if (START_MINIMIZED !== "true") {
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

if (!gotLock) {
  app.quit();
} else {
  app.on('second-instance', (event, commandLine) => {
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
    persistSessionCookies(session.defaultSession.cookies);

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

# ---------------- preload.js ----------------

cat <<'EOF' > preload.js
// Empty preload (safe bridge placeholder)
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
cp "$DESKTOP_FILE" ~/.config/autostart/
\`\`\`

Optional (GNOME tray support, recommended for Ubuntu 24.10 and 25.10):
To ensure the tray icon is visible in the top bar, you may need the AppIndicator extension:
sudo apt install gnome-shell-extension-appindicator libayatana-appindicator3-1

Optional (Deep Linking & Protocol Handlers):
If PROTOCOL_HANDLERS was set, the app registers these protocols with the OS. For full system-wide interception of HTTPS links (like Teams or ClickUp links in Thunderbird), you can configure a smart router script. See the root project README for advanced routing setup.

Config:

* APP_NAME: $APP_NAME
* APP_URL: $APP_URL
* START_ON_LOGIN: ${START_ON_LOGIN:-false}
* START_MINIMIZED: ${START_MINIMIZED:-false}
* INSTALL_AS_DESKTOP_APP: ${INSTALL_AS_DESKTOP_APP:-false}
* PROTOCOL_HANDLERS: ${PROTOCOL_HANDLERS:-none}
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
    cp "$DESKTOP_FILE" ~/.config/autostart/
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
