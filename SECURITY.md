# Security model

upd8 runs with your desktop user's permissions. Anyone controlling an installed plugin can already run code as you. Keep the local OS, Git configuration, credentials, filters and installed plugins under your control.

## Before checking

Hover over a source to inspect its check command without starting a network check. In `~/.config/omarchy/plugins/io.github.blockdyor.upd8/`, review the widget named in `manifest.json`, `upd8.sh` and `providers.sh`. New installs default to manual checks. Existing 12-hour schedules remain active, so switch to **Offline** before upgrading if you want to review the new sources first. **Core only** limits subsequent checks to Arch, AUR, Flatpak and plugins.

Checks run the locally installed clients with your user permissions. Those clients, their plugins, configured remotes, runtime shims and local credentials are part of the trust boundary. A registry can learn which packages you use. Queries can disclose your IP and timing. Offline mode blocks new scans and update launches. It still permits local inventory reconciliation. It cannot isolate a compromised client or cancel a running process.

The cache under `$XDG_CACHE_HOME/upd8` (normally `~/.cache/upd8`) includes a separate checkupdates database and a private `results.json` with the last check time, source status, names, versions, plugin IDs and short revisions. Firmware results contain device names and versions. Raw firmware responses, device IDs, serial fields and GUID fields are excluded. The cache also records Flatpak refs and commit prefixes and Snap revisions so that rebuilds remain pending until confirmed. The cache directory is owner-only. upd8 rejects symlinks at the directory, lock, results and checkupdates paths and limits snapshot size to 12 MiB. Local cache files are unencrypted. Other users with access to your account, backups or sync directories may read them. Notifications request transient delivery and include only the total and an optional incomplete indicator.

## Before updating

Review prints the entire plan before installation. For system updates launched from the widget, upd8 checks whether sudo requires authentication with `sudo -nN true`. If a password is required and there are no third-party plugin updates or firmware choices, Omarchy handles authentication as the first step. This authorizes the displayed batch, including any verified upd8 revision. Cancel at the password prompt with Ctrl+C. upd8 never reads or stores your password. Package managers and plugins run as your desktop user except for commands that request privileges.

Other plans keep the Enter confirmation. Type `n` and press Enter to cancel. A closed input stream at confirmation stops the session. A command failure stops subsequent actions. Earlier changes remain installed.

After successful system or firmware updates, upd8 checks for a restart request. Only a fresh Enter at the final interactive prompt calls `omarchy-system reboot`. This closes applications. Another key or closed input postpones the reboot.

A package manager can resolve a different transaction at update time. Approval does not pin every package or verify the publisher. For example, `omarchy update -y` can run migrations, build AUR packages and upgrade mise tools. No provider output is interpreted as a shell command. System authentication and package manager policies still apply.

When fwupd is missing, a mixed plan includes setup only if you type `i` and press Enter. For a setup-only plan, Enter installs fwupd. Setup contacts configured firmware remotes and checks devices. Firmware changes require a subsequent review. The terminal shows device names and version changes. upd8 compares the device IDs, names and versions in memory again before starting privileged firmware work. A mismatch or failed query stops that step. This comparison cannot lock the device set. The fwupdmgr command covers all eligible devices at execution time. It can copy the fwupd EFI helper to the boot partition on Omarchy and runs fwupdmgr with `--assume-yes` and `--no-reboot-check`. Read vendor guidance and connect power before approving. You may need to reboot afterward.

## Plugin changes

Checks use remote refs for GitHub HTTPS origins tracking an origin branch. Non-Git folders are skipped. A changed tip can indicate divergent history. upd8 disables credential helpers, askpass prompts and redirects, clears extra HTTP headers and enables TLS verification for Git network commands. It still relies on local Git, TLS, proxy and operating system settings. Private or moved repositories may appear unavailable. Review fetches code before prompting.

The inspector offers a Git diff on demand and checks ancestry, file modes, the manifest and a staged checkout before offering approval. It rechecks the branch, origin, working tree and remote tip and passes the full reviewed object ID to Git. This reduces accidental changes between review and installation. Avoid concurrent updates. Files can reload during checkout and there is no automatic rollback.

Third-party plugin signatures and initial origins are not verified. A commit ID identifies content. It does not authenticate an author. upd8 does not detect malicious code or inspect AUR build instructions. Git attributes can affect diffs. Binary content may be omitted. Skip any change you cannot verify independently. Never paste commands from a diff.

## Self-update authentication

Starting with 0.2.5, Review uses Git and GnuPG with a temporary keyring and the installed [maintainer public key](maintainer.asc). The signing fingerprint is `3A2D B34D 4BD3 5CC7 48B3 9C4F DE1B 2E67 A760 23A1`. Verify the initial installation and this fingerprint independently. A previous version, a fresh install and updates through other tools do not enforce this policy.

A direct update must carry a valid maintainer signature. For a two-parent merge, the tree must exactly match a signed second parent that contains the first parent. The first parent must include the installed revision. This authenticates the proposed files, without authenticating the merge message or proving the software safe or current. A missing key, unavailable GnuPG, invalid signature or unverified tree stops review. A signing key change requires a trusted transition before the old key expires. The bundled offline key cannot discover later revocations on its own.

Self-updates require a clean `main` branch tracking the official `https://github.com/blockdyor/upd8` repository on `origin/main`. upd8 checks that origin and branch before sending a query. Only one upd8 session per cache directory can run at a time. This lock does not cover other tools. The inspector also checks both Bash scripts for syntax errors. The terminal runs private copies of the original scripts for the rest of the session. Approving the displayed commit can immediately load the new plugin into the desktop shell. For upd8, this also authorizes one shell restart if reloading plugins fails to confirm the new version. The local version query reports only the widget version and does not authenticate the code. Verify the source independently before approving.

Report security problems privately through GitHub Security Advisories when enabled. Keep credentials and private logs out of public issues.
