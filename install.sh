#!/usr/bin/env bash
# Bootstrap entry point — the only imperative step that runs before mise owns
# the machine. Everything here must stay idempotent.
#
#   git clone https://github.com/bassemkaroui/.dotfiles-mise.git ~/.dotfiles-mise
#   ~/.dotfiles-mise/install.sh
#
# Re-run it after pulling: it links new profile files before mise starts and
# backs up conflicting files, neither of which a bare `mise bootstrap` does.
#
# Env:
#   DOTFILES_PROFILES=graphical,ai,dev   seed ~/.config/mise/miserc.toml non-interactively
#                                        (ignored once that file exists)
#   DOTFILES_NONINTERACTIVE=1            never prompt; safe defaults
#   MISE_GITHUB_TOKEN / GITHUB_TOKEN / GH_TOKEN   optional GitHub token
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NONINTERACTIVE="${DOTFILES_NONINTERACTIVE:-0}"
# No usable stdin (curl | bash, CI) == non-interactive: `read` would EOF-exit
# the script mid-prompt under set -e.
[[ -t 0 ]] || NONINTERACTIVE=1

KNOWN_PROFILES=(graphical gnome cosmic ai claude2 dev yazi neovim media latex
    veracrypt tailscale docker 1password browsers virt nextcloud laptop desktop)

info() { printf '\033[1;34m[INFO]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[WARN]\033[0m %s\n' "$*"; }
ok() { printf '\033[1;32m[ OK ]\033[0m %s\n' "$*"; }
die() {
    printf '\033[1;31m[FAIL]\033[0m %s\n' "$*" >&2
    exit 1
}

# ── 0. Layout assumptions the config hardcodes ────────────────────────────────
# mise/config.toml's self-management entries name ~/.dotfiles-mise and
# ~/.config/mise literally. Fail loudly here rather than let mise degrade a
# non-matching source glob into a warning and "succeed" with nothing linked.
[[ "$(readlink -f "$REPO")" == "$(readlink -f "$HOME/.dotfiles-mise")" ]] \
    || die "This repo must live at ~/.dotfiles-mise (found: $REPO).
      The [dotfiles] entries in mise/config.toml hardcode that path.
      Move the clone, or edit those entries and dotfiles.root to match."
REPO="$HOME/.dotfiles-mise" # the spelling mise writes in its own links
CONF="${XDG_CONFIG_HOME:-$HOME/.config}/mise"
[[ "$CONF" == "$HOME/.config/mise" ]] \
    || die "XDG_CONFIG_HOME points mise config at $CONF, but mise/config.toml
      targets ~/.config/mise literally. Unset XDG_CONFIG_HOME or edit those entries."

for cmd in curl git python3; do
    command -v "$cmd" &>/dev/null || die "$cmd is required: sudo apt-get install -y curl git python3"
done

# ── 1. mise itself ────────────────────────────────────────────────────────────
# An EXISTING mise is kept as it is, so check it is new enough. An older one does
# not reject what it does not know, it silently drops it or aborts mid-run:
# `optional` repos (12.4), `--skip-dirty`, which the last step passes, doctor `depends`
# (12.21), and `permissions` entries (9.13), without which ~/.ssh and ~/.gnupg
# modes go unmanaged. 12.22 is the release all of it was measured on. Not
# upgraded for you: replacing the binary is the user's call (and impossible for
# a package-manager install).
# Equal to min_version in mise/config.toml; the lint checks that.
MISE_MIN_VERSION="2026.12.22"
mise_too_old() {
    mise_version="$(mise --version 2>/dev/null | cut -d' ' -f1)"
    [[ -z "$mise_version" ||
        "$(printf '%s\n' "$MISE_MIN_VERSION" "$mise_version" | sort -V | head -n1)" != "$MISE_MIN_VERSION" ]]
}
fresh_mise=0
if ! command -v mise &>/dev/null && [[ ! -x "$HOME/.local/bin/mise" ]]; then
    info "Installing mise..."
    curl -fsSL https://mise.run | sh
    fresh_mise=1
