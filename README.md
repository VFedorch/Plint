<img src="Resources/plint.svg" alt="Plint" width="300">

# Plint — Dock-hover previews & a click-to-open launcher for macOS

Plint is a lightweight macOS utility that lives on your Dock icon. Hover over any running app's Dock icon to get rich live previews of its windows (and manage them in place), and click Plint's own icon to open a fast keyboard-driven launcher.

## Features

### Dock-hover window previews

- **Window thumbnails** — hover any app icon to see a live thumbnail of each of its windows, with inline **close / minimize / maximize** controls and click-to-raise. Always on.
- **Dynamic preview menu** — the preview menu grows along the Dock's axis (wider for a bottom/top Dock, taller for a left/right Dock) up to the screen edge, then scrolls so every window stays reachable.

### Specialty previews (opt-in, per app)

- **Browser Tabs** — open tabs plus a "new tab" shortcut when hovering over Chrome, Edge, Brave, Arc and other Chromium browsers. *(Automation access)*
- **Media Controls** — now-playing artwork with play / skip / seek for Spotify, Music or iTunes. *(Automation access)*
- **System Monitor** — replaces the Activity Monitor thumbnail with a live CPU, memory, network and battery dashboard.
- **Outlook Calendar** — replaces the Outlook thumbnail with today's meetings, parsed locally. *(File access to Outlook's container)*
- **Docker Containers** — replaces the Docker Desktop thumbnail with running containers (name, image, ports, uptime).

### Launcher (click Plint's Dock icon)

- **App launcher & search** — fuzzy-search and launch any installed app, with a **Favorites** pane and an **All Applications** list.
- **Clipboard History** — in-session history of copied text and images. *(opt-in)*
- **Terminal History** — recent zsh / bash / fish commands with copy-on-click. *(opt-in)*
- **Snippets** — reusable text templates grouped by category, copy-on-click. *(opt-in)*
- **App Analyzer** — disk usage per app (largest first, incl. leftover support files) with optional uninstall. *(opt-in, needs "access data from other apps")*

> Every specialty preview and launcher tool is **off by default** — turn the ones you want on from the launcher's Settings pane. Permissions are requested only when you enable the feature that needs them.

## Requirements

- macOS 12.0 or later
- Xcode command-line tools (`clang`, `make`)
- **Accessibility** permission (requested on first launch — required for window previews and window management)

## Building

Plint builds with a plain `Makefile` (no Xcode project). The build needs a code signing identity so macOS TCC can attribute permission prompts to Plint.

### 1. Generate a signing identity

The Makefile signs against an identity named `Plint Dev`. A self-signed local certificate is enough for development:

1. Open **Keychain Access**.
2. Menu → **Keychain Access ▸ Certificate Assistant ▸ Create a Certificate…**
3. Set:
  - **Name:** `Plint Dev`
  - **Identity Type:** Self Signed Root
  - **Certificate Type:** Code Signing
4. Create it and leave it in the **login** keychain.

Verify it's available:

```bash
security find-identity -v -p codesigning
```

> Prefer ad-hoc signing instead? Set `SIGN_ID="-"` when building: `make all SIGN_ID="-"`. Note that ad-hoc identities reset TCC grants on every rebuild, so a named identity is recommended.

### 2. Build the app bundle

```bash
make all
```

This compiles the sources, assembles `build/Plint.app`, builds the media helper, and codesigns the bundle with the `Plint Dev` identity.

### Common targets


| Command        | What it does                                                           |
| -------------- | ---------------------------------------------------------------------- |
| `make all`     | Build and sign `build/Plint.app` (default).                            |
| `make launch`  | Build, launch via Launch Services, and tail `/tmp/plint.log`.          |
| `make run`     | Build and exec directly (quick dev iteration; weaker TCC attribution). |
| `make rebuild` | `clean` + `all`.                                                       |
| `make clean`   | Remove the `build/` directory.                                         |


Run the freshly built app with:

```bash
open build/Plint.app
```

On first launch, grant **Accessibility** when prompted, then enable any optional previews/tools from the launcher's Settings pane.

## License

Plint is open source under the [MIT License](LICENSE). © vfedorch.