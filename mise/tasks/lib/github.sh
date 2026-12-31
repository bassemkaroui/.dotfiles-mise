# shellcheck shell=bash
# "Find the latest release on GitHub and download it", shared by the ghostty,
# obsidian, zen and veracrypt tasks. Source AFTER lib/profile.sh.

GITHUB_PY="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/github_release.py"

# Give up on a dead connection, not on a slow one: these run unattended.
CURL_LIMITS=(--connect-timeout 15 --speed-limit 1000 --speed-time 60)

# gh_api <path> — GET api.github.com/<path> to stdout, with a token when one is at
# hand (60 requests an hour without). An expired token gets a 401 for data that
# is public, so a failure is retried without it. The header goes through a file
# descriptor: on the command line every local user could read it.
gh_api() {
    local url="https://api.github.com/$1" token="${MISE_GITHUB_TOKEN:-${GITHUB_TOKEN:-${GH_TOKEN:-}}}"
    if [[ -z "$token" ]] && have gh; then
        token="$(gh auth token 2>/dev/null || true)"
    fi
    if [[ -n "$token" ]]; then
        curl -fsSL "${CURL_LIMITS[@]}" -H @<(printf 'Authorization: Bearer %s\n' "$token") "$url" 2>/dev/null \
            && return 0
    fi
    curl -fsSL "${CURL_LIMITS[@]}" "$url"
}

# gh_find <owner/repo> <asset-regex> — set GH_TAG, GH_URL and GH_SHA to the newest
# stable release with a matching asset. Skips the task when there is none.
GH_TAG="" GH_URL="" GH_SHA=""
# shellcheck disable=SC2034  # GH_TAG is read by the tasks
gh_find() {
    local out rc=0
    have python3 || skip "python3 is needed to read GitHub's release list"
    out="$(gh_api "repos/$1/releases?per_page=30")" || skip "Could not reach the GitHub API for $1"
    out="$(python3 "$GITHUB_PY" "$2" <<<"$out")" || rc=$?
    case "$rc" in
        0) IFS=$'\t' read -r GH_TAG GH_URL GH_SHA <<<"$out" ;;
        2) skip "No recent $1 release has a file for this machine ($2)" ;;
        *) skip "The GitHub API answered something other than a release list for $1" ;;
    esac
}

# gh_download <destination dir> — download GH_URL to a temporary file in that
# directory (so the caller's `mv` is a rename, never a half-written copy), check
# it against GitHub's sha256, and set GH_FILE. Skips the task on any failure.
#
# The checksum catches a damaged or substituted download. It comes from the same
# place as the file, so it says nothing about a compromised upstream.
GH_FILE=""
gh_download() {
    mkdir -p "$1"
    GH_FILE="$(mktemp "$1/.download.XXXXXX")"
    # shellcheck disable=SC2064  # expand the path now
    trap "rm -f '$GH_FILE'" EXIT
    info "Downloading $(basename "$GH_URL") ..."
    curl -fL --progress-bar "${CURL_LIMITS[@]}" -o "$GH_FILE" "$GH_URL" || skip "Download failed: $GH_URL"
    if [[ -z "$GH_SHA" ]]; then
        warn "GitHub lists no checksum for this file — not verified"
    elif ! sha256sum --check --status <<<"$GH_SHA  $GH_FILE"; then
        skip "The download does not match GitHub's checksum — not installing it: $GH_URL"
    fi
}

# install_appimage <version> <destination> — put GH_URL at <destination>.
install_appimage() {
    gh_download "$(dirname "$2")"
    [[ "$(head -c 4 "$GH_FILE")" == $'\x7fELF' ]] || skip "The downloaded AppImage is not an executable"
    chmod 755 "$GH_FILE"
    mv -f "$GH_FILE" "$2"
    ok_changed "Installed $1 to $2"
}
