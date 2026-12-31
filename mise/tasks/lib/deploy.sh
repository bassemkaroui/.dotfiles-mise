# shellcheck shell=bash
# Linking and backup helpers shared by install.sh, setup:custom-hookup,
# setup:profiles and sandbox/mkhome.sh.
#
# The caller defines REPO (this clone), CONF (~/.config/mise) and the ok/warn
# loggers. Needs bash 4.4+ and, for the backup functions, python3.

CUSTOM_DIR="${DOTFILES_CUSTOM_MISE_DIR:-$HOME/.dotfiles-custom-mise}"
CUSTOM_CONF="$CUSTOM_DIR/mise/config.custom.toml"
DROPIN="$CONF/conf.d/50-custom.toml"

# Links made by this process, so a rejected companion can be unlinked again.
LINKED=()
# "path<TAB>backup" for every file moved aside by this process.
MOVED=()

# move_aside <path> <why> — rename to the first free <path>.pre-mise.bak[N].
move_aside() {
    local path="$1" bak="$1.pre-mise.bak" n=1
    while [[ -e "$bak" || -L "$bak" ]]; do bak="$path.pre-mise.bak$((n++))"; done
    if mv "$path" "$bak"; then
        warn "Moved $path -> $bak ($2)"
        MOVED+=("$path"$'\t'"$bak")
    else
        warn "Could not move $path aside ($2)"
        return 1
    fi
}

# restore_moved — put back each file whose place is still empty. For a caller
# whose apply failed after the backup: the machine keeps the file it had.
restore_moved() {
    local row path bak
    for row in ${MOVED[@]+"${MOVED[@]}"}; do
        path="${row%%$'\t'*}" bak="${row#*$'\t'}"
        [[ -e "$path" || -L "$path" ]] && continue
        mv "$bak" "$path" && warn "Restored $path from its backup"
    done
    MOVED=()
}

# link <source> <target> — make <target> a link to <source>. A link that leads
# anywhere else, and a real file, are moved aside first.
link() {
    local src="$1" dst="$2"
    [[ -L "$dst" && "$(readlink "$dst")" == "$src" ]] && return 0
    # Same file by another spelling (a relative link, or mise's own form).
    [[ -L "$dst" && "$dst" -ef "$src" ]] && return 0
    if [[ -e "$dst" || -L "$dst" ]]; then
        move_aside "$dst" "this repo links its own there" || return 1
    fi
    ln -s "$src" "$dst"
    LINKED+=("$dst")
}

# link_mise_config — link this repo's config files, lockfiles and tasks into $CONF, exactly
# as the self-management entries in mise/config.toml would.
#
# mise reads its config set once, at startup. A profile file that is not linked
# yet is invisible to the `mise bootstrap` that would link it, so that run would
# miss the profile's packages and repos. Linking first makes one run enough.
link_mise_config() {
    local f
    mkdir -p "$CONF"
    for f in "$REPO"/mise/config*.toml "$REPO"/mise/mise*.lock "$REPO/mise/locks" "$REPO/mise/tasks"; do
        [[ -e "$f" ]] || continue
        link "$f" "$CONF/$(basename "$f")" || return 1
    done
}

# link_companion — link the private companion repo's config, if it is cloned.
# Sets COMPANION_NEW=1 when its main file was not linked before.
#
# config.custom.toml always applies, so it goes to conf.d. A per-profile file
# keeps its own name next to miserc.toml: mise loads config.<profile>.local.toml
# only while <profile> is selected, and `mise bootstrap unapply <profile>` then
# removes what it deployed (measured on 2026.12.22; a conf.d name does neither).
COMPANION_NEW=0
link_companion() {
    local src dst
    [[ -f "$CUSTOM_CONF" ]] || return 0
    mkdir -p "$CONF/conf.d"
    for src in "$CUSTOM_CONF" "$CUSTOM_DIR"/mise/config.*.local.toml; do
        [[ -f "$src" ]] || continue
        dst="$CONF/$(basename "$src")"
        [[ "$src" == "$CUSTOM_CONF" ]] && dst="$DROPIN"
        if [[ -e "$dst" && ! -L "$dst" ]]; then
            warn "$dst is a real file, not our link — leaving it alone"
            continue
        fi
        [[ "$(readlink "$dst" 2>/dev/null || true)" == "$src" ]] && continue
        ln -sfn "$src" "$dst"
        LINKED+=("$dst")
        # shellcheck disable=SC2034  # read by the sourcing script
        [[ "$dst" == "$DROPIN" ]] && COMPANION_NEW=1
        ok "Linked the companion repo: $dst -> $src"
    done
}

# unlink_companion — remove every link into the companion from $CONF.
unlink_companion() {
    local f
    for f in "$DROPIN" "$CONF"/config.*.local.toml; do
        [[ -L "$f" && "$(readlink "$f")" == "$CUSTOM_DIR"/* ]] || continue
        rm -f "$f" && warn "Unlinked $f"
    done
}

# backup_declared <config.toml> — move aside every real file that config is
# about to replace. Reads the TOML itself: `dotfiles status` proved unreliable
# for a drop-in created a moment earlier, and the entry it can miss is a
# template-mode ~/.ssh/config, which mise overwrites with no error and no
# backup. Returns non-zero when the targets could not be read, which a caller
# must not mistake for "nothing to back up".
backup_declared() {
    local targets target path
    targets="$(python3 "$REPO/scripts/dotfiles-targets.py" "$1")" || return 1
    while IFS= read -r target; do
        [[ -n "$target" ]] || continue
        path="${target/#\~/$HOME}"
        [[ -e "$path" && ! -L "$path" ]] || continue
        move_aside "$path" "the companion repo deploys it" || true
    done <<<"$targets"
}

# backup_differing — move aside every real file that mise reports as differing
# from its entry. Best effort: bootstrap reports a real problem better.
# dotfiles-targets.py leaves out the entries that must never be moved
# (permissions-only ones such as ~/.ssh, and symlink-each directories).
backup_differing() {
    local target path
    while IFS= read -r target; do
        [[ -n "$target" ]] || continue
        path="${target/#\~/$HOME}"
        [[ -e "$path" && ! -L "$path" ]] || continue
        move_aside "$path" "it differs from what this config deploys" || true
    done < <(
        { mise bootstrap dotfiles status --json 2>/dev/null || true; } \
            | python3 "$REPO/scripts/dotfiles-targets.py" --from-status || true
    )
}
