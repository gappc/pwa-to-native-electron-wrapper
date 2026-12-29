#!/usr/bin/env bash
#
# Tests for create-electron-pwa.sh.
#
#   ./test/test-create-electron-pwa.sh
#
# Each case runs the generator against a throwaway working directory and an
# isolated HOME, so the repo's app/ folder and the real desktop-entry and
# autostart directories are never touched. npm is stubbed out, so nothing is
# downloaded and the ~180MB electron binary is never fetched.
#
# To check that these tests still catch the bugs they were written for, run
# them against an older revision of the generator:
#
#   git show <rev>:create-electron-pwa.sh > /tmp/old.sh
#   GEN=/tmp/old.sh ./test/test-create-electron-pwa.sh

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GEN="${GEN:-$SCRIPT_DIR/../create-electron-pwa.sh}"
BASE="$(mktemp -d)"
PASS=0
FAIL=0

check() { # check <description> <exit-status>
    if [[ "$2" == "0" ]]; then echo "  PASS: $1"; PASS=$((PASS+1))
    else echo "  FAIL: $1"; FAIL=$((FAIL+1)); fi
}

make_stub_npm() { # make_stub_npm <bin-dir> <broken|healthy>
    mkdir -p "$1"
    cat > "$1/npm" <<STUB
#!/usr/bin/env bash
# Stub npm: fabricates an electron install without downloading anything.
# Like electron >= 45, npm itself only installs the package; the binary is
# fetched by node_modules/electron/install.js, which the generator must run.
# "broken" reproduces an install.js that exits 0 without unpacking the binary.
mkdir -p node_modules/electron/dist/locales
echo '{"name":"electron","version":"45.2.2"}' > node_modules/electron/package.json
if [[ "$2" == "healthy" ]]; then
    cat > node_modules/electron/install.js <<'JS'
const fs = require('fs'), path = require('path');
const bin = path.join(__dirname, 'dist', 'electron');
fs.writeFileSync(bin, 'fake-binary'); fs.chmodSync(bin, 0o755);
JS
else
    echo '' > node_modules/electron/install.js
fi
exit 0
STUB
    chmod +x "$1/npm"
}

# ---------------------------------------------------------------
echo "TEST 1: START_MINIMIZED=\"true\" reaches the generated main.js"
# ---------------------------------------------------------------
T1="$BASE/t1"; mkdir -p "$T1"; cd "$T1"
cat > test.config <<'CFG'
APP_NAME="Test App"
APP_URL="https://example.com/"
FOLDER_NAME="test-app"
START_MINIMIZED="true"
CFG
HOME="$T1/home" bash "$GEN" test.config >/dev/null 2>&1
LINE=$(grep 'const START_MINIMIZED' app/test-app/main.js)
echo "  generated: $LINE"
[[ "$LINE" == 'const START_MINIMIZED = "true";' ]]; check "value is the literal string \"true\"" $?

# ---------------------------------------------------------------
echo "TEST 2: START_MINIMIZED unset defaults to \"false\""
# ---------------------------------------------------------------
T2="$BASE/t2"; mkdir -p "$T2"; cd "$T2"
cat > test.config <<'CFG'
APP_NAME="Test App"
APP_URL="https://example.com/"
FOLDER_NAME="test-app"
CFG
HOME="$T2/home" bash "$GEN" test.config >/dev/null 2>&1
LINE=$(grep 'const START_MINIMIZED' app/test-app/main.js)
echo "  generated: $LINE"
[[ "$LINE" == 'const START_MINIMIZED = "false";' ]]; check "value defaults to the literal string \"false\"" $?

# ---------------------------------------------------------------
echo "TEST 3: broken electron install is detected and aborts before launcher install"
# ---------------------------------------------------------------
T3="$BASE/t3"; mkdir -p "$T3"; cd "$T3"
make_stub_npm "$T3/bin" broken
cat > test.config <<'CFG'
APP_NAME="Test App"
APP_URL="https://example.com/"
FOLDER_NAME="test-app"
START_ON_LOGIN="true"
INSTALL_AS_DESKTOP_APP="true"
INSTALL_DEPENDENCIES_AFTER_CREATION="true"
CFG
OUT=$(HOME="$T3/home" PATH="$T3/bin:$PATH" bash "$GEN" test.config 2>&1); RC=$?
[[ "$RC" != "0" ]]; check "exits non-zero (got $RC)" $?
grep -q "binary is missing" <<<"$OUT"; check "reports the missing binary" $?
grep -q "electron-v45.2.2-linux-x64.zip" <<<"$OUT"; check "names the real cached archive version" $?
! grep -q "Done!" <<<"$OUT"; check "does NOT print 'Done!'" $?
[[ ! -f "$T3/home/.local/share/applications/Test_App.desktop" ]]; check "no desktop shortcut installed" $?
[[ ! -f "$T3/home/.config/autostart/Test_App.desktop" ]]; check "no autostart entry installed" $?