fi
export PATH="$HOME/.local/bin:$PATH"
# mise.run picks the newest release at least 24h old, so for a day after the
# minimum is raised to a new release a fresh machine would get one below it. Ask
# for the minimum by name then; only for a mise this script just installed.
if ((fresh_mise)) && mise_too_old; then
    info "mise.run chose $mise_version; installing the required $MISE_MIN_VERSION..."
    curl -fsSL https://mise.run | MISE_VERSION="v$MISE_MIN_VERSION" sh
    hash -r
fi
if mise_too_old; then
    die "mise ${mise_version:-(unknown)} is older than $MISE_MIN_VERSION, which this config needs —
      older releases silently ignore parts of it rather than failing.
      Update it (mise self-update, or your package manager), then re-run. A release
      under 24h old also needs: mise self-update --minimum-release-age 0s"
fi

# ── 1b. Work around libcurl-gnutls + HTTP/2 before any cloning ────────────────
# `[bootstrap.repos]` clones early in the run, using whatever git is on PATH
# — on a fresh machine that is apt's git, which Debian/Ubuntu link against
# libcurl-gnutls. That combination drops large packs mid-transfer on some
# networks: `RPC failed; curl 56 GnuTLS recv error (-24)`, `early EOF`,
# `fetch-pack: invalid index-pack output`. A failing clone aborts the ENTIRE
# bootstrap, so a fresh install dies there with nothing deployed.
#
# Measured on the author's network (2026-07-21), cloning oh-my-zsh:
#   /usr/bin/git (libcurl-gnutls), HTTP/2 default → fails
#   /usr/bin/git (libcurl-gnutls), http.version=HTTP/1.1 → 26 MB, clean
#   conda git (OpenSSL libcurl), HTTP/2 default → 26 MB, clean
# which is the same libcurl-gnutls trouble that made `conda:git` a core tool in
# the first place — except that tools are installed after the clones.
#
# GIT_CONFIG_COUNT rather than a config file: mise runs git as a child process,
# so the environment reaches it, and nothing has to be written into ~/.gitconfig.
if git_https_helper="$(git --exec-path 2>/dev/null)/git-remote-https" \
    && ldd "$git_https_helper" 2>/dev/null | grep -q 'libcurl-gnutls'; then
    export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=http.version GIT_CONFIG_VALUE_0=HTTP/1.1
    info "git is linked against libcurl-gnutls — forcing HTTP/1.1 for clones"
    info "(HTTP/2 + gnutls truncates large packs on some networks; see install.sh)"
fi

# ── 2. GitHub token (optional) ────────────────────────────────────────────────
# Not needed for a normal install any more. Since mise 2026.9.14, version
# listing, release lookup and attestation lookup for github:/aqua: tools go
# through mise-versions.jdx.dev rather than api.github.com (registry tools
# already did). Measured on 2026.9.15 with no token anywhere: resolving all 40
# tools this repo declares made 110 requests to mise-versions and 4 to
# api.github.com (neofetch and resvg fall back to it), and installing the
# github:/aqua: set added 2 more — against the unauthenticated 60/hour. That
# retired the interactive `gh auth login` detour this step used to offer.
#
# A token that is already at hand is still worth passing on: private repos go
# to api.github.com with it, and mise falls back to api.github.com whenever
# mise-versions fails for a reason other than a 404. It must be exported HERE,
# in the parent process — hooks and tasks run too late.
#
# Raise the version-list timeout for the real bootstrap — a slow uplink can
# exceed the 20s default. This does NOT affect mise's "fast commands" (hook-env,
# activate, exec, env, ls, current, where, which, shims), which mise HARD-CAPS at
# 3s "so shims and shell activation do not block".
export MISE_FETCH_REMOTE_VERSIONS_TIMEOUT="${MISE_FETCH_REMOTE_VERSIONS_TIMEOUT:-60s}"

if [[ -n "${MISE_GITHUB_TOKEN:-}" ]]; then
    ok "GitHub token already set (\$MISE_GITHUB_TOKEN)"
elif [[ -n "${GITHUB_TOKEN:-}" ]]; then
    export MISE_GITHUB_TOKEN="$GITHUB_TOKEN"
    ok "GitHub token loaded from \$GITHUB_TOKEN"
elif [[ -n "${GH_TOKEN:-}" ]]; then
    export MISE_GITHUB_TOKEN="$GH_TOKEN"
    ok "GitHub token loaded from \$GH_TOKEN"
