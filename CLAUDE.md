# .dotfiles-mise

## Overview

Declarative dotfiles and machine setup built on [`mise bootstrap`](https://mise.jdx.dev/bootstrap.html)
(mise ≥ 2026.12.22 — `install.sh` refuses an older one). A machine opts into capability
**profiles**; everything mise can declare is
declared, and the small remainder that it cannot lives in a chain of file tasks.

**Targets Ubuntu 24.04+ / glibc ≥ 2.39**, Debian-family (Ubuntu / Pop!_OS / Mint). The floor
comes from the `neovim` profile's prebuilt `tree-sitter` — see `README.md`.

## Tech stack

| Component | Purpose |
| --- | --- |
| **mise** | tool versions, system packages, git repos, dotfiles, task runner — all of it |
| **`[dotfiles]`** | symlink/copy/template deployment from `home/` and `templates/` |
| **`[bootstrap.packages]`** | apt system packages |
| **`[bootstrap.repos]`** | git clones (oh-my-zsh, plugins, p10k, oh-my-tmux, PathPicker) |
| **`[tasks.bootstrap]`** | the imperative tail: the machine state mise can't declare |
| **Zsh** | login shell, oh-my-zsh + Powerlevel10k |
| **Runtimes** | rust, go, node, zig via mise `[tools]` |

## Project structure

```
install.sh          the only imperative pre-mise step; safe to re-run
mise/
  config.toml       core: settings, tools, packages, repos, hooks, [tasks.bootstrap], dotfiles
  config.<p>.toml   one per profile — ADDs capability, never redeclares a core key
  mise*.lock, locks/    the versions `latest` stands for — moved by `mise run update:tools`
  miserc.example.toml   the profile menu (machine copies it to ~/.config/mise/miserc.toml)
  tasks/            file tasks; tasks/lib/*.sh are shared helpers (mode 644, see below)
home/               mirrors $HOME — the dotfiles.root for sourceless [dotfiles] entries
templates/          template-mode sources ({% if mise_env is defined and "laptop" in mise_env %})
sandbox/mkhome.sh   throwaway-$HOME verification harness
scripts/lint-config.py   the config lint CI runs
scripts/miserc.py        reads and rewrites `env` in miserc.toml, for install.sh and setup:profiles
tests/              test_scripts.py (part of repo:lint); e2e-profiles.sh (container install, CI)
vendor/             pristine upstream snapshots (merge base for update:tmux-local)
services/           long-running services a task starts — nextcloud-aio/: compose.yaml, the
                    recorded UI settings, and its README (deploy/remove)
docs/fetch.sh       populates docs/upstream/ — run it after cloning
docs/upstream/      vendored mise docs (NOT committed; absent until fetched)
```

Per-machine state lives **outside** the repo, in a real `~/.config/mise/` directory:
`miserc.toml` (this machine's profiles), `conf.d/*.toml` (drop-ins, including the private
companion repo's), the companion's `config.<profile>.local.toml` links, and optionally
`config.local.toml`. Nothing machine-specific is committed.

## Quick start

```bash
git clone https://github.com/bassemkaroui/.dotfiles-mise.git ~/.dotfiles-mise
~/.dotfiles-mise/install.sh
```

The clone **must** live at `~/.dotfiles-mise` and use the default `~/.config`: `mise/config.toml`
names both literally, and `install.sh` refuses rather than half-deploy. After the first run,
`mise bootstrap` and `mise bootstrap dotfiles apply` work from any directory with no environment
variables.

## Essential commands

| Task | Command |
| --- | --- |
| Full setup / re-converge | `mise bootstrap --yes` |
| What's out of sync | `mise bootstrap status` |
| Every declarative resource, in dependency order | `mise bootstrap plan` (`--detailed-exitcode`: 0 converged, 2 pending, 1 unknown) |
| Converge despite a clone with local changes | `mise bootstrap --yes --skip-dirty` |
| Just the dotfiles | `mise bootstrap dotfiles status` (`--verbose` lists applied entries too) / `mise bootstrap dotfiles apply --dry-run` |
| What would change, current vs desired, per entry | `mise bootstrap dotfiles diff` |
| Remove an entry (in this order) | `mise bootstrap dotfiles unapply <target>` **first**, then delete the entry |
| Recapture a file edited in place | `mise bootstrap dotfiles add ~/.p10k.zsh` |
| Add/remove this machine's profiles | `mise run setup:profiles` (space toggles; `--list` to print) — offers to unapply what a removed profile deployed |
| Remove what a deselected profile deployed, by hand | `mise bootstrap unapply --dry-run <profile>` then without `--dry-run` |
| Machine health (the `[doctor.checks]`) | `mise doctor project` (plain `mise doctor` does not run them) |
| Cloned-repo drift | `mise bootstrap repos status` |
| Reap links left by removed entries | `mise run cleanup --dry-run` |
| **Everything CI runs, before you push** | **`mise run repo:lint`** |
| Config collision lint only | `python3 scripts/lint-config.py` (`--live` for `~/.config/mise`) |
| Throwaway-`$HOME` verification | `sandbox/mkhome.sh` |
| **Fetch the upstream mise docs** (do this first on a fresh clone) | **`docs/fetch.sh`** |
| Fold upstream oh-my-tmux changes in | `mise run update:tmux-local` |
| Update unpinned clones | `mise run update:repos` |
| Upgrade tools (moves the lockfiles; commit the diff) | `mise run update:tools` |
| List every task | `mise tasks` |

## Key patterns

- **Profiles, not detection.** `~/.config/mise/miserc.toml`'s `env = [...]` sets `$MISE_ENV`,
  which selects `config.<profile>.toml` files and gates tasks via `require_profile`. Listing a
  profile *is* the consent — there are no capability prompts and no auto-detection files.
- **One key, one file.** No `[dotfiles]` target, repo path, tool, var or task may be declared twice
  in committed config; `scripts/lint-config.py` enforces it. The machine's own `config.local.toml`
  and `config.<profile>.local.toml` may override.
- **Tools are locked.** `latest` in the config, the version in `mise/mise*.lock`. After adding a tool
  run `mise run update:tools --no-bump`, or the lint fails. Never declare `[tools]` in `conf.d`: they
  would land in the public lockfile.
- **mise's own config is self-managed.** `mise/config.toml` declares the `[dotfiles]` entries
  that link itself and its profile siblings into `~/.config/mise/`, which stays a **real
  directory**. Adding a profile file and running `mise bootstrap dotfiles apply` links it.
- **Essential steps are strict, the rest is isolated.** A `{ task = "x" }` member of
  `[tasks.bootstrap].run` that exits non-zero kills every later member, so only what every machine
  needs is one. Everything else is an argument of `setup:optional`, which continues past failures and
  exits 1 at the end. Anything environmental uses `skip` (warn + exit 0).
- **Optional installs are tasks, never `[bootstrap.packages]`.** A package apt cannot resolve
  fails the whole packages step — before dotfiles, tools and the tail. Still true with
  2026.9.x `pre-packages` repo files, re-measured on 9.15 (`mise_behaviours.md` 44).
- **Upgrades are opt-in.** First install is unattended; replacing an installed app's binary
  needs `--update`. A routine bootstrap never swaps a running program underneath you.
- **Write `mise bootstrap dotfiles ...`.** 2026.8.16 deprecated the top-level `mise dotfiles`;
  2026.9.8 reversed that — `mise dotfiles`, its alias `mise dot` and `mise bootstrap dotfiles`
  are now equal spellings. Every call site here uses the bootstrap one; keep it consistent.
- **Removal is unapply-first.** `unapply` reads the **live** config, so deleting the entry first
  leaves it nothing to unapply: the links survive with their sources intact, which means they are
  not dangling and `mise run cleanup` cannot see them either. mise does prune a `symlink-each`
  link by itself when the *source file* goes away — that half is handled. A deselected
  *profile* is the easy case: its file is still there, so `mise bootstrap unapply <profile>`
  (mise ≥ 2026.9.13; `setup:profiles` offers it) removes what it deployed.
- **Anything that backs up `differs` targets must skip `mode: "permissions"`.** `~/.ssh` and
  `~/.gnupg` are permissions-only `[dotfiles]` entries; a drifted mode reports `differs`, and
  moving that "conflict" aside would move the whole directory, keys included. `symlink-each`
  directories hold the machine's own files too. Use `scripts/dotfiles-targets.py`, which handles
  both.
- **`git config --global` is safe, as long as `~/.gitconfig` exists.** Shared git settings are
  `home/.config/git/config`, linked at `~/.config/git/config`; `~/.gitconfig` is a machine-local
  file seeded once, and `--global` writes there. If it is missing, `--global` writes through the
  link into this repo — `mise doctor project` checks. Identity still goes in
  `~/.gitconfig.identity` (companion repo), signing in `~/.gitconfig.local`.
- **No shell exports a GitHub token.** mise asks `gh` (`github.credential_command`), git uses gh's
  credential helper, `lib/github.sh` calls `gh auth token`. Anything else: `with-gh-token <command>`.
- **Never `--force` / `--force-dotfiles`.** mise suggests it on conflicts; on the
  self-management entries it overwrites the repo's own config with symlink loops.
- **Private data lives in a companion repo** (`~/.dotfiles-custom-mise`), linked in as a
  `conf.d` drop-in plus one `config.<profile>.local.toml` per profile that needs one. All Claude
  Code config lives there, `~/.claude-2` (`claude2`) included. Contract: `CUSTOM.md`.

Details and the evidence behind each: `.claude/docs/architectural_patterns.md`.

## Additional documentation

- [Architectural patterns](.claude/docs/architectural_patterns.md) — profiles, self-management,
  the task chain, deployment modes, the companion repo
- [mise behaviours](.claude/docs/mise_behaviours.md) — **read before designing anything**:
  sandbox-verified quirks that constrain this repo, with the traps spelled out
- [Task reference](.claude/docs/task_reference.md) — every task, what it owns, when it runs
- [Troubleshooting](.claude/docs/troubleshooting.md) — the failure modes real machines hit
- [README.md](README.md) — user-facing overview and the profile table
- [CUSTOM.md](CUSTOM.md) — the private companion repo contract

## Working with Claude

**Before starting any non-trivial task**, create a task list with `TaskCreate` and keep it
current (`in_progress` when you start, `completed` when done).

**Read before you design.** This feature set is newer than any model's training data, so do not
design or debug from recall.

The upstream mise documentation is vendored at `docs/upstream/`, but it is **gitignored and not
committed — on a fresh clone that directory does not exist**. Populate it first:

```bash
docs/fetch.sh                      # or: MISE_DOCS_REF=main docs/fetch.sh
```

It fetches the docs of the installed mise version. Re-run it on a version bump.

The pages worth reading before touching config: `bootstrap.md`, `dotfiles.md`, `configuration.md`,
`configuration/environments.md`, `configuration/settings.md`, `templates.md`,
`tasks/task-configuration.md`, `bootstrap/{repos,shell,systemd}.md` and
`bootstrap/packages/{index,apt,plugins}.md`, `dev-tools/mise-lock.md`. The 2026.8.x resource sections have their own pages —
`bootstrap/{files,accounts,services,firewall,compose,secrets,remote}.md` — of which
`files.md` and `accounts.md` are the two this repo actually uses.

**`mise <cmd> --help` on the installed binary is authoritative where the docs and the behaviour
disagree** — and they have disagreed, more than once (documented subcommands that don't exist,
settings that are silently capped). `.claude/docs/mise_behaviours.md` is the accumulated record
of those disagreements; read it before designing anything.

**Never test against the real `$HOME`.** Use `sandbox/mkhome.sh`, or stub `sudo`/`apt-get`/`curl`
on `PATH` for anything privileged. A hand-rolled sandbox must live under `/tmp` — mise resolves
`<ancestor>/.config/mise/config.toml` from the cwd regardless of `$HOME`, so a fake home under
the real one is silently contaminated by the machine's own config.

**Run it twice.** Idempotency bugs are invisible on a single run.

**Before committing or pushing anything, run `mise run repo:lint`.** It runs the config lint
(repo mode; `--live` is run by `install.sh` and `setup:custom-hookup`), python syntax, ruff,
`tests/test_scripts.py`, `mise tasks validate`, the lockfile check, `shellcheck --severity=warning`,
`shfmt -i 4 -ci -bn`, `bash -n` and `zsh -n`. CI's lint job runs the same task. **Never push without a clean run.** If a lint objects to a message
containing literal tokens (a `~/...` meant as display text), suppress it with an inline
`# shellcheck disable=<code>` naming the rule and saying why — don't rewrite the message.

**Commit straight to `main`. Never create a branch unless you are explicitly told to.** This is a
single-maintainer dotfiles repo with no PR workflow, so a feature branch is pure friction — it
has to be merged and deleted again before anything is usable. The default "branch before
committing to the default branch" habit does not apply here. Still commit only when asked, and
still never push without a clean `mise run repo:lint`.

**Adding a profile** means five touchpoints, not one: `mise/config.<name>.toml` (only if it
declares something — a task-only profile like `veracrypt` needs no file), `KNOWN_PROFILES` in
`install.sh` (the lint fails otherwise, and `install.sh` would silently drop the name), the list
in `mise/miserc.example.toml`, the README profile table, and ideally a CI sandbox matrix arm.

**Always include a final task: "Update docs if needed."** When you reach it, consider whether
the change affects `CLAUDE.md`, `.claude/docs/*`, `README.md` or `CUSTOM.md`.
**Ask before modifying any documentation file.** Do not update docs silently.