# ---------------------------------------------------------------
echo "TEST 4: healthy install still completes and installs launcher entries"
# ---------------------------------------------------------------
T4="$BASE/t4"; mkdir -p "$T4"; cd "$T4"
make_stub_npm "$T4/bin" healthy
cat > test.config <<'CFG'
APP_NAME="Test App"
APP_URL="https://example.com/"
FOLDER_NAME="test-app"
START_ON_LOGIN="true"
INSTALL_AS_DESKTOP_APP="true"
INSTALL_DEPENDENCIES_AFTER_CREATION="true"
CFG
OUT=$(HOME="$T4/home" PATH="$T4/bin:$PATH" bash "$GEN" test.config 2>&1); RC=$?
[[ "$RC" == "0" ]]; check "exits zero (got $RC)" $?
grep -q "Done!" <<<"$OUT"; check "prints 'Done!'" $?
[[ -f "$T4/home/.local/share/applications/Test_App.desktop" ]]; check "desktop shortcut installed" $?
[[ -f "$T4/home/.config/autostart/Test_App.desktop" ]]; check "autostart entry installed" $?

# ---------------------------------------------------------------
echo "TEST 4b: the electron binary is fetched explicitly after npm install"
# ---------------------------------------------------------------
# electron >= 45 no longer downloads its binary in a postinstall script but on
# first use via its node wrapper. The .desktop file runs dist/electron directly,
# so without an explicit download step the launcher would point at nothing.
[[ -x "$T4/app/test-app/node_modules/electron/dist/electron" ]]
check "dist/electron exists after generation" $?

# ---------------------------------------------------------------
echo "TEST 5: generated package.json uses the current electron major"
# ---------------------------------------------------------------
T5="$BASE/t5"; mkdir -p "$T5"; cd "$T5"
cat > test.config <<'CFG'
APP_NAME="Test App"
APP_URL="https://example.com/"
FOLDER_NAME="test-app"
CFG
HOME="$T5/home" bash "$GEN" test.config >/dev/null 2>&1
PKG="app/test-app/package.json"
node -e "process.exit(require('./$PKG').dependencies.electron === '^45.0.0' ? 0 : 1)" 2>/dev/null
check "electron dependency is ^45.0.0" $?

# ---------------------------------------------------------------
echo "TEST 6: app identity matches the installed .desktop file (Unity launcher badges)"
# ---------------------------------------------------------------
# Electron broadcasts "application://<desktopName>" for badge updates. If that
# names a .desktop file that is not installed, setBadgeCount() still returns
# true and no badge ever appears, so assert the names agree. Both sides are read
# back from the generated output rather than hardcoded, to catch drift.
T6="$BASE/t6"; mkdir -p "$T6"; cd "$T6"
cat > test.config <<'CFG'
APP_NAME="Test App"
APP_URL="https://example.com/"
FOLDER_NAME="test-app"
CFG
HOME="$T6/home" bash "$GEN" test.config >/dev/null 2>&1

DESKTOP_PATH=$(find app/test-app -maxdepth 1 -name '*.desktop' ! -name autostart.desktop | head -1)
DESKTOP_NAME=$(basename "$DESKTOP_PATH" 2>/dev/null)
DECLARED=$(grep -oP '(?<=app\.setDesktopName\(")[^"]+' app/test-app/main.js)
WMCLASS=$(grep -oP '(?<=^StartupWMClass=).*' "$DESKTOP_PATH" 2>/dev/null)
echo "  .desktop=$DESKTOP_NAME  setDesktopName=$DECLARED  StartupWMClass=$WMCLASS"

[[ -n "$DESKTOP_NAME" ]]; check "a .desktop file was generated" $?
[[ -n "$DECLARED" ]]; check "main.js calls app.setDesktopName()" $?
[[ "$DECLARED" == "$DESKTOP_NAME" ]]; check "setDesktopName matches the .desktop filename" $?
[[ "$WMCLASS" == "${DESKTOP_NAME%.desktop}" ]]; check "StartupWMClass matches the .desktop basename" $?
# setDesktopName must precede app.whenReady(), or Electron ignores it.
node -e "
const s=require('fs').readFileSync('app/test-app/main.js','utf8');
process.exit(s.indexOf('setDesktopName') < s.indexOf('whenReady') ? 0 : 1)
" 2>/dev/null
check "setDesktopName is called before whenReady()" $?