elif command -v gh &>/dev/null && gh auth token &>/dev/null; then
    MISE_GITHUB_TOKEN="$(gh auth token)"
    export MISE_GITHUB_TOKEN
    ok "GitHub token loaded from gh CLI"
else
    info "No GitHub token — not needed: mise resolves GitHub releases through mise-versions"
fi

# ── 3. ~/.config/mise: a real directory holding links to this repo's config ───
# mise/config.toml declares [dotfiles] entries that make these same links, but
# mise reads its config set once, at startup. Linking first means the bootstrap
# below sees every profile from its first step (packages and repos come before
# dotfiles). The directory itself stays real, so that machine-local state
# (miserc.toml, conf.d/) lives outside the repo.
# shellcheck source=mise/tasks/lib/deploy.sh
source "$REPO/mise/tasks/lib/deploy.sh"

mkdir -p "$(dirname "$CONF")"
if [[ -L "$CONF" ]]; then
    move_aside "$CONF" "it was a link; this setup needs a real directory" || die "Move $CONF aside by hand"
    warn "If it held a miserc.toml or conf.d/ of yours, copy them into $CONF"
fi
link_mise_config || die "Could not link this repo's config into $CONF"
ok "mise config linked into $CONF"

# ── 4. Per-machine profile selection (miserc.toml, machine-local) ─────────────
MISERC="$CONF/miserc.toml"
miserc() { python3 "$REPO/scripts/miserc.py" "$@"; }

if [[ -f "$MISERC" ]]; then
    [[ -z "${DOTFILES_PROFILES:-}" ]] \
        || warn "\$DOTFILES_PROFILES ignored: $MISERC exists. Change it with: mise run setup:profiles"
elif [[ -z "${DOTFILES_PROFILES:-}" && "$NONINTERACTIVE" != "1" && -t 1 ]]; then
    # The same menu that edits the selection later. By path: `mise run` would
    # work now, but would start loading a config that has no selection yet.
    info "Choosing profiles (space toggles, s saves, q skips)"
    MISE_CONFIG_DIR="$CONF" DOTFILES_MISE_REPO="$REPO" PROFILES_NO_CONVERGE=1 \
        "$REPO/mise/tasks/setup/profiles" || warn "Profile editor exited non-zero — core only"
