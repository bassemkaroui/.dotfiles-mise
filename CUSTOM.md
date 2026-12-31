# The companion repo — private config that must not live here

This repo is meant to be shareable. Some configuration is not: git identity, ssh
host names and ports, work tooling, a machine's extension manifest, Claude Code's
configuration. Those live in
a second, private repo that this one *loads* but never contains.

The companion is **data, not a program**. It ships no installer, no tasks and no
bootstrap logic — just files plus one small config file that says where they go,
and which may also carry plain settings as `[env]`.

```
~/.dotfiles-custom-mise/
├── mise/config.custom.toml   # [dotfiles] entries (explicit absolute sources), [env] settings
├── mise/config.<profile>.local.toml   # optional: entries for one profile only
├── home/                     # the private files those entries point at
└── templates/                # *.tmpl sources for template-mode entries
```

## How it is wired

`mise/config.custom.toml` is symlinked to `~/.config/mise/conf.d/50-custom.toml`,
where mise loads it alongside this repo's config. Two things create the link:

| Where | When | Why both |
|---|---|---|
| `install.sh` | the clone already exists | the companion's entries are then covered by the lint and the **conflict backup**, which run before `mise bootstrap` |
| `setup:custom-hookup` | first step of the task chain | the fresh machine, where that task *clones* the companion. It does the same lint and backup |

`setup:custom-hookup` also clones the companion when it is missing, deriving the
URL from this repo's `origin` by naming convention
(`…/.dotfiles-mise.git` → `…/.dotfiles-custom-mise.git`), or from
`$DOTFILES_CUSTOM_MISE_URL`. A failed clone is an info line, never an error —
most people using this repo will not have one.

## The four rules

Each of these is a way to break **every** machine, not just the companion:

1. **Every entry declares an explicit, absolute `source`.** A relative source in
   a `conf.d` drop-in resolves against `~/.config/mise/conf.d/`, not against the
   companion; a *sourceless* entry mirrors this repo's `dotfiles.root` and would
   silently look for the file in `~/.dotfiles-mise/home/`. This applies to
   `[bootstrap.files]` too, should the companion ever declare one — same
   resolution, worse failure: `mise bootstrap files status` dies outright rather
   than reporting one bad entry, taking dotfiles and tools with it. Inline `content` sidesteps it entirely. `lint-config.py --live`
   checks both namespaces.
2. **Never declare `settings.dotfiles.root`, and never declare a key this repo
   declares.** `scripts/lint-config.py --live` enforces this; both `install.sh` and
   `setup:custom-hookup` run it, and *remove the link again* if the companion's
   own files fail. (Your machine's `config.local.toml` may override; the companion
   may not.)
3. **Every source must exist whenever the config file is loaded.** A missing
   explicit source aborts the **entire** `mise bootstrap dotfiles apply` — this repo's entries
   included, machine-wide. The reverse is harmless: if the companion clone is
   deleted outright, mise just omits the dangling drop-in and everything else
   applies. The dangerous state is *drop-in present, source missing*.
4. **The clone must live at `~/.dotfiles-custom-mise`.** `source` is **not**
   templated (`{{ env.X }}` is used as a literal path segment — verified again
   on mise 2026.8.16 with the `config_source` variable, and on 2026.9.14 with
   `{{ config_root }}`), so
   the absolute paths inside `config.custom.toml` cannot follow the clone
   elsewhere. `$DOTFILES_CUSTOM_MISE_DIR` moves where the *task* looks; it does
   not rewrite the sources, so a non-default location needs those paths edited
   to match.

No `[bootstrap.*]` or `[tasks]` in the companion: those belong here, where they are
linted and reviewed. No `[tools]` in `config.custom.toml` either: mise would record
them in this repo's public `mise.lock`. A private tool goes in a
`config.<profile>.local.toml`, which gets a lockfile of its own. `[env]` is fine, since it is data. Its keys are
collision-linted like everything else, so a variable is declared in one file only.

It may **not** declare a `[dotfiles]` target under `~/.config/mise/`. `lint-config.py
--live` reserves every `~/.config/mise/**` target for this repo's `config.toml`
(self-management), and `setup:custom-hookup` answers a violation by unlinking the
whole drop-in (it happened, 2026-09-28). Per-profile files are linked there by
`install.sh` and the task instead; see the next section.

One exception is worth knowing about but is **not** taken today: `[bootstrap.users]`
needs a literal user name (mise rejects `[bootstrap.users."{{ env.USER }}"]`), so
the companion is the only place that *could* declare this machine's group
membership or login shell. It stays in `setup:cosmic` and
`setup:login-shell-fallback` because the accounts step runs first and fails closed: on a machine where the membership is genuinely missing — the only
machine where the declaration would do anything — an unattended run would abort
before packages, dotfiles and tools. See `.claude/docs/mise_behaviours.md` 32.

## Entries for one profile only

Put them in `mise/config.<profile>.local.toml`, next to `config.custom.toml`.
Both entry points link it to `~/.config/mise/` under the same name; mise loads it
only while the profile is selected, and `mise bootstrap unapply <profile>` (which
`setup:profiles` offers) removes what it deployed. The four rules apply to it too.

