# Task reference

`mise tasks` lists everything; this file says what each one **owns** and when it runs. Tasks are
files under `mise/tasks/`, deployed by linking the whole tree to `~/.config/mise/tasks`.

## Conventions every task follows

```bash
#!/usr/bin/env bash
#MISE description="..."
#MISE raw=true
#USAGE flag "--update" help="..."
set -eo pipefail

# shellcheck disable=SC2034  # consumed by the logging helpers in lib/profile.sh
TASK_NAME="install:example"
LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib"
source "$LIB/profile.sh"

require_profile example
```

- **`#USAGE flag "--x"` → `$usage_x`** (dashes become underscores), unset when absent, so
  `${usage_x:-false}` is the idiom. Never hand-roll argument parsing.
- **`lib/*.sh` ship mode 644.** An *executable* file under `tasks/lib/` is listed and runnable as
  `lib:name`; a non-executable one is ignored. Tasks themselves are 755.
- **`fail` vs `skip`** — `fail` means "this machine is in a state I refuse to guess about";
  everything environmental uses `skip` (warn + exit 0), so an unattended bootstrap only reports a
  failure worth reading.
- **No prompts** in anything the chain runs. `[[ -t 0 ]]` guards the interactive-only tasks.

## `lib/` helpers

| File | Provides |
| --- | --- |
| `profile.sh` | `info`/`warn`/`ok`/`ok_changed`/`fail`/`skip`, `has_profile`/`require_profile`, `have`, `sudo_ok`, `REPO`/`CONF` |
| `deploy.sh` | linking and backups, shared with `install.sh` and the sandbox: `link_mise_config`, `link_companion`/`unlink_companion`, `backup_declared`/`backup_differing`, `restore_moved` |
| `github.sh` | `gh_find <repo> <asset-regex>` (newest stable release that has the asset), `gh_download` and `install_appimage` (temporary file, GitHub's sha256, then a rename). `github_release.py` reads the JSON |
| `apt_repo.sh` | vendor repo registry, `apt_repo_write`/`_refresh`/`_ensure_known`, `apt_pkg_missing`/`_install`/`_upgrade`, `apt_add_user_group`, `apt_codename` |
| `obsidian.sh` | Obsidian AppImage fetch/install/desktop-integration |
| `zen.sh` | Zen tarball fetch/install/launcher, shared by `install:zen` and `update:zen` |
| `gpg.sh` | shared helpers for the `gpg:*` suite |
| `cosmic_theme.py` | COSMIC theme picker helper (invoked as `python3 "$HELPER"`) |
| `nextcloud_aio.py` | Nextcloud AIO state for `install:nextcloud-aio` and the `nextcloud-aio-*` doctor checks: `state running domain serve setup-done check backup datadir checklist`. Reads AIO's `configuration.json` via `docker exec`, keeps only the keys `services/nextcloud-aio/settings.toml` records, applies AIO's own defaults |

`sudo_ok` deserves a note: it returns true when sudo can elevate *here and now*, leaving a cached
timestamp so the caller's own `sudo -n` calls succeed. Gating on `sudo -n` alone would make every
install task permanently inert on a normal desktop account; at a real terminal `sudo -v` asks once.

---

## The bootstrap chain

`[tasks.bootstrap]` in `mise/config.toml`, in order. The first group stops at a failure. The second
runs through `setup:optional`, which continues, lists what failed and exits 1.

| Task | Owns |
| --- | --- |
| `setup:custom-hookup` | clones the private companion repo, links its files, backs up what they would replace, applies. Unlinks them again only when the companion's own files fail the live lint |
| `setup:repo-links` | links into `[bootstrap.repos]` clones (oh-my-tmux's `tmux.conf`, `fpp`), which cannot be `[dotfiles]` entries |
| `setup:completions` | shell completions into `~/.config/completions` |
| `setup:git-signing` | `~/.gitconfig.local` from the companion's example when the GPG key is present; `--force` adopts a rotated key |
| `setup:login-shell-fallback` | the login shell: sudo chsh → sudo usermod → interactive chsh → `exec zsh` in `~/.bash_profile` |
| `setup:p10k-icon --if-unanswered` | the one interactive step; at most once per machine and only at a terminal |

Through `setup:optional`; each is a no-op without its profile:

| Task | Owns |
| --- | --- |
| `update:tmux-local` | folds upstream oh-my-tmux template changes into our `tmux.conf.local`; a conflict parks a `.merged` preview. Skips when this machine's clone is older than the committed base |
| `setup:fonts` | Nerd Font + terminal font (`graphical`) |
| `setup:apt-repos` | every active profile's vendor apt repos, one `apt-get update` |
| `install:ghostty` | `graphical`; `--method appimage\|deb\|source\|snap` |
| `install:obsidian` | AppImage (`graphical`) |
| `install:veracrypt` | console `.deb` (`veracrypt`); leaves an installed GUI package alone |
| `install:gnome-extensions` | `gnome`. Saved settings are loaded only when an extension was just installed; `--restore` reapplies them and re-enables everything in the manifest |
| `setup:cosmic` | i2c group membership + `udevadm` reload (`cosmic`); the rule and the group are declared in `config.cosmic.toml` |
| `install:tailscale` | runs `tailscale up` only with `$TAILSCALE_AUTHKEY` |
| `install:docker` | Engine, CLI, containerd, buildx/compose + the `docker` group |
| `install:1password` | desktop app; the `op` CLI is a `[tools]` entry |
| `install:brave`, `install:zen` | `browsers` |
| `install:virtualbox`, `install:vagrant` | `virt`. An installed VirtualBox series is kept; a newer one is reported |
| `install:nextcloud-aio` | the AIO mastercontainer + `tailscale serve` (`nextcloud`). Creates when absent, starts when stopped, otherwise hands off. Refuses to create it while the disk of `NEXTCLOUD_DATADIR` is not mounted |
| `install:latex` | the `texlive/texlive:latest` image (~5.7 GB); `--update` pulls a newer one. Used as-is (`mise_behaviours.md` 49) |

**Deliberately not chained:** `setup:profiles`, `setup:cosmic-theme`, `setup:cosmic-theme-clean`
and `setup:hostname` (all menus/prompts), `update:gnome-extensions` (writes *and commits* into
another git repo — a bootstrap must never do that unattended), and the other `update:*` tasks.
`setup:profiles` is the sharpest case: it edits the very file that decides which profiles are
active, so running it inside a converge would change the chain's own inputs midway.

---

## Run by hand

| Task | Flags | Notes |
| --- | --- | --- |
| `cleanup` | `--dry-run --check --yes` | removes links that are dangling **and** point into this repo or the companion. `--check` exits 1 when there are any; the `stale-links` doctor check uses it. A deselected profile is `mise bootstrap unapply <profile>` |
| `repo:lint` | `--fix` | everything CI runs. Required before any push |
| `setup:hostname` | `--name <n> --show` | validates the label and keeps `/etc/hosts` in sync |
| `setup:p10k-icon` | `--icon --show --clear --if-unanswered` | without the flag it always opens the picker; the flag is what makes the chained call once-only |
| `setup:profiles` | `--list --no-converge` | edits `env` in `~/.config/mise/miserc.toml` through `scripts/miserc.py` and keeps everything else in it. Profiles come from `KNOWN_PROFILES` in `install.sh`; one it does not know stays listed. Then offers to unapply what was removed, to bootstrap, and runs `cleanup` |
| `setup:cosmic-theme` | | menu |
| `setup:cosmic-theme-clean` | | deletes cached themes |
| `setup:optional` | `<task>...` | runs the tasks one by one, continues past failures, exits 1 if any failed |
| `update:repos` | `--check` | diagnoses every clone (dirty / conflict / diverged-from-`ref`; the first two fail a plain `mise bootstrap`, the third does unless the repo is `optional`), then hands the ones with no `ref` to `mise bootstrap repos update --skip-dirty --yes` with explicit paths. `--check` adds `--dry-run` |
| `update:tmux-local` | `--check` | also chained |
| `update:tools` | `--check --no-bump` | moves the committed lockfiles to the newest versions, installs them, prints what changed; commit the diff. `--no-bump` only locks what is missing |
| `update:obsidian` | `--check` | installs a newer release; never installs from scratch |
| `update:zen` | `--check` | same; Zen also self-updates, and the version is read from the install's own `application.ini` |
| `update:gnome-extensions` | | refreshes the manifest in the companion repo and commits there |

### The `gpg:*` suite

| Task | Flags |
| --- | --- |
| `gpg:list` | |
| `gpg:check-expiry` | `--strict` |
| `gpg:extend-expiry` | `--period <p> --key <fpr> --yes --allow-shorten` — includes expired subkeys, and fails if any expiry did not move |
| `gpg:backup` | encrypted keyring archive |
| `gpg:restore` | `--archive <path> --yes --force-no-backup --skip-ownertrust` |
| `gpg:trust` | `--yes --dry-run --force-no-backup` — sets ownertrust=ultimate on your own keys |

---

## The `--update` convention

Every third-party application installer follows it:

- **not installed** → install, unattended, no flag needed
- **installed and current** → say so, do nothing
- **installed and outdated** → *report* it and exit 0; `--update` is what actually upgrades

For apt-backed apps `--update` means `apt-get update` followed by `apt-get install --only-upgrade`
on that package set only. For the tarball/AppImage apps it means fetch and replace.

The point is that `mise bootstrap` must be safe to run at any moment, and that means never
replacing a running terminal's, browser's, editor's or VPN daemon's binary without being asked.

---

## Adding a task

1. Create `mise/tasks/<group>/<name>`, `chmod +x`, with the header conventions above.
2. Gate it: `require_profile <p>` if it belongs to a profile.
3. Use `skip` for anything environmental. Assume it runs unattended, with no terminal.
4. If it belongs in the chain, add its name to the `setup:optional` list. Only what every machine
   needs gets its own `{ task = "..." }` step.
5. `mise run repo:lint` before committing.

Never port an old `#MISE depends=[...]` header verbatim: one naming a task that no longer exists
fails with `ERROR task not found`. The lint and `mise tasks validate` catch both kinds of dead name.
