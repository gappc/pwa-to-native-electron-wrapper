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
# "broken" reproduces the state electron's postinstall leaves behind when it
# fails to unpack its archive but still exits 0.
mkdir -p node_modules/electron/dist/locales
echo '{"name":"electron","version":"28.3.3"}' > node_modules/electron/package.json
if [[ "$2" == "healthy" ]]; then
    echo "fake-binary" > node_modules/electron/dist/electron
    chmod +x node_modules/electron/dist/electron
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
grep -q "electron-v28.3.3-linux-x64.zip" <<<"$OUT"; check "names the real cached archive version" $?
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
echo "TEST 5: generated package.json opts electron out of npm install-script blocking"
# ---------------------------------------------------------------
T5="$BASE/t5"; mkdir -p "$T5"; cd "$T5"
cat > test.config <<'CFG'
APP_NAME="Test App"
APP_URL="https://example.com/"
FOLDER_NAME="test-app"
CFG
HOME="$T5/home" bash "$GEN" test.config >/dev/null 2>&1
PKG="app/test-app/package.json"
node -e "process.exit(require('./$PKG').allowScripts?.electron === true ? 0 : 1)" 2>/dev/null
check "allowScripts.electron is true (npm >= 11 runs electron's postinstall)" $?
# Unpinned, so it keeps applying as electron resolves to new patch releases.
node -e "process.exit(Object.keys(require('./$PKG').allowScripts).every(k => !k.includes('@')) ? 0 : 1)" 2>/dev/null
check "allowScripts key is unpinned (no pkg@version)" $?
node -e "process.exit(require('./$PKG').dependencies.electron === '^40.0.0' ? 0 : 1)" 2>/dev/null
check "electron dependency is ^40.0.0" $?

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

echo ""
echo "=============================="
echo "PASSED: $PASS   FAILED: $FAIL"
echo "=============================="
cd /; rm -rf "$BASE"
[[ "$FAIL" == "0" ]]
