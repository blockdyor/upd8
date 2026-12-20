# Security model

upd8 runs with your desktop user's permissions. Anyone controlling an installed plugin can already run code as you. Keep the local OS, Git configuration, credentials, filters and installed plugins under your control.

## Before checking

Use the info icon beside the check mode to inspect the check commands and open the installed source. Review the widget named in `manifest.json`, `upd8.sh` and `providers.sh`. Opening this view requires no network check. New installs default to manual checks. Existing 12-hour schedules remain active, so switch to **Offline** before upgrading if you want to review the new sources first. **Core only** limits subsequent checks to Arch, AUR, Flatpak and plugins.

Checks run the locally installed clients with your user permissions. Those clients, their plugins, configured remotes, runtime shims and local credentials are part of the trust boundary. A registry can learn which packages you use. Queries can disclose your IP and timing. Offline mode blocks new scans and update launches. It still permits local inventory reconciliation. It cannot isolate a compromised client or cancel a running process.

The cache under `$XDG_CACHE_HOME/upd8` (normally `~/.cache/upd8`) includes a separate checkupdates database and a private `results.json` with the last check time, source status, names, versions, plugin IDs and short revisions. Firmware results contain device names and versions. Raw firmware responses, serial fields and GUID fields are excluded. Local cache files are unencrypted. Other users with access to your account, backups or sync directories may read them. Notifications request transient delivery and include only the total and an optional incomplete indicator.

## Before updating

Pressing Enter approves the entire displayed update plan, including plugin revisions and unattended package commands. Type `n` and press Enter to cancel. A closed input stream stops the session. A failure stops subsequent actions. Earlier changes remain installed.

A package manager can resolve a different transaction at update time. Approval does not pin every package or verify the publisher. For example, `omarchy update -y` can run migrations, build AUR packages and upgrade mise tools. No provider output is interpreted as a shell command. System authentication and package manager policies still apply.

When fwupd is missing, a mixed plan includes setup only if you type `i` and press Enter. For a setup-only plan, Enter installs fwupd. Setup contacts configured firmware remotes and checks devices. Firmware changes require a subsequent review. A firmware update plan covers all eligible devices at execution time. It can copy the fwupd EFI helper to the boot partition on Omarchy and runs fwupdmgr with `--assume-yes` and `--no-reboot-check`. Read vendor guidance and connect power before approving. You may need to reboot afterward.

## Plugin changes

Checks use remote refs for GitHub HTTPS origins tracking an origin branch. Non-Git folders are skipped. A changed tip can indicate divergent history. Git credential helpers and HTTP redirects are disabled for the ref query and fetch. Private or moved repositories may appear unavailable. Review fetches code before prompting.

The inspector offers a Git diff on demand and checks ancestry, file modes, the manifest and a staged checkout before offering approval. It rechecks the branch, origin, working tree and remote tip and passes the full reviewed object ID to Git. This reduces accidental changes between review and installation. Avoid concurrent updates. Files can reload during checkout and there is no automatic rollback.

A commit ID identifies content. It does not authenticate an author. This version does not verify signatures, detect malicious code, pin the initial origin of third-party plugins or inspect AUR build instructions. Git attributes can affect diffs. Binary content may be omitted. Skip any change you cannot verify independently. Never paste commands from a diff.

Self-updates require a clean `main` branch tracking the official `https://github.com/blockdyor/upd8` repository on `origin/main`. upd8 checks that origin and branch before sending a query. Only one upd8 session per cache directory can run at a time. This lock does not cover other tools. The inspector also checks both Bash scripts for syntax errors. The terminal runs private copies of the original scripts for the rest of the session. Approving the displayed commit can immediately load the new plugin into the desktop shell. For upd8, this also authorizes one shell restart if reloading plugins fails to confirm the new version. The local version query reports only the widget version and does not authenticate the code. Verify the source independently before approving.

Report security problems privately through GitHub Security Advisories when enabled. Keep credentials and private logs out of public issues.
