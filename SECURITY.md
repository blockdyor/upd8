# Security model

upd8 runs with your desktop user's permissions. Anyone controlling an installed plugin can already run code as you. Keep the local OS, Git configuration, credentials, filters and installed plugins under your control.

The inspector displays a Git diff and checks ancestry, file modes, the manifest and a staged checkout before offering approval. It rechecks the branch, origin, working tree and remote tip and passes the full reviewed object ID to Git. This reduces accidental changes between review and installation. Avoid concurrent updates. Files can reload during checkout and there is no automatic rollback.

A commit ID identifies content. It does not authenticate an author. This version does not verify signatures, detect malicious code, pin the initial origin or inspect AUR build instructions. Git attributes can affect diffs. Binary content may be omitted. Skip any change you cannot verify independently. Never paste commands from a diff.

To update upd8, independently review its source and use Omarchy's own per-plugin update command. Check the displayed diff before confirming. Avoid blanket plugin upgrades if you want to review each change.

Report security problems privately through GitHub Security Advisories when enabled. Keep credentials and private logs out of public issues.
