#!/usr/bin/env bash

set -e

ROUTER_BIN="$HOME/.local/bin/pwa-router"
ROUTER_DESKTOP="$HOME/.local/share/applications/pwa-router.desktop"

echo "Creating PWA Router script at $ROUTER_BIN..."
mkdir -p "$HOME/.local/bin"

cat <<'EOF' > "$ROUTER_BIN"
#!/bin/bash
URL="$1"

if [[ "$URL" == https://teams.microsoft.com/* ]] || [[ "$URL" == http://teams.microsoft.com/* ]]; then
    gtk-launch Microsoft_Teams.desktop "$URL"
else
    gtk-launch brave-browser.desktop "$URL"
fi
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
