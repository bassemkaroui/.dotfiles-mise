# shellcheck shell=bash
# Obsidian install/update helpers, shared by install:obsidian and
# update:obsidian. Source AFTER lib/profile.sh — it needs its
# loggers and `have`.
#
# Obsidian ships official AppImages on GitHub releases. We install to
# ~/.local/bin/obsidian, record the version in a state file (so an update check
# never has to launch the GUI), and best-effort wire up a .desktop launcher.

OBSIDIAN_BIN="$HOME/.local/bin/obsidian"
OBSIDIAN_STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/obsidian"
OBSIDIAN_VERSION_FILE="$OBSIDIAN_STATE_DIR/version"
OBSIDIAN_DESKTOP_FILE="$HOME/.local/share/applications/obsidian.desktop"
OBSIDIAN_ICON_FILE="$HOME/.local/share/icons/hicolor/256x256/apps/obsidian.png"

# shellcheck source=github.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/github.sh"

# shellcheck disable=SC2034  # read by the tasks
# Set OBSIDIAN_LATEST to the newest release that has an AppImage.
obsidian_find_latest() {
    local suffix
    case "$(uname -m)" in
        x86_64) suffix="" ;;
        aarch64 | arm64) suffix="-arm64" ;;
        *) skip "No Obsidian AppImage for architecture $(uname -m)" ;;
    esac
    gh_find obsidianmd/obsidian-releases "Obsidian-[0-9.]+$suffix\\.AppImage"
    OBSIDIAN_LATEST="${GH_TAG#v}"
}

# Echo the installed version, or nothing if Obsidian isn't installed / unknown.
obsidian_installed_version() {
    [[ -f "$OBSIDIAN_VERSION_FILE" && -x "$OBSIDIAN_BIN" ]] || return 0
    tr -d '[:space:]' <"$OBSIDIAN_VERSION_FILE"
}

# Best-effort: extract the bundled icon and write a .desktop launcher so
# Obsidian shows up in the application menu. Never fatal — AppImage extraction
# fails on FUSE-less hosts, where the launcher just gets a blank icon.
obsidian_desktop_integration() {
    local version="$1" extract_dir icon
    mkdir -p "$(dirname "$OBSIDIAN_DESKTOP_FILE")" "$(dirname "$OBSIDIAN_ICON_FILE")"

    # The real file, not the AppImage's top-level obsidian.png: that one is a
    # symlink into usr/share/icons, and extracted alone it dangles.
    icon="usr/share/icons/hicolor/256x256/apps/obsidian.png"
    extract_dir="$(mktemp -d)"
    if (cd "$extract_dir" && "$OBSIDIAN_BIN" --appimage-extract "$icon" >/dev/null 2>&1) \
        && [[ -f "$extract_dir/squashfs-root/$icon" ]]; then
        cp "$extract_dir/squashfs-root/$icon" "$OBSIDIAN_ICON_FILE"
        ok "Installed the Obsidian icon"
    else
        warn "Could not extract the Obsidian icon — the menu entry may show a blank icon"
    fi
    rm -rf "$extract_dir"

    cat >"$OBSIDIAN_DESKTOP_FILE" <<EOF
[Desktop Entry]
Name=Obsidian
Comment=A knowledge base that works on local Markdown files
Exec=$OBSIDIAN_BIN %u
Icon=obsidian
Terminal=false
Type=Application
Categories=Office;Utility;
MimeType=x-scheme-handler/obsidian;
StartupWMClass=obsidian
X-Obsidian-Version=$version
EOF
    ok "Wrote the desktop launcher: $OBSIDIAN_DESKTOP_FILE"

    if have update-desktop-database; then
        update-desktop-database "$(dirname "$OBSIDIAN_DESKTOP_FILE")" >/dev/null 2>&1 || true
    fi
}

# Install the release obsidian_find_latest found, record its version, and run
# desktop integration. Skips (exits 0) on a failed download, so call it from the
# task's main shell, not a subshell.
obsidian_install_appimage() {
    local version="$1"
    # A binary with no version stamp was not put there by this task.
    if [[ -e "$OBSIDIAN_BIN" && ! -f "$OBSIDIAN_VERSION_FILE" ]]; then
        skip "$OBSIDIAN_BIN was not installed by this task — move it aside, then re-run"
    fi
    install_appimage "Obsidian $version" "$OBSIDIAN_BIN"
    mkdir -p "$OBSIDIAN_STATE_DIR"
    printf '%s\n' "$version" >"$OBSIDIAN_VERSION_FILE"
    obsidian_desktop_integration "$version"

    # Make obsidian resolvable in the current session.
    export PATH="$HOME/.local/bin:$PATH"
}
