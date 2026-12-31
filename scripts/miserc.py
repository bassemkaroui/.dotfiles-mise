#!/usr/bin/env python3
"""Read or replace the profile list (`env`) in a miserc.toml.

    miserc.py get FILE                 one profile per line (none if FILE is absent)
    miserc.py set FILE [PROFILE...]    replace `env`, keep everything else

`env` is ordinary TOML: it may span lines, use single quotes or carry comments.
A line-based edit of a multi-line array leaves half of it behind, and mise then
refuses every command on the machine, so `set` replaces the whole value and
checks the result parses to exactly what was asked for before it is moved into
place. Exit 1 with a message, and FILE untouched, on anything it cannot handle.
"""

import json
import os
import re
import sys
import tempfile

try:
    import tomllib
except ModuleNotFoundError:  # Python < 3.11
    try:
        import tomli as tomllib
    except ModuleNotFoundError:
        sys.exit("miserc.py: needs Python >= 3.11, or python3-tomli")

ENV_KEY = re.compile(r"""^\s*(?:env|"env"|'env')\s*=""")
TABLE = re.compile(r"^\s*\[")
HEADER = "# Per-machine profile selection — see miserc.example.toml\n"


def read(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return fh.read()
    except FileNotFoundError:
        return None


def profiles(text):
    env = tomllib.loads(text).get("env", [])
    if isinstance(env, str):
        env = env.split(",")
    if not isinstance(env, list) or not all(isinstance(p, str) for p in env):
        raise ValueError("`env` is not a list of strings")
    return [p.strip() for p in env if p.strip()]


def env_span(lines):
    """(start, end) line range of the top-level `env` assignment, or None."""
    for start, line in enumerate(lines):
        if ENV_KEY.match(line):
            for end in range(start + 1, len(lines) + 1):
                try:
                    tomllib.loads("".join(lines[start:end]))
                except tomllib.TOMLDecodeError:
                    continue
                return start, end
            return None
        if TABLE.match(line):
            return None
    return None


def replace(text, wanted):
    # json.dumps yields a valid TOML basic string for any profile name.
    new = "env = [" + ", ".join(json.dumps(p) for p in wanted) + "]\n"
    if text is None:
        return HEADER + new
    lines = text.splitlines(keepends=True)
    span = env_span(lines)
    if span:
        lines[span[0] : span[1]] = [new]
    elif "env" in tomllib.loads(text):
        raise ValueError("cannot locate the `env` value — edit it by hand")
    else:
        # Before everything else: after a [table] header it would belong to it.
        lines.insert(0, new)
    return "".join(lines)


def write(path, text):
    # Follow a link, so a miserc.toml kept elsewhere is edited, not replaced.
    path = os.path.realpath(path)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    mode = os.stat(path).st_mode & 0o777 if os.path.exists(path) else 0o644
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".miserc.toml.")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(text)
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        os.unlink(tmp)
        raise


def main(argv):
    if len(argv) < 3 or argv[1] not in ("get", "set") or (argv[1] == "get" and len(argv) > 3):
        sys.exit(__doc__)
    path = argv[2]
    try:
        text = read(path)
        if argv[1] == "get":
            for name in profiles(text or ""):
                print(name)
            return
        wanted = argv[3:]
        new = replace(text, wanted)
        before = {k: v for k, v in tomllib.loads(text or "").items() if k != "env"}
        after = {k: v for k, v in tomllib.loads(new).items() if k != "env"}
        if profiles(new) != wanted or before != after:
            raise ValueError("the edit would change more than `env` — edit it by hand")
        write(path, new)
    except (OSError, ValueError) as err:  # TOMLDecodeError is a ValueError
        sys.exit(f"miserc.py: {path}: {err}")


if __name__ == "__main__":
    main(sys.argv)