# ---------------------------------------------------------------
echo "TEST 7: session cookies are made persistent (logins survive a reboot)"
# ---------------------------------------------------------------
# Electron never writes session cookies (no expiry) to disk. Teams' MSAL keeps
# the key that encrypts its saved tokens in such a cookie, so every restart left
# the tokens unreadable and forced a new sign-in. The generated module is run
# in plain node against a fake cookie store, so electron is not needed.
T7="$BASE/t7"; mkdir -p "$T7"; cd "$T7"
cat > test.config <<'CFG'
APP_NAME="Test App"
APP_URL="https://example.com/"
FOLDER_NAME="test-app"
CFG
HOME="$T7/home" bash "$GEN" test.config >/dev/null 2>&1
MOD="$T7/app/test-app/persist-session-cookies.js"

[[ -f "$MOD" ]]; check "persist-session-cookies.js is generated" $?
grep -q "require('./persist-session-cookies')" app/test-app/main.js
check "main.js loads persist-session-cookies.js" $?

OUT=$(node - "$MOD" <<'JS' 2>&1
const EventEmitter = require('events');
const persist = require(process.argv[2]);
const store = new EventEmitter();
const calls = [];
store.set = async (d) => { calls.push(d); };
store.flushStore = async () => {};
store.get = async () => [];
persist(store);
const now = Date.now() / 1000;
const emit = (c, removed = false) => store.emit('changed', {}, c, 'explicit', removed);
// 1. host-only session cookie, like msal.cache.encryption
emit({ name: 'msal.cache.encryption', value: 'k', domain: 'teams.cloud.microsoft', hostOnly: true,
       path: '/', secure: true, httpOnly: false, session: true, sameSite: 'lax' });
// 2. domain session cookie
emit({ name: 'd', value: 'v', domain: '.microsoftonline.com', hostOnly: false,
       path: '/x', secure: true, httpOnly: true, session: true, sameSite: 'no_restriction' });
// 3. already persistent -> untouched
emit({ name: 'p', value: 'v', domain: 'a.com', hostOnly: true, path: '/', secure: true,
       session: false, expirationDate: now + 60 });
// 4. removal of a session cookie -> untouched (logout must still work)
emit({ name: 'gone', value: '', domain: 'a.com', hostOnly: true, path: '/', secure: true, session: true }, true);
setTimeout(() => {
  const ok = [];
  ok.push(calls.length === 2);
  const [a, b] = calls;
  ok.push(a && a.url === 'https://teams.cloud.microsoft/' && a.domain === undefined && a.name === 'msal.cache.encryption'
          && a.value === 'k' && a.sameSite === 'lax' && a.expirationDate > now + 86400 * 300);
  ok.push(b && b.url === 'https://microsoftonline.com/x' && b.domain === '.microsoftonline.com'
          && b.httpOnly === true && b.path === '/x' && b.expirationDate > now + 86400 * 300);
  console.log(JSON.stringify(calls));
  process.exit(ok.every(Boolean) ? 0 : 1);
}, 50);
JS
); RC=$?
echo "  set() calls: $OUT" | cut -c1-300
[[ "$RC" == "0" ]]; check "session cookies are re-set with a long expiry; persistent and removed ones are left alone" $?

