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

DESKTOP_PATH=$(find app/test-app -maxdepth 1 -name '*.desktop' | head -1)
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

echo ""
echo "=============================="
echo "PASSED: $PASS   FAILED: $FAIL"
echo "=============================="
cd /; rm -rf "$BASE"
[[ "$FAIL" == "0" ]]
