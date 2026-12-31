#!/usr/bin/env bash
# Install most profiles for real, twice, and check that the programs arrived.
# Run as root in a throwaway container ONLY; it creates a user and installs apps:
#
#   docker run --rm -v "$PWD:/src:ro" ubuntu:24.04 bash /src/tests/e2e-profiles.sh
#
# The tasks skip (exit 0) when a download or a vendor repo lets them down, so a
# green bootstrap alone proves nothing about them.
set -euo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROFILES="${1:-dev,yazi,neovim,graphical,veracrypt,docker,tailscale,1password,browsers}"
[[ -f /.dockerenv || -n "${CI:-}" ]] || {
    echo "Refusing to run outside a container" >&2
    exit 1
}

export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends git sudo curl ca-certificates python3 locales tzdata >/dev/null
locale-gen en_US.UTF-8 >/dev/null
id tester &>/dev/null || useradd -m -s /bin/bash tester
echo 'tester ALL=(ALL) NOPASSWD:ALL' >/etc/sudoers.d/tester
cp -a "$SRC" /home/tester/.dotfiles-mise
chown -R tester:tester /home/tester/.dotfiles-mise

as_tester() { sudo -u tester -H --preserve-env=GITHUB_TOKEN bash -lc "$1" </dev/null; }

# Contents, not git status: the checkout may have uncommitted changes of its own.
config_state() { (cd /home/tester/.dotfiles-mise/mise && find . -path ./tasks -prune -o -type f -exec sha256sum {} + | sort -k2); }
config_state >/tmp/state-before

for run in 1 2; do
    echo "──── install.sh, run $run ────"
    as_tester "DOTFILES_NONINTERACTIVE=1 DOTFILES_PROFILES=$PROFILES ~/.dotfiles-mise/install.sh" 2>&1 | tee "/tmp/run$run.log"
done

fail=0
err() {
    echo "::error::$1"
    fail=1
}

declare -A WANT=(
    [dev]="doppler pre-commit corepack pandoc"
    [yazi]="yazi"
    [neovim]="nvim tree-sitter"
    [graphical]="ghostty obsidian"
    [veracrypt]="veracrypt"
    [docker]="docker lazydocker"
    [tailscale]="tailscale"
    [1password]="1password op"
    [browsers]="brave-browser zen"
)
for profile in ${PROFILES//,/ }; do
    for bin in ${WANT[$profile]:-}; do
        as_tester "export PATH=\$HOME/.local/bin:\$PATH; mise exec -- sh -c 'command -v $bin'" >/dev/null 2>&1 \
            || err "$profile: $bin is not installed"
    done
done
# Executables that were only downloaded can still be the wrong thing.
as_tester 'export PATH=$HOME/.local/bin:$PATH; mise exec -- nvim --version | head -1; mise exec -- tree-sitter --version; yazi=$(mise which yazi) && "$yazi" --version' \
    || err "an installed tool does not run"
as_tester 'fc-list | grep -q "FiraCode Nerd Font"' || err "the Nerd Font is not installed"

# The second run finds everything in place.
grep -E 'Downloading|Installed .* to|Installing \(sudo\)' /tmp/run2.log && err "the second run installed something again"
config_state >/tmp/state-after
diff /tmp/state-before /tmp/state-after || err "the install changed mise's config or lockfiles"

((fail == 0)) && echo "All profiles installed: $PROFILES"
exit "$fail"
