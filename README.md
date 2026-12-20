# upd8

Review system, app, development tool, firmware and plugin updates from one Omarchy bar icon. By [blockdyor](https://github.com/blockdyor).

<p align="center">
  <img src="preview.png" width="330" alt="Example update counts, installed and available versions, Check and Review controls">
  <img src="verify.png" width="330" alt="Verification view with check commands and a shortcut to the local plugin directory">
</p>

## Install

Read [the security model](SECURITY.md) and review the code before installing. Omarchy loads plugins into its unsandboxed shell.

```sh
omarchy plugin add https://github.com/blockdyor/upd8.git --enable
```

**Upgrading from 0.2.0 or earlier?** Those versions stop at “Self-update disabled.” Run `omarchy plugin update io.github.blockdyor.upd8` once and review the changes before confirming. Starting with 0.2.1, upd8 can review and apply its own updates.

**Upgrading from 0.2.1 or 0.2.2?** The installed version asks for the displayed 12-character commit prefix one last time. Starting with 0.2.3, type `y` and press Enter to approve.

The popup footer shows the running widget version. Each release uses a distinct QML filename so the shell can load it without reusing the previous widget. After a self-update, upd8 reloads the plugins and checks `omarchy-shell io.github.blockdyor.upd8 version`. If the bar still runs old code or cannot confirm the version, upd8 restarts the Omarchy shell once and checks again. For upgrades from older versions, run `omarchy restart shell` if the old controls persist. Existing settings and cached results carry over. Use **Check** to include newly supported sources.

## Review a machine

1. Left-click the arrows. Use the info icon beside the check mode to inspect the commands and open the local plugin folder. The [upd8 on GitHub](https://github.com/blockdyor/upd8) footer opens the project repository. New installs start in **Manual** mode.
2. Select **Check** or right-click the icon. Checks query the configured providers. A fresh check with pending updates sends one transient Omarchy notification showing the total. Cached reads and empty results stay silent.
3. The prompt at the top shows the total across all checked sources. Sources with pending updates appear first. Rows show `↑` for pending updates and `!` for failed checks. **Incomplete** means the total includes only known updates. A failed check shows **Unavailable** in its row. Click a source with updates to jump to its entries. The list scrolls within a fixed maximum height and only renders nearby rows.
4. Choose **Review**. Plugin review comes first so a kernel reboot cannot interrupt it. Type `y` and press Enter to approve each plugin or package manager command. Press Enter alone to skip. Each command can affect more packages than the last check showed. A command failure stops the sequence.

The popup uses Omarchy’s theme and font. The tiny points in the [animated header](stars.gif) follow the tray icon color. They fade in place only while the popup is open and stay still with reduced motion enabled. The icon reflects the known count, independent of severity. It uses the theme foreground for zero or unchecked, amber for 1–4, orange for 5–9 and red for 10 or more.

## Coverage

**Core only** checks Arch, AUR, Flatpak and Omarchy plugins. **All installed** also detects the listed tools on the shell’s PATH and reports whether firmware checks are available. It does not install missing checkers.

| Source | Check | Action after approval |
| --- | --- | --- |
| Arch repositories | `checkupdates` in a separate database, including Omarchy and custom pacman repositories | `omarchy update` |
| AUR | `yay -Qua` | Same system update |
| Flatpak | `flatpak remote-ls --updates` | `flatpak update` |
| Omarchy plugins | GitHub HTTPS tracking branches via `git ls-remote` | Review each diff and approve a specific fast-forward |
| Firmware | `fwupdmgr refresh` and `get-updates` against enabled remotes | Separate prompt for `omarchy update firmware` |
| mise | `mise outdated --global` | `mise upgrade --global` unless the system update already ran |
| uv tools | `uv tool list --outdated` | `uv tool upgrade --all` |
| Global npm | `npm outdated --global`, using the wanted version | `npm update --global` |
| Homebrew | `brew outdated` using available metadata, with auto-update disabled | `brew upgrade` |
| Snap | `snap refresh --list` | `snap refresh` |

The count shows pending updates. For npm, one top-level global package counts once, even when npm changes many dependencies during installation. A successful update disappears from the count when upd8 confirms the installed version.

Coverage depends on the installed tool versions, active runtimes, configured registries and vendor support. Project dependencies, containers, manually downloaded software and unlisted package managers are outside these checks. A successful system update can include AUR and mise even in Core only mode.

[Firmware support](https://fwupd.org/) varies by device across vendors. A device with several releases counts once. **No supported devices** means fwupd found no supported devices in the available metadata. **Up to date** only covers the devices it can check. If needed, install `fwupd` separately with `omarchy pkg add fwupd`. Firmware may require AC power and a reboot. Review the vendor instructions and the [fwupdmgr prompts](https://fwupd.github.io/libfwupdplugin/fwupdmgr.html).

The terminal shows each plugin’s repository, short commit IDs and change summary. Type `d` for the full commit IDs, recent commit subjects and text diff. You can then approve with `y` or skip with Enter. If the remote commit changes before approval, upd8 stops and asks you to review again. Treat diff content as untrusted. Binary changes need separate review. A failed review stops the package commands. Skipped updates stay pending.

## Privacy and settings

- **Update checks** defaults to **Manual**. **Every 12 hours** schedules from the last check, including manual checks. **Offline** prevents new network checks and update actions. Changing modes does not stop work already started.
- **Sources** defaults to **All installed**. Choose **Core only** to avoid the extra registry and firmware probes. A previously saved automatic schedule remains active after an upgrade.
- **Notifications** defaults to **Count only**. Choose **Off** to suppress notifications. No package names, plugin IDs or device information appear in them.

upd8 has no analytics or relay. Checks can reveal your IP, package names or repository interests to configured providers and GitHub. Each provider has its own network, telemetry and cache settings. See [SECURITY.md](SECURITY.md) for what is stored and which code runs.

The widget compares pending entries with local versions on startup, after a review and when opening the popup. This preserves the 12-hour schedule. With inotify-tools, it also checks after pacman releases its database lock. Failed local lookups leave entries pending. Run **Check** again if a provider has changed or an update requires a restart.

## Dependencies and development

Omarchy with Quickshell bar plugins, Bash, Git, jq, GNU coreutils, flock (util-linux), sed, grep and awk. Arch checks use checkupdates (pacman-contrib). The plugin interface is in English.

```sh
omarchy plugin validate "$PWD"
shellcheck -x upd8.sh providers.sh tests/*.sh
bash tests/check.sh
bash tests/providers.sh
bash tests/widget.sh
bash tests/tools-widget.sh
```

Tests use temporary repositories, mock providers, an offscreen widget and a stand-in notification command. The screenshots use sample data. GitHub Actions also runs qmllint and Gitleaks. [SonarQube Cloud](https://sonarcloud.io/dashboard?id=blockdyor_upd8) analyzes supported files separately.

## Remove

```sh
omarchy plugin remove io.github.blockdyor.upd8
```

## License

Copyright 2026 blockdyor. [GNU GPL version 3 only](LICENSE).
