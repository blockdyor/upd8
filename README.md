# upd8

**Review the diff. Choose the commit.** A small Omarchy bar widget by [blockdyor](https://github.com/blockdyor).

<p align="center"><img src="preview.png" width="420" alt="upd8 popup with illustrative counts and three separate update actions"></p>

## Install

Review the code before installing. Omarchy loads plugins into its unsandboxed shell.

```sh
omarchy plugin add https://github.com/blockdyor/upd8.git --enable
```

## Usage

Left-click the arrows to open the panel. Right-click to check for updates. A dash means unchecked, a question mark means unavailable. Hover for the total or open the panel for individual counts. The icon always occupies one bar slot. Its color indicates the number of known updates, regardless of severity.

| Known updates | Icon |
| --- | --- |
| 0 or unchecked | Theme foreground |
| 1–4 | Amber |
| 5–9 | Orange |
| 10+ | Red |

The tooltip identifies incomplete checks. The time records the last check attempt. Checks and update sessions launched through upd8 spin the arrows unless reduced motion is enabled. A completed session triggers another check unless offline.

- **System + AUR** opens `omarchy update` in a terminal. Omarchy controls the system upgrade.
- **Flatpak** opens `flatpak update` with its normal prompts.
- **Inspect plugins** compares installed commits with their tracked branches. Read the terminal output and press Enter to skip. Type the displayed 12-character prefix to approve an individual fast-forward. Treat all diff content as untrusted. Binary changes need separate review.

Choose Classic, Flat, Vertical or Fine arrows and set the check schedule in the widget settings. Manual is the default. Every 12 hours checks when loaded and periodically afterwards. Offline prevents new checks and actions and retains the current session's counts. Switching modes does not stop work already started.

## Privacy and security

No analytics, proxy service or unattended installs. Checks contact configured package sources and GitHub. Arch checks use a separate database under `$XDG_CACHE_HOME/upd8/checkupdates` (usually `~/.cache/upd8/checkupdates`) so they can run alongside the Omarchy indicator. Plugin checks use Git remote refs. A different tip counts as a change even if the histories diverge. Inspecting fetches code and shows commit subjects and diffs. Only GitHub HTTPS origins tracking an origin branch in the standard Omarchy plugin directory are supported. Non-Git folders are skipped.

upd8 refuses to apply its own updates. Other updaters can still change it. Review [the security model](SECURITY.md) before use.

## Dependencies

Omarchy with Quickshell bar plugins, Bash, Git, jq, GNU coreutils, flock (util-linux), sed, grep and awk. Package counts use checkupdates (pacman-contrib), yay and Flatpak. Missing providers show as unavailable. English and Italian are included.

## Remove

```sh
omarchy plugin remove io.github.blockdyor.upd8
```

## Development

From this repository on Omarchy, run `omarchy plugin validate "$PWD"` and `bash tests/check.sh`. Tests use temporary repositories and mock package providers.

GitHub Actions runs ShellCheck, qmllint, Gitleaks, the Omarchy manifest validator and isolated Git tests. [SonarQube Cloud](https://sonarcloud.io/dashboard?id=blockdyor_upd8) analyzes supported files separately.

## License

Copyright 2026 blockdyor. [GNU GPL version 3 only](LICENSE).
