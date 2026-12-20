# upd8

**Review the diff. Choose the commit.** A small Omarchy bar widget by [blockdyor](https://github.com/blockdyor).

<p align="center"><img src="preview.png" width="420" alt="upd8 showing a package version change and one Update button"></p>

## Install

Review the code before installing. Omarchy loads plugins into its unsandboxed shell.

```sh
omarchy plugin add https://github.com/blockdyor/upd8.git --enable
```

## Usage

After upgrading from an earlier version, run `omarchy restart shell` if the old controls persist. A plugin reload alone can reuse cached QML.

Left-click the arrows to see pending packages, versions and plugin revisions. Scroll for longer lists. Right-click the bar icon to check now. The icon color reflects the number of known updates, regardless of severity.

| Known updates | Icon |
| --- | --- |
| 0 or unchecked | Theme foreground |
| 1–4 | Amber |
| 5–9 | Orange |
| 10+ | Red |

**Update** opens a terminal for the sources with pending changes. Arch and AUR use the full `omarchy update` workflow. Flatpak uses `flatpak update`. The current package transaction may differ from the last check. Review the terminal prompts before proceeding.

For plugin changes, read the diff and press Enter to skip or type the displayed 12-character commit prefix to approve an individual fast-forward. Treat all diff content as untrusted. Binary changes need separate review. upd8 never installs its own updates.

The default interval is 12 hours from the last check. The bar reuses the saved result after reloads. After an update session, on startup and when opening the popup, upd8 compares pending entries with locally installed versions. This preserves the network check schedule and keeps skipped updates visible. With inotify-tools installed, upd8 also reconciles pending Arch and AUR entries when pacman releases its database lock. Right-click for a fresh result or wait for the next scheduled check. Manual mode only checks on right-click. Offline prevents new checks and actions. Changing modes does not stop work already started. The icon spins during activity unless reduced motion is enabled.

## Privacy and security

No analytics, proxy service or unattended installs. The private local cache in `~/.cache/upd8/results.json` (or under `$XDG_CACHE_HOME`) stores the timestamp, counts, pending package names and versions, and Git plugin IDs with abbreviated commit hashes. Checks contact configured package sources and GitHub. Arch checks use a separate database under `$XDG_CACHE_HOME/upd8/checkupdates` (usually `~/.cache/upd8/checkupdates`) so they can run alongside the Omarchy indicator. Plugin checks use Git remote refs. A different tip counts as a change even if the histories diverge. Inspecting fetches code and shows commit subjects and diffs. Only GitHub HTTPS origins tracking an origin branch in the standard Omarchy plugin directory are supported. Non-Git folders are skipped.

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
