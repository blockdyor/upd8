# Security model

upd8 runs with your desktop user's permissions. Anyone controlling an installed plugin can already run code as you. Keep the local OS, Git configuration, credentials, filters and installed plugins under your control.

## Before checking

Use the info icon beside the check mode to inspect the check commands and open the installed source. Review `BarWidget.qml`, `upd8.sh` and `providers.sh`. Opening this view requires no network check. New installs default to manual checks. Existing 12-hour schedules remain active, so switch to **Offline** before upgrading if you want to review the new sources first. **Core only** limits subsequent checks to Arch, AUR, Flatpak and plugins.

Checks run the locally installed clients with your user permissions. Those clients, their plugins, configured remotes, runtime shims and local credentials are part of the trust boundary. A registry can learn which packages you use. Queries can disclose your IP and timing. Offline mode blocks new scans and update launches. It still permits local inventory reconciliation. It cannot isolate a compromised client or cancel a running process.

The cache under `$XDG_CACHE_HOME/upd8` (normally `~/.cache/upd8`) includes a separate checkupdates database and a private `results.json` with the last check time, source status, names, versions, plugin IDs and short revisions. Firmware results contain device names and versions. Raw firmware responses, serial fields and GUID fields are excluded. Local cache files are unencrypted. Other users with access to your account, backups or sync directories may read them. Notifications request transient delivery and include only the total and an optional incomplete indicator.

## Before updating

A package manager can resolve a different transaction at update time. The review prompt approves the displayed command. It does not pin every package in the transaction or verify the publisher. In particular, `omarchy update` can run migrations, build AUR packages and upgrade mise tools. Review the system workflow and package sources before approving. Firmware has its own approval and may require a reboot. No provider output is interpreted as a shell command.

## Plugin changes

Checks use remote refs for GitHub HTTPS origins tracking an origin branch. Non-Git folders are skipped. A changed tip can indicate divergent history. Git credential helpers and HTTP redirects are disabled for the ref query and fetch. Private or moved repositories may appear unavailable. Review fetches code before prompting.

The inspector displays a Git diff and checks ancestry, file modes, the manifest and a staged checkout before offering approval. It rechecks the branch, origin, working tree and remote tip and passes the full reviewed object ID to Git. This reduces accidental changes between review and installation. Avoid concurrent updates. Files can reload during checkout and there is no automatic rollback.

A commit ID identifies content. It does not authenticate an author. This version does not verify signatures, detect malicious code, pin the initial origin or inspect AUR build instructions. Git attributes can affect diffs. Binary content may be omitted. Skip any change you cannot verify independently. Never paste commands from a diff.

To update upd8, independently review its source and use Omarchy's own per-plugin update command. Check the displayed diff before confirming. Avoid blanket plugin upgrades if you want to review each change.

Report security problems privately through GitHub Security Advisories when enabled. Keep credentials and private logs out of public issues.
