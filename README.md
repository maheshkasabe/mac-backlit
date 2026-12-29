# MacBacklit

<p align="center">
  <img src="Resources/AppIcon.png" alt="MacBacklit icon" width="128" height="128">
</p>

MacBacklit is a tiny MacBook utility that turns the keyboard backlight on and off with a shortcut. Hold **Caps Lock**, then press **Space**. The same shortcut toggles the light back off.

It runs in the background, starts at login, and remembers your brightness and menu bar settings. If the menu bar icon is hidden, open **MacBacklit** again to get Settings back.

- Hold **Caps Lock**, then press **Space** to turn the light on or off
- Open **MacBacklit** again to change brightness or the menu bar icon
- Starts automatically at login

## Use locally with the prebuilt app

No compiler needed.

```bash
git clone https://github.com/maheshkasabe/mac-backlit.git
cd mac-backlit
make install-prebuilt
```

This copies `dist/MacBacklit.app` to `~/Applications`, starts it, and adds it as a login item.

## Set up locally from source

Needs Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/maheshkasabe/mac-backlit.git
cd mac-backlit
make install-source
```

This builds the app, installs it to `~/Applications`, starts it, and adds it as a login item.

## After install

macOS needs two permissions before the shortcut works:

1. **System Settings → Privacy & Security → Accessibility** → turn on MacBacklit
2. **System Settings → Privacy & Security → Input Monitoring** → turn on MacBacklit

## Uninstall

```bash
make uninstall
```
