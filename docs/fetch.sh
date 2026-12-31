#!/usr/bin/env bash
# Refresh the vendored mise documentation snapshot in docs/upstream/.
# These files are gitignored — run this script after cloning (or on a mise
# version bump) to have the upstream reference available locally.
set -euo pipefail

# The docs of the installed version by default, so they describe the mise that is
# here. MISE_DOCS_REF=main gets the newest.
REF="${MISE_DOCS_REF:-v$(mise --version | cut -d' ' -f1)}"
BASE="https://raw.githubusercontent.com/jdx/mise/$REF/docs"
DEST="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/upstream"

FILES=(
    bootstrap.md
    dotfiles.md
    configuration.md
    configuration/environments.md
    configuration/settings.md
    templates.md
    tasks/task-configuration.md
    tasks/file-tasks.md
    dev-tools/mise-lock.md
    dev-tools/lock-ci.md
    # The declarative resource sections added in 2026.8.x (mise bootstrap
    # became a config-management tool): privileged files, Linux accounts,
    # systemd services, firewall, compose projects, secret inputs, SSH targets.
    bootstrap/accounts.md
    bootstrap/files.md
    bootstrap/services.md
    bootstrap/firewall.md
    bootstrap/compose.md
    bootstrap/secrets.md
    bootstrap/remote.md
    bootstrap/repos.md
    bootstrap/shell.md
    bootstrap/systemd.md
    bootstrap/launchd.md
    bootstrap/macos-defaults.md
    bootstrap/packages/index.md
    bootstrap/packages/apt.md
    bootstrap/packages/apk.md
    bootstrap/packages/dnf.md
    bootstrap/packages/pacman.md
    bootstrap/packages/brew.md
    bootstrap/packages/flatpak.md
    bootstrap/packages/mas.md
    bootstrap/packages/plugins.md
)

failed=0
for f in "${FILES[@]}"; do
    mkdir -p "$DEST/$(dirname "$f")"
    # Removed first: a page that is gone upstream must not survive from last time.
    rm -f "$DEST/$f"
    if curl -sfL --connect-timeout 15 --max-time 60 "$BASE/$f" -o "$DEST/$f"; then
        echo "OK   $f"
    else
        echo "FAIL $f" >&2
        failed=1
    fi
done
exit "$failed"