# ---------------------------------------------------------------
echo "TEST 8: the app shuts down cleanly on logout / power-off"
# ---------------------------------------------------------------
# On logout systemd sends SIGTERM to every process of the app at once. Two
# things made that end in a crash (and possibly lost data) every time:
#  - the close handler hid the window instead of closing it, which cancelled
#    the quit Electron starts on SIGTERM, so the main process ignored it;
#  - the GPU helper process died with everything else, Chromium failed to
#    relaunch it and aborted ("GPU process isn't usable. Goodbye.").
T8="$BASE/t8"; mkdir -p "$T8"; cd "$T8"
cat > test.config <<'CFG'
APP_NAME="Test App"
APP_URL="https://example.com/"
FOLDER_NAME="test-app"
CFG
HOME="$T8/home" bash "$GEN" test.config >/dev/null 2>&1
node - app/test-app/main.js <<'JS'
const s = require('fs').readFileSync(process.argv[2], 'utf8');
const m = s.match(/app\.on\('before-quit',[^]*?\n\}\);/);
process.exit(m && /app\.isQuiting\s*=\s*true/.test(m[0]) ? 0 : 1);
JS
check "before-quit marks the app as quitting, so the hide-on-close handler lets the quit through" $?
node -e "
const s=require('fs').readFileSync('app/test-app/main.js','utf8');
const i=s.indexOf(\"appendSwitch('disable-gpu-process-crash-limit')\");
process.exit(i >= 0 && i < s.indexOf('whenReady') ? 0 : 1)
" 2>/dev/null
check "disable-gpu-process-crash-limit is set before whenReady()" $?

# ---------------------------------------------------------------
echo "TEST 9: the user agent names the Chromium version electron really ships"
# ---------------------------------------------------------------
# A hardcoded, years-old Chrome version makes sites treat the app as an
# outdated browser.
! grep -q 'Chrome/120' app/test-app/main.js; check "no hardcoded Chrome/120" $?
grep -q 'process.versions.chrome' app/test-app/main.js; check "user agent is built from process.versions.chrome" $?

# ---------------------------------------------------------------
echo "TEST 10: screen sharing (getDisplayMedia) is handled"
# ---------------------------------------------------------------
# Without a display-media request handler Electron rejects every
# navigator.mediaDevices.getDisplayMedia() call with "NotSupportedError", so
# "Share screen" in Teams did nothing. A denial must call callback() with no
# argument: Electron throws on callback({}) when video was requested. The generated module is run in plain node
# against a fake session, desktopCapturer and dialog, so electron is not needed.
MOD="$PWD/app/test-app/display-media.js"
[[ -f "$MOD" ]]; check "display-media.js is generated" $?
grep -q "require('./display-media')" app/test-app/main.js
check "main.js loads display-media.js" $?

OUT=$(node - "$MOD" <<'JS' 2>&1
const setup = require(process.argv[2]);
async function run(sources, pick) {
  let handler, dialogButtons = null;
  const session = { setDisplayMediaRequestHandler: (h) => { handler = h; } };
  const desktopCapturer = { getSources: async () => sources };
  const dialog = { showMessageBox: async (win, o) => { dialogButtons = o.buttons; return { response: pick(o.buttons) }; } };
  setup({ session, desktopCapturer, dialog, getWindow: () => ({}) });
  const result = await new Promise(resolve => handler({ frame: {} }, resolve));
  return { result, dialogButtons };
}
(async () => {
  const s1 = { id: 'screen:1', name: 'Entire screen' };
  const w1 = { id: 'window:2', name: 'Editor' };
  const ok = [];
  // Wayland: the portal already asked the user; its one source is used as is.
  let r = await run([s1], () => 0);
  ok.push(r.result.video === s1 && r.dialogButtons === null);
  // Portal cancelled: no source, request is denied.
  r = await run([], () => 0);
  ok.push(r.result === undefined);
  // X11: several sources, the user picks the second one.
  r = await run([s1, w1], () => 1);
  ok.push(r.result.video === w1 && r.dialogButtons.includes('Editor'));
  // X11: the user cancels the picker.
  r = await run([s1, w1], (b) => b.length - 1);
  ok.push(r.result === undefined);
  // getSources fails: denied, no throw.
  const failing = await new Promise(resolve => {
    setup({ session: { setDisplayMediaRequestHandler: (h) => h({}, resolve) },
            desktopCapturer: { getSources: async () => { throw new Error('x'); } },
            dialog: {}, getWindow: () => null });
  });
  ok.push(failing === undefined);
  console.log(JSON.stringify(ok));
  process.exit(ok.every(Boolean) ? 0 : 1);
})();
JS
); RC=$?
echo "  cases: $OUT" | cut -c1-300
[[ "$RC" == "0" ]]; check "a single (portal) source is used directly, several open a picker, cancel and errors deny" $?

# ---------------------------------------------------------------
echo "TEST 11: DISABLE_WEBAUTHN makes security-key requests fail fast"
# ---------------------------------------------------------------
# Electron on Linux cannot ask for a security key's PIN. Microsoft sign-in
# requires it, so navigator.credentials.get() hung forever with no dialog and
# no way to pick another sign-in method. With DISABLE_WEBAUTHN="true" the
# preload hides PublicKeyCredential and rejects publicKey requests at once.
# The preload is run in a vm context with a fake electron, so the function
# handed to executeInMainWorld is also checked to survive serialization.
run_preload() { # run_preload <preload.js>
node - "$1" <<'JS'
const fs = require('fs'), vm = require('vm'), Module = require('module');
let mainWorldCalls = 0;
const ctx = vm.createContext({ DOMException, Promise, Object, console });
ctx.window = ctx;
ctx.PublicKeyCredential = function PublicKeyCredential() {};
const seen = [];
ctx.navigator = { credentials: {
  get: (o) => { seen.push('get'); return Promise.resolve('pw-cred'); },
  create: (o) => { seen.push('create'); return Promise.resolve('pw-cred'); } } };
const electron = { contextBridge: { executeInMainWorld: ({ func, args = [] }) => {
  mainWorldCalls++;
  vm.runInContext('(' + func.toString() + ')', ctx)(...args);   // serialized like Electron does
} } };
const origLoad = Module._load;
Module._load = (req, ...rest) => req === 'electron' ? electron : origLoad(req, ...rest);
require(process.argv[2]);
(async () => {
  const r = {};
  r.mainWorldCalls = mainWorldCalls;
  r.pkc = vm.runInContext('typeof window.PublicKeyCredential', ctx);
  const settle = p => p.then(v => 'ok:' + v, e => 'err:' + e.name);
  r.getPk = await settle(ctx.navigator.credentials.get({ publicKey: {} }));
  r.createPk = await settle(ctx.navigator.credentials.create({ publicKey: {} }));
  r.getPw = await settle(ctx.navigator.credentials.get({ password: true }));
  r.seen = seen.join(',');
  console.log(JSON.stringify(r));
})();
JS
}
for V in true unset; do
  T11="$BASE/t11-$V"; mkdir -p "$T11"; cd "$T11"
  { echo 'APP_NAME="Test App"'; echo 'APP_URL="https://example.com/"'; echo 'FOLDER_NAME="test-app"'
    [[ "$V" == "true" ]] && echo 'DISABLE_WEBAUTHN="true"'; } > test.config
  HOME="$T11/home" bash "$GEN" test.config >/dev/null 2>&1
  OUT=$(run_preload "$T11/app/test-app/preload.js" 2>&1)
  echo "  DISABLE_WEBAUTHN=$V: $OUT" | cut -c1-300
  if [[ "$V" == "true" ]]; then
    [[ "$OUT" == '{"mainWorldCalls":1,"pkc":"undefined","getPk":"err:NotAllowedError","createPk":"err:NotAllowedError","getPw":"ok:pw-cred","seen":"get"}' ]]
    check "PublicKeyCredential is hidden, publicKey get/create reject with NotAllowedError, other credentials pass through" $?
  else
    [[ "$OUT" == '{"mainWorldCalls":0,"pkc":"function","getPk":"ok:pw-cred","createPk":"ok:pw-cred","getPw":"ok:pw-cred","seen":"get,create,get"}' ]]
    check "without DISABLE_WEBAUTHN the page's WebAuthn is left alone" $?
  fi
done

# ---------------------------------------------------------------
echo "TEST 12: START_MINIMIZED hides the window only when started by autostart"
# ---------------------------------------------------------------
# The autostart entry and the app-menu entry used the same Exec line, so with
# START_MINIMIZED="true" a start from the app menu also stayed hidden in the
# tray. Only the autostart entry may pass --start-minimized.
T12="$BASE/t12"; mkdir -p "$T12"; cd "$T12"
make_stub_npm "$T12/bin" healthy
cat > test.config <<'CFG'
APP_NAME="Test App"
APP_URL="https://example.com/"
FOLDER_NAME="test-app"
START_ON_LOGIN="true"
START_MINIMIZED="true"
INSTALL_AS_DESKTOP_APP="true"
INSTALL_DEPENDENCIES_AFTER_CREATION="true"
CFG
HOME="$T12/home" PATH="$T12/bin:$PATH" bash "$GEN" test.config >/dev/null 2>&1
AUTO_EXEC=$(grep '^Exec=' "$T12/home/.config/autostart/Test_App.desktop" 2>/dev/null)
MENU_EXEC=$(grep '^Exec=' "$T12/home/.local/share/applications/Test_App.desktop" 2>/dev/null)
echo "  autostart: ${AUTO_EXEC##*/}"
echo "  app menu:  ${MENU_EXEC##*/}"
[[ "$AUTO_EXEC" == *" --start-minimized "* ]]; check "autostart entry passes --start-minimized" $?
[[ -n "$MENU_EXEC" && "$MENU_EXEC" != *"--start-minimized"* ]]; check "app-menu entry does not" $?
# The window is shown unless START_MINIMIZED is set AND the flag was passed.
node - app/test-app/main.js <<'JS'
const s = require('fs').readFileSync(process.argv[2], 'utf8');
const m = s.match(/once\('ready-to-show',[^]*?\n  \}\);/);
process.exit(m && m[0].includes("process.argv.includes('--start-minimized')") ? 0 : 1);
JS
check "main.js only stays hidden when started with --start-minimized" $?

