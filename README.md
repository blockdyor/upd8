# upd8

Review system, app, development tool, firmware and plugin updates from one Omarchy bar icon. By [blockdyor](https://github.com/blockdyor).

<p align="center">
  <img src="check.png" width="330" alt="Check available with no pending updates">
  <img src="preview.png" width="330" alt="Four pending updates with stars on the Review button">
</p>

## Install

Read [the security model](SECURITY.md) and review the code before installing. Omarchy loads plugins into its unsandboxed shell.

```sh
omarchy plugin add https://github.com/blockdyor/upd8.git --enable
```

**Upgrading from 0.2.0 or earlier?** Those versions stop at “Self-update disabled.” Run `omarchy plugin update io.github.blockdyor.upd8` once and review the changes before confirming. Starting with 0.2.1, upd8 can review and apply its own updates.

**Upgrading from 0.2.1 through 0.2.3?** The installed version handles this upgrade. Versions 0.2.1 and 0.2.2 ask for the displayed commit prefix. Version 0.2.3 asks for `y` per action. Versions 0.2.4 through 0.2.10 ask for Enter once to start the entire reviewed plan. The new flow takes effect on the next review after installing 0.2.11.

The popup footer shows the running widget version. Each release uses a distinct QML filename so the shell can load it without reusing the previous widget. After a self-update, upd8 reloads the plugins and checks `omarchy-shell io.github.blockdyor.upd8 version`. If the bar still runs old code or cannot confirm the version, upd8 restarts the Omarchy shell once and checks again. For upgrades from older versions, run `omarchy restart shell` if the old controls persist. Existing settings and cached results carry over. Use **Check** to include newly supported sources.

## Review a machine

1. Left-click the arrows. Hover over a source to see what it checks and the command it uses. The line starting with `$` shows the command. Read the status on the right for the result. The [upd8 on GitHub](https://github.com/blockdyor/upd8) footer opens the project repository. New installs start in **Manual** mode.
2. Select **Check** to query the configured providers. The button changes to **Review** when there are pending updates. Right-click the tray icon or the button to check again at any time while idle and online. A fresh check with pending updates sends one transient Omarchy notification showing the total. Cached reads and empty results stay silent.
3. The header shows the total across all checked sources. Sources with pending updates appear first. Rows show `↑` for pending updates and `!` for failed checks. **Incomplete** means the total includes only known updates. A failed check shows **Unavailable** in its row. Click a source with updates to jump to its entries. The list scrolls within a fixed maximum height and only renders nearby rows.
4. Choose **Review** to see the plan in a terminal. For a system update that needs a password, authenticate at Omarchy’s sudo prompt to start the whole plan. Press **Ctrl+C** at that prompt to cancel. A verified upd8 update can be part of the same plan.
5. If you see **Enter to start**, press Enter once to approve or type `n` and press Enter to cancel. This menu stays available for third-party plugins, firmware choices, plans without a system update, and cached or passwordless sudo.
6. If a restart is needed after a successful batch, save your work. At **Enter to reboot now**, press Enter to reboot or another key to postpone. Omarchy may print a reboot reminder during its own step. You can wait for upd8’s final prompt.

The system update runs first, followed by reviewed plugins and the remaining commands. A failed command stops the sequence. Package managers can resolve additional dependencies and updates. Device prompts, expired credentials and separate authorization policies can still require interaction.

The popup uses Omarchy’s theme and font. Stars appear only inside the [Review button](stars.gif) when updates are available. They follow the tray icon color. They fade in place only while the popup is open and stay still with reduced motion enabled. The icon reflects the known count, independent of severity. It uses the theme foreground for zero or unchecked, amber for 1–4, orange for 5–9 and red for 10 or more.

## Coverage

**Core only** checks Arch, AUR, Flatpak and Omarchy plugins. **All installed** also detects the listed tools on the shell’s PATH and reports whether firmware checks are available. Checks never install tools. Review offers optional firmware setup if needed.

| Source | Check | Action after approval |
| --- | --- | --- |
| Arch repositories | `checkupdates` in a separate database, including Omarchy and custom pacman repositories | `omarchy update -y` |
| AUR | `yay -Qua` | Same system update |
| Flatpak | `flatpak remote-ls --updates` | `flatpak update --assumeyes` |
| Omarchy plugins | GitHub HTTPS tracking branches via `git ls-remote` | Fast-forward to the reviewed commits |
| Firmware | `fwupdmgr refresh` and `get-updates` against enabled remotes | `sudo fwupdmgr update` with confirmation automated and reboot deferred |
| mise | `mise outdated --global` | `mise upgrade --global --yes` unless the system update already ran |
| uv tools | `uv tool list --outdated` | `uv tool upgrade --all` |
| Global npm | `npm outdated --global`, using the wanted version | `npm update --global` |
| Homebrew | `brew outdated` using available metadata, with auto-update disabled | `brew upgrade` |
| Snap | `snap refresh --list` | `snap refresh` |

The count shows pending updates. upd8 skips global npm directories you do not own or cannot write to. On Arch, pacman handles distribution packages such as node-gyp. For npm, one top-level global package counts once, even when npm changes many dependencies during installation. A successful update disappears from the count when upd8 confirms the installed version.

Coverage depends on the installed tool versions, active runtimes, configured registries and vendor support. Project dependencies, containers, manually downloaded software and unlisted package managers are outside these checks. A successful system update can include AUR and mise even in Core only mode.

### Firmware setup

If fwupd is missing and no updates are pending, click **Set up fwupd** in the firmware row. Press Enter in the terminal to install it. The main button stays on **Check**.

When updates are pending, choose **Review**. Type `i` and press Enter to include `omarchy pkg add fwupd`. Enter alone runs just the updates. Missing tools never increase the pending count.

Setup checks firmware on any brand, including Lenovo. It refreshes metadata and lists any releases for the next review. It never flashes newly discovered firmware during setup.

[Firmware support](https://fwupd.org/) varies by device across vendors. A device with several releases counts once. The firmware row shows **Up to date** when a successful check offers no updates. Hover over the row to check coverage. **No supported devices** means the available metadata covers none of the detected devices. Firmware on those devices may still need a vendor update. Firmware may require AC power and a reboot. Review the vendor instructions and the [fwupdmgr prompts](https://fwupd.github.io/libfwupdplugin/fwupdmgr.html).

### Plugin review

Starting in 0.2.5, upd8 verifies its own updates against the installed [maintainer public key](maintainer.asc). Review the [trust and merge rules](SECURITY.md#self-update-authentication) before installing. Third-party plugins still require independent review.

The terminal shows each plugin’s repository, short commit IDs and change summary. When the menu offers `d`, use it for full commit IDs, recent subjects and text diffs. For plugin-only review before a combined update, run `bash ~/.config/omarchy/plugins/io.github.blockdyor.upd8/upd8.sh review`. The plan appears again before you approve it. A changed remote tip, branch, origin or working tree stops installation of that plugin and all later actions. Treat diff content as untrusted. Binary changes need separate review. Cancelled updates stay pending.

## Privacy and settings

- **Update checks** defaults to **Manual**. **Every 12 hours** counts from the last check, including manual checks and time spent asleep or powered off. If overdue, upd8 checks once on login or when the network returns. If the connection stays up across suspend, it catches up within a minute of waking. **Offline** prevents new network checks and update actions. Changing modes does not stop work already started.
- **Sources** defaults to **All installed**. Choose **Core only** to avoid the extra registry and firmware probes. A previously saved automatic schedule remains active after an upgrade.
- **Notifications** defaults to **Count only**. Choose **Off** to suppress notifications. No package names, plugin IDs or device information appear in them.

upd8 has no analytics or relay. Checks can reveal your IP, package names or repository interests to configured providers and GitHub. Each provider has its own network, telemetry and cache settings. See [SECURITY.md](SECURITY.md) for what is stored and which code runs.

The scheduler reads the clock locally once a minute while idle and online. It uses NetworkManager’s existing connectivity status when available and sends no separate connectivity probes.

The widget compares pending entries with local versions on startup, after a review and when opening the popup. This preserves the 12-hour schedule. With inotify-tools, it also checks after pacman releases its database lock. Flatpak reconciliation compares the deployed ref and commit, and Snap compares the package revision. Failed or ambiguous local lookups leave entries pending. Run **Check** again if a provider has changed or an update requires a restart.

## Dependencies and development

Omarchy with Quickshell bar plugins, Bash, Git, GnuPG for self-updates, jq, GNU coreutils, flock (util-linux), sed, grep and awk. Arch checks use checkupdates (pacman-contrib). The plugin interface is in English.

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
