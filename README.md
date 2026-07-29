# PWA to Native Electron Wrapper

A simple bash scripting tool to generate native Electron desktop wrappers for Web Apps (PWAs). The generated applications behave like native apps with single-instance locking, system tray support, and unread notification badges.

## Features

- **Quick Generation**: Instantly scaffolds a complete Electron app configuration based on a single config file.
- **System Tray Support**: Apps minimize to the system tray and support right-click context menus.
- **Unread Notification Badges**: Monitors the web app's `<title>` for `(X)` notification counts (commonly used by WhatsApp, Slack, Discord) and automatically updates the Linux/system tray unread badge.
- **Single-instance Lock**: Ensures only one running instance of the app, focusing the window if an attempt is made to open a second instance.
- **Desktop Integration**: Automatically generates a Linux `.desktop` file for easy addition to your application launcher.

## Prerequisites

- `bash` (to run the script)
- `node` and `npm` (to install dependencies and run the generated app)

## Usage

1. **Create a configuration file**: Use `example.config` to model your own.
2. **Run the script**: Pass the config file as an argument.

```bash
./create-electron-pwa.sh <your-config-file>
```

*(If you run `./create-electron-pwa.sh` without arguments, it attempts to read `example.config` by default).*

3. **Install and Run**:
After the generation completes, the output will be placed in the `app/<FOLDER_NAME>` directory.

```bash
cd app/<FOLDER_NAME>
npm install
npm start
```

### Desktop Menu Integration (Linux)

To add the newly wrapped app to your application launcher (like GNOME/KDE Dash):

1. The script automatically generates a `.desktop` file in the output folder.
2. Copy it to your local applications directory:
   ```bash
   mkdir -p ~/.local/share/applications/
   cp app/<FOLDER_NAME>/*.desktop ~/.local/share/applications/
   update-desktop-database ~/.local/share/applications/
   ```

### Troubleshooting Icons (Ubuntu 24.10 / 25.10 / GNOME / Wayland)

If you are seeing a placeholder icon in the menu bar (tray) or the dock:

1.  **GNOME Tray Support**: GNOME does not support tray icons by default. You must install the AppIndicator extension:
    ```bash
    sudo apt install gnome-shell-extension-appindicator libayatana-appindicator3-1
    ```
    After installing, you may need to log out and log back in, or enable the extension in the "Extensions" app.
2.  **Wayland Compatibility**: The script now automatically adds `StartupWMClass` to the `.desktop` file. This helps GNOME associate the running window with the correct icon. If you are using an older version of the script, regenerate your app or manually add `StartupWMClass=<FOLDER_NAME>` to your `.desktop` file.
3.  **Correct Icon Format**: Ensure your `ICON_FILE` is a valid PNG image. 256x256 or 512x512 pixels is recommended. If no icon is provided, the script now uses a default fallback icon.

## Deep Linking & Protocol Handlers

You can enable deep linking (e.g. `teams://` or `clickup://`) by defining `PROTOCOL_HANDLERS` in your config file. The generated app will register these with the OS (adding `MimeType` entries in the `.desktop` file) and will intercept them if the app is already running or being launched.

*Note: The generated Electron app automatically converts registered custom protocols back to `https://` before loading them. This ensures the native web application can correctly handle the deep link.*

### Linux Smart Router (Advanced HTTPS Interception)

On Linux, there is no native "App URI Handler" system to intercept domain-specific `https://` links directly from background apps like Thunderbird. To force a specific `https://` domain (like Microsoft Teams or ClickUp) to open in your generated PWA instead of your default browser, use the included Smart Router.

1. Ensure the PWA is built and its `.desktop` file is installed in `~/.local/share/applications/`.
2. Run the router setup script:
   ```bash
   ./setup-pwa-router.sh
   ```
3. This creates an invisible `pwa-router.desktop` and sets it as your system's default web browser.
4. When you click a link, the router intercepts it:
   - If it matches a defined domain (e.g. `https://link-inbox.clickup.com*`), it launches the respective PWA and seamlessly extracts the tracking link to bypass the web landing page.
   - If it doesn't match, it passes the link seamlessly to your regular browser (e.g. Brave/Firefox).

To modify the routing logic, edit `setup-pwa-router.sh` and run it again.

## Configuration File Structure

The project uses a simple bash-syntax configuration file. 

| Variable | Required | Description |
|---|---|---|
| `APP_NAME` | **Yes** | The display name of the application (e.g. `WhatsApp Web`). |
| `APP_URL` | **Yes** | The target URL to wrap within Electron. |
| `FOLDER_NAME` | **Yes** | The output subfolder name created within the `app/` directory. |
| `ICON_FILE` | *No* | Path to a `.png` file used for the system tray, launcher icon, and window icon. Relative paths are resolved against the current working directory. |
| `START_ON_LOGIN` | *No* | Set to `"true"` to automatically install the `.desktop` file to your `~/.config/autostart/` directory so the app launches silently on boot. |
| `START_MINIMIZED` | *No* | Set to `"true"` to start the app minimized to the system tray. |
| `INSTALL_AS_DESKTOP_APP`| *No* | Set to `"true"` to automatically install the `.desktop` file to your `~/.local/share/applications/` directory so the app appears in your system app launcher. |
| `INSTALL_DEPENDENCIES_AFTER_CREATION`| *No* | Set to `"true"` to automatically run `npm install` inside the generated application folder after creation. |
| `PROTOCOL_HANDLERS` | *No* | Space-separated list of protocols (e.g. `teams https`). Registers the app as a handler and enables deep linking for these schemes. |

### Examples

**example.config**
```bash
APP_NAME="gappc.net"
APP_URL="https://gappc.net/"
FOLDER_NAME="gappc.net"
```

**whatsapp.config**
```bash
APP_NAME="WhatsApp Web"
APP_URL="https://web.whatsapp.com/"
FOLDER_NAME="whatsapp"
ICON_FILE="./whatsapp.png"
START_ON_LOGIN="true"
INSTALL_AS_DESKTOP_APP="true"
INSTALL_DEPENDENCIES_AFTER_CREATION="true"
```

## Tests

```bash
./test/test-create-electron-pwa.sh
./test/test-pwa-router.sh
```

`test-create-electron-pwa.sh` covers config substitution into the generated
`main.js`, the generated `package.json`, and the handling of a failed Electron
install. Each case runs the generator against a throwaway directory and an
isolated `HOME`, with `npm` stubbed out, so your `app/` folder and real
desktop-entry and autostart directories are left alone and nothing is
downloaded.

`test-pwa-router.sh` covers the URL routing rules. It extracts the router body
from `setup-pwa-router.sh` and runs it against a stubbed `gtk-launch`, so the
installer never runs and your default-browser setting is untouched.

### Checking unread-count badges by hand

On Linux, badges go through the Unity launcher API, and `app.setBadgeCount()`
returns `true` even when nothing can possibly appear — so it cannot be trusted
as a signal. Watch the DBus traffic instead:

```bash
dbus-monitor --session "interface='com.canonical.Unity.LauncherEntry'"
```

The broadcast app URI must name an **installed** `.desktop` file:

```
string "application://Microsoft_Teams.desktop"     # resolves -> badge shows
string "application://microsoft-teams.desktop"     # no such file -> silently ignored
```

This is why `main.js` calls `app.setDesktopName()`; without it Electron infers a
name from `app.setName()` that need not match the installed file. The generator
tests assert the two agree. To trigger a badge without waiting for real unread
messages, point the app at a local page that sets `document.title` to something
like `(4) Chat`, which is the format the title handler matches.