# Without START_MINIMIZED the autostart entry is the plain one.
T12b="$BASE/t12b"; mkdir -p "$T12b"; cd "$T12b"
make_stub_npm "$T12b/bin" healthy
grep -v START_MINIMIZED "$T12/test.config" > test.config
HOME="$T12b/home" PATH="$T12b/bin:$PATH" bash "$GEN" test.config >/dev/null 2>&1
! grep -q -- '--start-minimized' "$T12b/home/.config/autostart/Test_App.desktop" 2>/dev/null \
  && [[ -f "$T12b/home/.config/autostart/Test_App.desktop" ]]
check "without START_MINIMIZED autostart does not pass the flag" $?

# ---------------------------------------------------------------
echo "TEST 13: TRAY_LINKS adds tray entries that load a URL in the main window"
# ---------------------------------------------------------------
# Teams for organizations offers no way back to personal Teams, and the window
# has no address bar or back button. Tray entries make both directions work.
T13="$BASE/t13"; mkdir -p "$T13"; cd "$T13"
cat > test.config <<'CFG'
APP_NAME="Test App"
APP_URL="https://example.com/"
FOLDER_NAME="test-app"
TRAY_LINKS="Personal=https://teams.live.com/v2/; Organizations = https://teams.cloud.microsoft/ ;Bad=http://insecure.example/;=https://nolabel.example/"
CFG
HOME="$T13/home" bash "$GEN" test.config >/dev/null 2>&1
grep -q "require('./tray-links')" app/test-app/main.js; check "main.js loads tray-links.js" $?
OUT=$(node - "$T13/app/test-app/tray-links.js" <<'JS' 2>&1
const trayLinkItems = require(process.argv[2]);
const opened = [];
const items = trayLinkItems(url => opened.push(url));
items.forEach(i => i.click());
console.log(JSON.stringify({ labels: items.map(i => i.label), opened }));
JS
)
echo "  $OUT"
[[ "$OUT" == '{"labels":["Personal","Organizations"],"opened":["https://teams.live.com/v2/","https://teams.cloud.microsoft/"]}' ]]
check "entries are parsed and trimmed; non-https and unlabelled ones are dropped" $?

