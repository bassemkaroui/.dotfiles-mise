#!/usr/bin/env python3
"""Print the `[dotfiles]` target keys declared in a mise config file.

Used by install.sh and mise/tasks/setup/custom-hookup to decide what to back up
BEFORE an apply.

Two inputs: a config file (the companion's, on the run that first links it), or
with --from-status the output of `mise bootstrap dotfiles status --json` on
stdin, which prints only the entries that `differ`. Unusable JSON prints nothing
and exits 0: that pass is best-effort and bootstrap reports the real problem.

A `symlink-each` target is a directory that also holds the machine's own files
(~/.claude/skills/synced, say), so the directory is never printed; the files its
source would link into it are, since a real file in one of those places is the
conflict.

Why a config file rather than `mise bootstrap dotfiles status --json`: the status view of a
drop-in that was created moments earlier proved unreliable — in repeated
sandbox runs it omitted the new entries while the `mise bootstrap dotfiles apply` immediately
afterwards honoured them. The entry that gets missed is the template-mode
`~/.ssh/config`, and template mode replaces a pre-existing real file with no
error and no backup. Reading the file we just linked has no such
race.

With --with-source it prints `target<TAB>source` instead, which the caller uses
to fix up source permissions (git records no file modes, so a template
committed 0600 arrives from a clone at 0664 — and template mode gives the
rendered file the source's mode).

Permissions-only entries (`"~/.ssh" = { permissions = "0700" }`, mise
2026.9.13) are NOT printed. They write no content — mise only chmods a target
that already exists — so they are never something to back up, and every caller
of this script backs up what it prints: listing `~/.ssh` would move the whole
directory, keys included, to `~/.ssh.pre-mise.bak`.

Exit codes are meaningful, because "this config declares nothing" and "I could
not read it" must not look alike to a caller that is about to overwrite files:

    0  targets printed (possibly none)
    3  no TOML parser available (Python < 3.11 without `tomli`)
    4  the file is missing or malformed
"""

import json
import os
import sys

try:
    import tomllib
except ModuleNotFoundError:  # Python < 3.11 (Ubuntu 22.04)
    try:
        import tomli as tomllib  # type: ignore[no-redef]
    except ModuleNotFoundError:
        print(
            "dotfiles-targets: needs Python 3.11+ (tomllib) or the `tomli` package",
            file=sys.stderr,
        )
        sys.exit(3)


def is_permissions_only(value: object) -> bool:
    """An entry that only manages a target's mode: no source, content or mode.

    Matches what mise reports as `mode: "permissions"` in `status --json`.
    """
    return (
        isinstance(value, dict)
        and "permissions" in value
        and not any(k in value for k in ("source", "content", "mode"))
    )


def backup_paths(target: str, mode: object, source: object) -> list[str]:
    """The paths an apply of this entry could collide with (see the module docstring)."""
    if mode != "symlink-each":
        return [target]
    if not isinstance(source, str):
        return []
    root = os.path.expanduser(source)
    return sorted(
        os.path.join(target, os.path.relpath(os.path.join(base, name), root))
        for base, _, names in os.walk(root)
        for name in names
    )


def from_status() -> int:
    try:
        data = json.loads(sys.stdin.read())
    except json.JSONDecodeError:
        return 0
    for f in (data.get("files") or []) if isinstance(data, dict) else []:
        # Any mode that differs, except permissions-only: mise only chmods that
        # one, and its target is a whole directory. Backing up a drifted ~/.ssh
        # would move it aside, keys included.
        if not isinstance(f, dict) or f.get("state") != "differs" or f.get("mode") == "permissions":
            continue
        # "~" is the root of a dotfile group: its entries are listed separately.
        if f.get("target") and f["target"] != "~":
            print("\n".join(backup_paths(f["target"], f.get("mode"), f.get("source"))))
    return 0


def main() -> int:
    args = sys.argv[1:]
    if args == ["--from-status"]:
        return from_status()
    with_source = "--with-source" in args
    args = [a for a in args if a != "--with-source"]
    if len(args) != 1:
        print(f"usage: {sys.argv[0]} [--with-source] <config.toml> | --from-status", file=sys.stderr)
        return 4
    try:
        with open(args[0], "rb") as f:
            data = tomllib.load(f)
    except (OSError, tomllib.TOMLDecodeError) as e:
        print(f"dotfiles-targets: cannot read {args[0]}: {e}", file=sys.stderr)
        return 4
    entries = dict(data.get("dotfiles") or {})
    for group in (data.get("dotfile_groups") or {}).values():
        entries.update(group.get("entries") or {})
    for target, value in entries.items():
        if is_permissions_only(value):
            continue
        # mise accepts both the dict form and the `target = "source"` shorthand.
        source = value.get("source") if isinstance(value, dict) else value
        if not with_source:
            mode = value.get("mode") if isinstance(value, dict) else None
            for path in backup_paths(target, mode, source):
                print(path)
            continue
        print(f"{target}\t{source}" if isinstance(source, str) else f"{target}\t")
    return 0


if __name__ == "__main__":
    sys.exit(main())
