#!/usr/bin/env bash
#
# Tests the URL routing rules in setup-pwa-router.sh.
#
#   ./test/test-pwa-router.sh
#
# The router body is extracted from the installer's heredoc and run against a
# stubbed gtk-launch. The installer itself is never executed, so ~/.local/bin,
# your desktop entries and your default-browser setting are left alone.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALLER="${INSTALLER:-$SCRIPT_DIR/../setup-pwa-router.sh}"
BASE="$(mktemp -d)"
PASS=0
FAIL=0

# Pull the router script out of the installer's quoted heredoc.
sed -n "/^cat <<'EOF' > \"\$ROUTER_BIN\"/,/^EOF$/p" "$INSTALLER" | sed '1d;$d' > "$BASE/router.sh"
chmod +x "$BASE/router.sh"

if [[ ! -s "$BASE/router.sh" ]]; then
    echo "FAIL: could not extract router body from $INSTALLER"
    rm -rf "$BASE"; exit 1
fi

if ! bash -n "$BASE/router.sh"; then
    echo "FAIL: extracted router is not valid bash"
    rm -rf "$BASE"; exit 1
fi

# gtk-launch stub: prints the desktop entry it was asked to launch.
mkdir -p "$BASE/bin"
printf '#!/bin/bash\necho "$1"\n' > "$BASE/bin/gtk-launch"
chmod +x "$BASE/bin/gtk-launch"

route() { PATH="$BASE/bin:$PATH" "$BASE/router.sh" "$1"; }

expect() { # expect <url> <expected-desktop-entry>
    local got
    got="$(route "$1")"
    if [[ "$got" == "$2" ]]; then
        printf "  PASS: %-48s -> %s\n" "$1" "$got"; PASS=$((PASS+1))
    else
        printf "  FAIL: %-48s -> %s (expected %s)\n" "$1" "$got" "$2"; FAIL=$((FAIL+1))
    fi
}

TEAMS="Microsoft_Teams.desktop"
CLICKUP="ClickUp.desktop"
BROWSER="brave-browser.desktop"

echo "Teams — current host (teams.cloud.microsoft)"
expect "https://teams.cloud.microsoft"                    "$TEAMS"
expect "https://teams.cloud.microsoft/"                   "$TEAMS"
expect "https://teams.cloud.microsoft/v2/meeting/123"     "$TEAMS"
expect "http://teams.cloud.microsoft"                     "$TEAMS"

echo "Teams — legacy host kept for links in older mails and invites"
expect "https://teams.microsoft.com"                      "$TEAMS"
expect "https://teams.microsoft.com/l/meetup-join/xyz"    "$TEAMS"
expect "http://teams.microsoft.com"                       "$TEAMS"

echo "Other Microsoft 365 apps on cloud.microsoft must NOT go to Teams"
expect "https://outlook.cloud.microsoft/mail/"            "$BROWSER"
expect "https://word.cloud.microsoft/doc"                 "$BROWSER"
expect "https://cloud.microsoft/"                         "$BROWSER"

echo "Lookalike hosts must NOT be treated as Teams"
expect "https://teams.cloud.microsoft.evil.com/phish"     "$BROWSER"
expect "https://notteams.microsoft.com/x"                 "$BROWSER"

echo "ClickUp and everything else"
expect "https://link-inbox.clickup.com/foo"               "$CLICKUP"
expect "https://gappc.net"                                "$BROWSER"
expect "https://example.com/some/page"                    "$BROWSER"

echo ""
echo "=============================="
echo "PASSED: $PASS   FAILED: $FAIL"
echo "=============================="
rm -rf "$BASE"
[[ "$FAIL" == "0" ]]