T13b="$BASE/t13b"; mkdir -p "$T13b"; cd "$T13b"
printf 'APP_NAME="Test App"\nAPP_URL="https://example.com/"\nFOLDER_NAME="test-app"\n' > test.config
HOME="$T13b/home" bash "$GEN" test.config >/dev/null 2>&1
OUT=$(node -e "console.log(require('$T13b/app/test-app/tray-links.js')(() => {}).length)" 2>&1)
[[ "$OUT" == "0" ]]; check "without TRAY_LINKS there are no extra entries (got $OUT)" $?

# ---------------------------------------------------------------
echo "TEST 14: SAME_WINDOW_HOSTS loads cross-host new windows in the main window"
# ---------------------------------------------------------------
# Personal Teams opens an organization (teams.microsoft.com) in a new tab. In
# Electron that became a second window with no tray or badge handling.
# Same-host pop-ups and sign-in pop-ups must stay real windows.
T14="$BASE/t14"; mkdir -p "$T14"; cd "$T14"
cat > test.config <<'CFG'
APP_NAME="Test App"
APP_URL="https://example.com/"
FOLDER_NAME="test-app"
SAME_WINDOW_HOSTS="teams.live.com  teams.microsoft.com teams.cloud.microsoft"
CFG
HOME="$T14/home" bash "$GEN" test.config >/dev/null 2>&1
grep -q "require('./window-open')" app/test-app/main.js; check "main.js loads window-open.js" $?
grep -q "setWindowOpenHandler" app/test-app/main.js; check "main.js registers a window-open handler" $?
OUT=$(node - "$T14/app/test-app/window-open.js" <<'JS' 2>&1
const makeHandler = require(process.argv[2]);
let current = 'https://teams.live.com/v2/';
const loaded = [];
const handler = makeHandler(() => current, url => loaded.push(url));
const r = {};
r.switchToOrg = handler({ url: 'https://teams.microsoft.com/?tenantId=x' }).action;
current = 'https://teams.cloud.microsoft/v2/';
r.backToPersonal = handler({ url: 'https://teams.live.com/v2/' }).action;
r.sameHostPopout = handler({ url: 'https://teams.cloud.microsoft/popout' }).action;
r.loginPopup = handler({ url: 'https://login.microsoftonline.com/x' }).action;
r.notHttps = handler({ url: 'http://teams.microsoft.com/' }).action;
r.loaded = loaded;
console.log(JSON.stringify(r));
JS
)
echo "  $OUT"
[[ "$OUT" == '{"switchToOrg":"deny","backToPersonal":"deny","sameHostPopout":"allow","loginPopup":"allow","notHttps":"allow","loaded":["https://teams.microsoft.com/?tenantId=x","https://teams.live.com/v2/"]}' ]]
check "cross-host switches load in the main window; same-host, sign-in and non-https pop-ups stay windows" $?

