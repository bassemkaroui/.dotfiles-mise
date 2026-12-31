# shellcheck shell=bash
# Zen browser install/update helpers, shared by install:zen and update:zen.
# Source AFTER lib/profile.sh — it needs its loggers and `have`.
#
# ─── Why the tarball and not the AppImage ────────────────────────────────────
#
# Zen publishes both. The tarball is what its official installer
# (https://updates.zen-browser.app/install.sh) deploys, and it is the only one
# of the two the browser's BUILT-IN updater can service — an AppImage install
# has no in-place update path, so it would go stale between bootstraps and
# fight the updater rather than feed it.
#
# It is also what is already on the author's machine, which is how the first
# draft's bug was found: that draft installed the AppImage to ~/.local/bin/zen
# and wrote its own ~/.local/share/applications/zen.desktop — the exact two
# paths the official installer uses. It would have overwritten a working
# tarball install's launcher wrapper and its richer desktop entry (four Desktop
# Actions), and because the AppImage version stamp lived in a state file that a
# tarball install does not have, the "already installed" check would not even
# have fired first.
#
# So this mirrors the official installer's layout exactly, and adopts an
# existing install instead of replacing it.

ZEN_DIR="$HOME/.tarball-installations/zen"
ZEN_BIN="$HOME/.local/bin/zen"
ZEN_DESKTOP_FILE="$HOME/.local/share/applications/zen.desktop"

# shellcheck source=github.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/github.sh"

# shellcheck disable=SC2034  # read by the tasks
# Set ZEN_LATEST. Zen's tags carry non-numeric suffixes ("1.21.9b"), so compare
# them for EQUALITY only — never with a numeric or version sort.
zen_find_latest() {
    local arch
    case "$(uname -m)" in
        x86_64) arch=x86_64 ;;
        aarch64 | arm64) arch=aarch64 ;;
        *) skip "No Zen tarball for architecture $(uname -m)" ;;
    esac
    gh_find zen-browser/desktop "zen\\.linux-$arch\\.tar\\.xz"
    ZEN_LATEST="${GH_TAG#v}"
}

# Echo the installed version, read from the install itself.
#
# application.ini is written by the build, so it stays correct even when Zen's
# own updater upgrades in place behind our back — which a separate state file
# of ours would not. That is why there is no ~/.local/state/zen here.
zen_installed_version() {
    [[ -f "$ZEN_DIR/application.ini" ]] || return 0
    sed -n 's/^Version=//p' "$ZEN_DIR/application.ini" | head -1
}

# True when ~/.local/bin/zen is absent or is a launcher we can safely rewrite
# (i.e. it points into $ZEN_DIR). Anything else — a real binary, an AppImage, a
# wrapper into some other prefix — is someone else's install, and this task
# must not silently replace it.
zen_launcher_is_ours() {
    [[ -e "$ZEN_BIN" ]] || return 0
    grep -qF "$ZEN_DIR/zen" "$ZEN_BIN" 2>/dev/null
}

# Launcher wrapper + desktop entry, matching what Zen's official installer
# writes (including the four Desktop Actions — a plainer entry would be a
# downgrade for anyone migrating from it).
zen_write_launcher() {
    mkdir -p "$(dirname "$ZEN_BIN")" "$(dirname "$ZEN_DESKTOP_FILE")"

    cat >"$ZEN_BIN" <<EOF
#!/bin/bash
exec "$ZEN_DIR/zen" "\$@"
EOF
    chmod +x "$ZEN_BIN"

    cat >"$ZEN_DESKTOP_FILE" <<EOF
[Desktop Entry]
Name=Zen Browser
Comment=Experience tranquillity while browsing the web without people tracking you!
Keywords=web;browser;internet
Exec=$ZEN_DIR/zen %u
Icon=$ZEN_DIR/browser/chrome/icons/default/default128.png
Terminal=false
StartupNotify=true
StartupWMClass=zen
NoDisplay=false
Type=Application
MimeType=text/html;text/xml;application/xhtml+xml;application/vnd.mozilla.xul+xml;text/mml;x-scheme-handler/http;x-scheme-handler/https;
Categories=Network;WebBrowser;
Actions=new-window;new-blank-window;new-private-window;profile-manager-window;
[Desktop Action new-window]
Name=Open a New Window
Exec=$ZEN_DIR/zen --new-window %u
[Desktop Action new-blank-window]
Name=Open a New Blank Window
Exec=$ZEN_DIR/zen --blank-window %u
[Desktop Action new-private-window]
Name=Open a New Private Window
Exec=$ZEN_DIR/zen --private-window %u
[Desktop Action profile-manager-window]
Name=Open the Profile Manager
Exec=$ZEN_DIR/zen --ProfileManager
EOF

    if have update-desktop-database; then
        update-desktop-database "$(dirname "$ZEN_DESKTOP_FILE")" >/dev/null 2>&1 || true
    fi
}

# Download, verify, and swap in the release zen_find_latest found.
#
# A download failure is environmental, so it `skip`s (exits 0) rather than
# aborting the bootstrap chain — call this from the task's main shell, not a
# subshell.
zen_install_tarball() {
    local version="$1" staging old
    zen_launcher_is_ours || skip "$ZEN_BIN is not a launcher this task manages — leaving it alone"

    # Everything happens beside $ZEN_DIR, so the swap below is two renames.
    gh_download "$(dirname "$ZEN_DIR")"

    # Unpack to a staging dir and prove it is a Zen tree BEFORE touching the
    # live one: the failure mode of getting this wrong is a browser that won't
    # start.
    staging="$(mktemp -d "$(dirname "$ZEN_DIR")/.zen.XXXXXX")"
    if ! tar -xJf "$GH_FILE" -C "$staging" 2>/dev/null; then
        rm -rf "$staging"
        skip "The downloaded Zen tarball could not be unpacked"
    fi
    rm -f "$GH_FILE"
    if [[ ! -x "$staging/zen/zen" || ! -f "$staging/zen/application.ini" ]]; then
        rm -rf "$staging"
        skip "The Zen tarball does not contain the expected zen/ tree"
    fi

    # Move the old install aside rather than deleting it first: if the swap
    # fails halfway there is still something to put back.
    old=""
    if [[ -d "$ZEN_DIR" ]]; then
        old="$ZEN_DIR.replacing.$$"
        if ! mv "$ZEN_DIR" "$old"; then
            rm -rf "$staging"
            skip "Could not move the existing install aside at $ZEN_DIR"
        fi
    fi
    if ! mv "$staging/zen" "$ZEN_DIR"; then
        [[ -n "$old" ]] && mv "$old" "$ZEN_DIR"
        rm -rf "$staging"
        skip "Could not install the new Zen tree at $ZEN_DIR"
    fi
    rm -rf "$staging"
    [[ -n "$old" ]] && rm -rf "$old"

    zen_write_launcher
    ok_changed "Zen $version installed to $ZEN_DIR"
    ok "Launcher: $ZEN_BIN — menu entry: $ZEN_DESKTOP_FILE"

    # Make zen resolvable in the current session.
    export PATH="$HOME/.local/bin:$PATH"
}