else
    PROFILES_WANTED="${DOTFILES_PROFILES:-}" # may be unset: that means core only
    selected=()
    for p in ${PROFILES_WANTED//,/ }; do
        if [[ " ${KNOWN_PROFILES[*]} " == *" $p "* ]]; then
            selected+=("$p")
        else
            warn "Unknown profile '$p' — skipping (mise would silently ignore it)"
        fi
    done
    miserc set "$MISERC" ${selected[@]+"${selected[@]}"} || die "Could not write $MISERC"
fi
# Quitting the menu writes nothing; every later step wants the file.
[[ -f "$MISERC" ]] || miserc set "$MISERC" || die "Could not write $MISERC"
active_profiles="$(miserc get "$MISERC")" || die "Fix $MISERC (see above), then re-run"
active_profiles="${active_profiles//$'\n'/ }"
ok "Profiles: ${active_profiles:-none (core only)} — change them with: mise run setup:profiles"

# ── 5. Companion repo, lint, backups ──────────────────────────────────────────
# If the private companion (CUSTOM.md) is already cloned, link it now so that the
# lint and the backup below cover its entries too. On a fresh machine
# setup:custom-hookup clones and links it later, with the same checks.
link_companion

# rc 2 = the lint could not run (python < 3.11 without tomli). That must not stop
# an install, but it does mean nothing checked the config.
run_lint() {
    local rc=0
    python3 "$REPO/scripts/lint-config.py" "$@" || rc=$?
    ((rc != 2)) || warn "Config lint unavailable on this python — continuing UNCHECKED (install python3-tomli)"
    ((rc == 0 || rc == 2))
}
run_lint || die "This repo's config failed its lint — fix it before bootstrapping"
run_lint --live || {
    # Never leave behind a link THIS run made: an entry with a missing source
    # aborts every later apply on the machine, this repo's entries included.
    for f in ${LINKED[@]+"${LINKED[@]}"}; do
        [[ "$(readlink "$f")" == "$CUSTOM_DIR"/* ]] || continue
        rm -f "$f" && warn "Unlinked $f again"
    done
    die "Machine-local mise config under $CONF failed the lint (see above) — fix it before bootstrapping"
}

cd "$HOME" # keep a project-local mise.toml in the caller's cwd out of scope

# ── 6. Repo health ───────────────────────────────────────────────────────────
# Two states stop `mise bootstrap` at its repos step, before dotfiles, tools and
# the imperative tail. `dirty` (one untracked, non-ignored file is enough, and
# generated `_tool` completions land in the plugin clones all the time) is
# skipped with --skip-dirty below, so it only needs naming here. `conflict` — the
# path is not a clone of the configured URL — is fatal even with --skip-dirty and
# `optional` (measured on 2026.12.22), so diagnose it rather than half-configure
# the machine.
guard_repo_health() {
    local rows=() row path state
    mapfile -t rows < <(
        { mise bootstrap repos status --json 2>/dev/null || true; } \
            | python3 -c '
import json, sys
raw = sys.stdin.read().strip()
if not raw:
    sys.exit(0)
try:
    data = json.loads(raw)
except json.JSONDecodeError:
    sys.exit(0)
for r in data.get("repos", []):
    if r.get("state") in ("dirty", "conflict"):
        print("%s|%s" % (r.get("state"), r.get("path")))
'
    )
    local blocked=0
    for row in ${rows[@]+"${rows[@]}"}; do
        state="${row%%|*}"
        path="${row#*|}"
        if [[ "$state" == conflict ]]; then
            warn "$path is not a clone of the URL this config declares"
            blocked=1
        else
            warn "$path has local changes — it will be skipped, not updated"
            warn "    look: git -C $path status    generated files: add them to $path/.git/info/exclude"
        fi
    done
    ((blocked == 0)) || die "Move the path(s) above aside, then re-run: mise stops there, and nothing
      after it runs (dotfiles, tools, the whole task chain).
      Compare: git -C <path> remote -v    and    mise bootstrap repos status"
}
guard_repo_health

# ── 7. Move conflicting files aside ──────────────────────────────────────────
# mise refuses to replace a real file, except in template mode, where it
# overwrites one silently. Move both kinds aside: the skel ~/.bashrc of a new
# account, or a ~/.ssh/config that predates the companion. (Never --force.)
#
# The declared-targets pass runs only when the drop-in is new. Later, those
# targets are the rendered files, and it would archive them on every run.
# If anything from here on fails or is interrupted before the replacement is in
# place, the file goes back: a machine must not be left without its ~/.bashrc.
trap restore_moved EXIT
if ((COMPANION_NEW)); then
    backup_declared "$CUSTOM_CONF" || {
        unlink_companion
        die "Could not read the companion's targets, so nothing could be backed up"
    }
fi
backup_differing

# ── 8. Bootstrap ──────────────────────────────────────────────────────────────
# mise owns the apt lists: it simulates the install and refreshes them if that
# fails. One case is left: stale lists PLUS a broken third-party source abort the
# packages step (troubleshooting.md has the fix).
#
# --yes: every decision was made above, so mise's own prompts are noise.
info "Running mise bootstrap..."
mise bootstrap --yes --skip-dirty

echo
ok "Done. Day-to-day from any directory:"
echo "    mise bootstrap status      # what's missing"
echo "    mise bootstrap --yes       # converge after editing config or profiles"
echo "    mise run setup:profiles    # change this machine's profiles"

# A few tasks are deliberately NOT in the [tasks.bootstrap] chain because they
# prompt, and would hang an unattended bootstrap. Name them once, here, since
# nothing else will.
echo
ok "Optional manual steps (interactive, so not in the bootstrap chain):"
echo "    mise run setup:profiles       # add/remove this machine's profiles"
echo "    mise run setup:hostname       # rename this machine (also fixes /etc/hosts)"
echo "    mise run setup:p10k-icon      # pick the prompt's OS icon"
if [[ " $active_profiles " == *" cosmic "* ]]; then
    echo "    mise run setup:cosmic-theme   # pick a COSMIC theme (cosmic profile)"
fi
