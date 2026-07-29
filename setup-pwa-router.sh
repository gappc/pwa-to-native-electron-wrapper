#!/usr/bin/env bash

set -e

ROUTER_BIN="$HOME/.local/bin/pwa-router"
ROUTER_DESKTOP="$HOME/.local/share/applications/pwa-router.desktop"

echo "Creating PWA Router script at $ROUTER_BIN..."
mkdir -p "$HOME/.local/bin"

cat <<'EOF' > "$ROUTER_BIN"
#!/bin/bash
URL="$1"

# Each host is matched both bare and with a path, so that "https://host" routes
# the same as "https://host/foo". teams.cloud.microsoft is the current Teams host;
# teams.microsoft.com is kept so links in older mails and calendar invites still
# open in the app. These match the exact host rather than *.cloud.microsoft, which
# would also swallow Outlook and the other Microsoft 365 apps.
case "$URL" in
https://teams.cloud.microsoft|https://teams.cloud.microsoft/*|\
http://teams.cloud.microsoft|http://teams.cloud.microsoft/*|\
https://teams.microsoft.com|https://teams.microsoft.com/*|\
http://teams.microsoft.com|http://teams.microsoft.com/*)
    gtk-launch Microsoft_Teams.desktop "$URL"
    ;;
https://link-inbox.clickup.com*|http://link-inbox.clickup.com*)
    # ClickUp uses nested tracking links. Extract the real destination to bypass the landing page.
    REAL_URL=$(python3 -c "
import sys, urllib.parse, re
url = sys.argv[1]
match = re.search(r'CL0/(https.*)/\d+/', url)
if match:
    innerUrl = urllib.parse.unquote(match.group(1))
    parsed = urllib.parse.urlparse(innerUrl)
    qs = urllib.parse.parse_qs(parsed.query)
    if 'redirect' in qs:
        print(urllib.parse.unquote(qs['redirect'][0]))
        sys.exit(0)
print(url)
" "$URL")

    gtk-launch ClickUp.desktop "$REAL_URL"
    ;;
*)
    gtk-launch brave-browser.desktop "$URL"
    ;;
esac
EOF

chmod +x "$ROUTER_BIN"

echo "Creating Desktop Entry for Router at $ROUTER_DESKTOP..."
mkdir -p "$HOME/.local/share/applications"

cat <<EOF > "$ROUTER_DESKTOP"
[Desktop Entry]
Version=1.0
Name=PWA Smart Router
GenericName=Web Browser
Comment=Routes specific URLs to PWAs and the rest to Brave
Exec=$ROUTER_BIN %u
Terminal=false
Type=Application
Icon=web-browser
Categories=Network;WebBrowser;
MimeType=text/html;text/xml;application/xhtml+xml;application/xml;application/vnd.mozilla.xul+xml;application/rss+xml;application/rdf+xml;image/gif;image/jpeg;image/png;x-scheme-handler/http;x-scheme-handler/https;
EOF

update-desktop-database "$HOME/.local/share/applications"

echo "Setting PWA Router as Default Web Browser..."
xdg-settings set default-web-browser pwa-router.desktop

echo "Done! Thunderbird and other apps will now use the PWA Router."