Two alternatives were measured on 2026.12.22 and don't work: a dotted
`conf.d/50-custom.<profile>.toml` loads on every machine, and an entry with
`variants` is gated but `unapply` finds nothing to remove.

## Claude Code

`~/.claude/*` is declared in `config.custom.toml` and `~/.claude-2/*` in
`config.claude2.local.toml`, from the same `home/.claude/` files. Claude Code writes
`settings.json` through the link, so what you change in the app shows up as a diff
in the companion, private, to commit when you like. `commands/`, `skills/` and
`agents/` are `symlink-each` with `manifest = "git"`: `git add` a new file or it does
not deploy.

## Adding a file

```bash
cp ~/.config/something/private.toml ~/.dotfiles-custom-mise/home/.config/something/private.toml
$EDITOR ~/.dotfiles-custom-mise/mise/config.custom.toml   # one line
mise run setup:custom-hookup
```

That is the whole workflow.

## Device variants

A file that differs per machine is **one** template branching on the profiles in
`~/.config/mise/miserc.toml`:

```toml
"~/.ssh/config" = { source = "~/.dotfiles-custom-mise/templates/ssh_config.tmpl", mode = "template" }
```

```jinja
{% if mise_env is defined and "laptop" in mise_env %}
…laptop hosts…
{% elif mise_env is defined and "desktop" in mise_env %}
…desktop hosts…
{% else %}
…the tag-default equivalent…
{% endif %}
```

**The `mise_env is defined` guard is mandatory, not decoration.** On a machine
that selected no profiles — `env = []`, the shipped default — `mise_env` is
*undefined*, not an empty array, and `"laptop" in mise_env` on undefined is a
hard render error (`` `in` cannot be used on a container of type `undefined` ``).
A template that fails to render aborts the **entire** `mise bootstrap dotfiles apply` —
every other dotfile with it, machine-wide (verified 2026-07-22). Guard every
`in mise_env` test.

`templates/ssh_config.tmpl.example` in this repo documents the mechanism.

A **setting** that differs per profile uses the same test inside an `[env]` value
of `config.custom.toml`, with the same mandatory guard:

```toml
[env]
NEXTCLOUD_DATADIR = "{% if mise_env is defined and 'laptop' in mise_env %}/mnt/Data/nextcloud{% endif %}"
```

Where the condition does not match, the variable is set to **`""`, not unset**
(measured on 2026.9.15). Whatever consumes it must treat empty as absent;
`install:nextcloud-aio` does so for this one (`mise_behaviours.md` 47).

> **Template mode overwrites a pre-existing real file silently** — no error, no
> backup, where `mode = "symlink"` refuses. Both entry points therefore back up
> first, keyed on `config.custom.toml`'s own target list (via
> `scripts/dotfiles-targets.py`) rather than on `mise bootstrap dotfiles status`, whose
> view of a just-created drop-in proved unreliable. **If that list cannot be
> read — no `python3`, or Python < 3.11 without `tomli` — neither entry point
> applies anything at all**: an unprotected apply is worse than an unapplied
> companion.
>
> `chmod 600` on the template is necessary but *not sufficient*: git records
> only the executable bit, so a template committed 0600 arrives from a clone at
> 0664 and the rendered file inherits that. Declare the mode on the entry
> instead (mise ≥ 2026.9.13), and mise renders it 0600 whatever the source's
> mode, reporting drift as `differs (permissions differ)`:
>
> ```toml
> "~/.ssh/config" = { source = "~/.dotfiles-custom-mise/templates/ssh_config.tmpl", mode = "template", permissions = "0600" }
> ```
>
> Measured: a 0664 source rendered 0600, and a second apply was a no-op.
> `setup:custom-hookup` still tightens `~/.ssh/*` template *sources* to 0600
> for companions that don't declare it. `~/.ssh` itself is 0700 by this repo's
> own permissions-only entry, applied in the same run that creates it.
>
> `permissions` works only on `copy`/`template` entries or inline `content` —
> on a `symlink` mise drops the entry with a warning, which `lint-config.py
> --live` reports. Never declare a permissions-only `"~/.ssh"` here: this repo
> owns that key.

## Your git identity goes here

Name and email live in `~/.gitconfig.identity` — a file this companion repo
owns and deploys — pulled into your config by an `[include]` at the end of the
main repo's `~/.config/git/config`. Set them by editing that file:

```toml
# ~/.dotfiles-custom-mise/home/.gitconfig.identity
[user]
	name = Your Name
	email = you@example.com
```

then `mise run setup:custom-hookup` (or just `mise bootstrap dotfiles apply`).

`git config --global` writes `~/.gitconfig`, a machine-local file that git reads
**after** the shared config, so a `user.email` set there overrides this one on that
machine. Signing config works the same way as identity, through `~/.gitconfig.local`
(written by `setup:git-signing`).

## If you don't have a companion repo

Nothing to do. Every machine works without one: `~/.config/git/config` ends with
`[include]`s that git ignores when the files are absent, and
`setup:custom-hookup` prints one line and exits 0. Claude Code is then yours to
configure by hand, and the `claude2` profile deploys nothing.