T14b="$BASE/t14b"; mkdir -p "$T14b"; cd "$T14b"
printf 'APP_NAME="Test App"\nAPP_URL="https://example.com/"\nFOLDER_NAME="test-app"\n' > test.config
HOME="$T14b/home" bash "$GEN" test.config >/dev/null 2>&1
OUT=$(node -e "
const h = require('$T14b/app/test-app/window-open.js')(() => 'https://example.com/', () => { throw 1; });
console.log(h({ url: 'https://other.example/' }).action)" 2>&1)
[[ "$OUT" == "allow" ]]; check "without SAME_WINDOW_HOSTS every pop-up stays a window (got $OUT)" $?

# ---------------------------------------------------------------
echo "TEST 15: TABS runs several sites side by side in one window"
# ---------------------------------------------------------------
# Personal Teams and Teams for organizations cannot be open at once in one
# page. TABS gives each its own view (and session), with a tab bar on top.
T15="$BASE/t15"; mkdir -p "$T15"; cd "$T15"
cat > test.config <<'CFG'
APP_NAME="Test App"
APP_URL="https://example.com/"
FOLDER_NAME="test-app"
TABS="Organizations=https://teams.cloud.microsoft/  teams.microsoft.com ; Personal=https://teams.live.com/v2/;Broken=notaurl;=https://nolabel.example/"
CFG
HOME="$T15/home" bash "$GEN" test.config >/dev/null 2>&1
for f in tabs.js tabbar.html tabbar.js tabbar-preload.js; do
  [[ -f "app/test-app/$f" ]]; check "$f is generated" $?
done
grep -q "require('./tabs')" app/test-app/main.js; check "main.js loads tabs.js" $?
# mainWindow and tray were implicit globals. With tabs, the unread count is
# shown before the tray exists, and reading an undeclared tray threw a
# ReferenceError that aborted the window setup.
grep -q '^let mainWindow = null;' app/test-app/main.js && grep -q '^let tray = null;' app/test-app/main.js
check "main.js declares mainWindow and tray" $?
OUT=$(node - "$T15/app/test-app/tabs.js" <<'JS' 2>&1
const t = require(process.argv[2]);
const tabs = t.configuredTabs();
const r = {};
r.tabs = tabs.map(x => [x.label, x.url, x.hosts.join(' '), x.partition]);
r.org = t.tabIndexForUrl(tabs, 'https://teams.microsoft.com/?tenantId=x');
r.org2 = t.tabIndexForUrl(tabs, 'https://teams.cloud.microsoft/v2/');
r.personal = t.tabIndexForUrl(tabs, 'https://teams.live.com/v2/');
r.login = t.tabIndexForUrl(tabs, 'https://login.microsoftonline.com/x');
r.httpDowngrade = t.tabIndexForUrl(tabs, 'http://teams.live.com/');
r.garbage = t.tabIndexForUrl(tabs, 'not a url');
r.unread = [t.unreadFromTitle('(12) Chat | Microsoft Teams'), t.unreadFromTitle('Chat | Microsoft Teams'), t.unreadFromTitle('')];
console.log(JSON.stringify(r));
JS
)
echo "  $OUT" | cut -c1-400
[[ "$OUT" == '{"tabs":[["Organizations","https://teams.cloud.microsoft/","teams.cloud.microsoft teams.microsoft.com",null],["Personal","https://teams.live.com/v2/","teams.live.com","persist:tab-personal"]],"org":0,"org2":0,"personal":1,"login":-1,"httpDowngrade":-1,"garbage":-1,"unread":[12,0,0]}' ]]
check "tabs are parsed (bad entries dropped), the first keeps the default session, URLs map to their tab" $?

T15b="$BASE/t15b"; mkdir -p "$T15b"; cd "$T15b"
printf 'APP_NAME="Test App"\nAPP_URL="https://example.com/"\nFOLDER_NAME="test-app"\n' > test.config
HOME="$T15b/home" bash "$GEN" test.config >/dev/null 2>&1
OUT=$(node -e "console.log(require('$T15b/app/test-app/tabs.js').configuredTabs().length)" 2>&1)
[[ "$OUT" == "0" ]]; check "without TABS the app keeps its single page (got $OUT)" $?

# ---------------------------------------------------------------
echo "TEST 16: APP_LOG records starts and problems, but nothing private"
# ---------------------------------------------------------------
T16="$BASE/t16"; mkdir -p "$T16/data" "$T16/off"; cd "$T16"
cat > test.config <<'CFG'
APP_NAME="Test App"
APP_URL="https://example.com/"
FOLDER_NAME="test-app"
APP_LOG="true"
CFG
HOME="$T16/home" bash "$GEN" test.config >/dev/null 2>&1
node --check app/test-app/main.js 2>/dev/null; check "main.js is valid JavaScript" $?
for call in begin watch watchCookies secondInstance; do
  grep -q "appLog.$call(" app/test-app/main.js; check "main.js calls appLog.$call" $?
done
cat > probe.js <<'JS'
const { EventEmitter } = require('events');
const log = require(process.argv[2]);
const win = new EventEmitter();
let visible = false;
Object.assign(win, { isDestroyed: () => false, isVisible: () => visible, isFocused: () => false, isMinimized: () => false });
const app = Object.assign(new EventEmitter(), { getPath: () => process.argv[3], whenReady: () => new Promise(() => {}) });
const page = Object.assign(new EventEmitter(), { id: 7 }), cookies = new EventEmitter();
log.begin(app, true);
log.watchCookies(cookies);
app.emit('web-contents-created', {}, page);
page.emit('did-navigate', {}, 'https://login.example/authorize?code=TOPSECRET', 200);
for (let i = 0; i < 5; i++) page.emit('did-fail-load', {}, -106, 'ERR_INTERNET_DISCONNECTED', 'https://login.example/x?code=TOPSECRET', false);
page.emit('did-fail-load', {}, -3, 'ERR_ABORTED', 'https://aborted.example/', true);
page.emit('render-process-gone', {}, { reason: 'crashed', exitCode: 5 });
cookies.emit('changed', {}, { name: 'auth', domain: '.login.example', value: 'TOPSECRET' }, 'expired', true);
cookies.emit('changed', {}, { name: 'replaced', domain: '.login.example', value: 'TOPSECRET' }, 'overwrite', true);
log.watch(win);
log.secondInstance(win);
visible = true;
win.emit('show');
log.begin(app, false);
const now = Date.now;
Date.now = () => now() + 60000; // long after the start: no longer recorded
win.emit('hide');
process.exit(0);
JS
node probe.js "$T16/app/test-app/app-log.js" "$T16/data" https://secret.example/ --start-minimized
LOG="$(cat data/app.log 2>/dev/null)"
grep -q 'start: first instance, start-minimized=true' <<<"$LOG"; check "the first start is recorded" $?
grep -q 'second start received: visible=false' <<<"$LOG"; check "a second start records the window state" $?
grep -q 'window show: visible=true' <<<"$LOG"; check "window events after a start are recorded" $?
grep -q 'already running, handing over' <<<"$LOG"; check "the handed-over start is recorded" $?
[[ -n "$LOG" && "$LOG" != *"window hide"* ]]; check "window events long after a start are not" $?
grep -q 'page 7 opened login.example status=200$' <<<"$LOG"; check "a visited page is recorded by host" $?
[[ "$(grep -c 'failed to load login.example: ERR_INTERNET_DISCONNECTED main-frame=false' <<<"$LOG")" == 1 ]]; check "repeated load failures are recorded once" $?
[[ -n "$LOG" && "$LOG" != *aborted.example* ]]; check "aborted loads are not recorded" $?
grep -q 'page 7 process gone: crashed' <<<"$LOG"; check "a crashed page is recorded" $?
grep -q 'cookie removed: auth .login.example (expired)' <<<"$LOG"; check "a lost cookie is recorded" $?
[[ -n "$LOG" && "$LOG" != *replaced* ]]; check "a replaced cookie is not" $?
[[ -n "$LOG" && "$LOG" != *secret.example* && "$LOG" != *TOPSECRET* ]]; check "arguments, full URLs and cookie values are not recorded" $?
head -c 1500000 /dev/zero | tr '\0' 'x' | fold -w 99 > data/app.log
node probe.js "$T16/app/test-app/app-log.js" "$T16/data"
[[ "$(stat -c %s data/app.log)" -lt 1048576 ]]; check "a large log is trimmed" $?

sed -i '/APP_LOG/d' test.config
HOME="$T16/home" bash "$GEN" test.config >/dev/null 2>&1
node probe.js "$T16/app/test-app/app-log.js" "$T16/off"; RC=$?
[[ "$RC" == 0 && ! -e off/app.log ]]; check "without APP_LOG nothing is written" $?

echo ""
echo "=============================="
echo "PASSED: $PASS   FAILED: $FAIL"
echo "=============================="
cd /; rm -rf "$BASE"
[[ "$FAIL" == "0" ]]
