#!/usr/bin/env python3
"""Tests for the scripts and task helpers. Run: python3 tests/test_scripts.py

Everything happens in temporary directories, with a stub `curl` in front of the
real one, so there is no network access and nothing outside them is touched.
"""

import hashlib
import json
import os
import shutil
import subprocess
import tempfile
import time
import unittest

REPO = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
TASKS = os.path.join(REPO, "mise/tasks")


class Case(unittest.TestCase):
    def setUp(self):
        self.home = tempfile.mkdtemp(prefix="dfm-", dir="/tmp")
        self.addCleanup(shutil.rmtree, self.home, ignore_errors=True)
        self.bin = os.path.join(self.home, "bin")
        os.mkdir(self.bin)
        self.env = {"HOME": self.home, "PATH": f"{self.bin}:/usr/bin:/bin", "LANG": "C.UTF-8"}

    def path(self, *parts):
        return os.path.join(self.home, *parts)

    def write(self, name, text, mode=0o644):
        path = self.path(name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)
        os.chmod(path, mode)
        return path

    def run_cmd(self, *cmd, **env):
        return subprocess.run(
            cmd, env={**self.env, **env}, capture_output=True, text=True, cwd=self.home, check=False,
            stdin=subprocess.DEVNULL,
        )  # fmt: skip


class Miserc(Case):
    def edit(self, text, *profiles):
        path = self.write("miserc.toml", text)
        result = self.run_cmd("python3", f"{REPO}/scripts/miserc.py", "set", path, *profiles)
        with open(path, encoding="utf-8") as f:
            return result.returncode, f.read()

    def test_multiline_env_is_replaced_whole(self):
        text = '# mine\nenv = [\n  "dev", # was "gnome"\n  \'work\',\n]\n[settings]\nx = 1\n'
        self.assertEqual(self.edit(text, "yazi"), (0, '# mine\nenv = ["yazi"]\n[settings]\nx = 1\n'))

    def test_env_is_added_before_tables(self):
        self.assertEqual(self.edit("[settings]\nx = 1\n", "dev"), (0, 'env = ["dev"]\n[settings]\nx = 1\n'))

    def test_invalid_file_is_left_alone(self):
        broken = 'env = ["dev"\n'
        self.assertEqual(self.edit(broken, "yazi"), (1, broken))

    def test_get_reads_every_quoting_style(self):
        path = self.write("miserc.toml", "env = ['a', \"b\"] # \"c\"\n")
        out = self.run_cmd("python3", f"{REPO}/scripts/miserc.py", "get", path)
        self.assertEqual(out.stdout, "a\nb\n")


class Github(Case):
    """lib/github.sh against canned API answers."""

    BODY = b"\x7fELF fake appimage"

    def release(self, tag, names, sha=None, **extra):
        sha = sha or hashlib.sha256(self.BODY).hexdigest()
        assets = [
            {"name": n, "browser_download_url": f"https://dl.invalid/{n}", "digest": f"sha256:{sha}"} for n in names
        ]
        return {"tag_name": tag, "draft": False, "prerelease": False, "assets": assets, **extra}

    def install(self, api, token=""):
        self.write("api", api)
        with open(self.path("body"), "wb") as f:
            f.write(self.BODY)
        # A request with a token gets a 401, as with an expired one.
        self.write(
            "bin/curl",
            '#!/bin/bash\necho "$*" >>"$HOME/curl.log"\nout=\n'
            'for ((i = 1; i <= $#; i++)); do\n  [[ "${!i}" == -H ]] && exit 22\n'
            '  [[ "${!i}" == -o ]] && { j=$((i + 1)); out="${!j}"; }\ndone\n'
            'case "$*" in *api.github.com*) cat "$HOME/api" ;; *) cp "$HOME/body" "$out" ;; esac\n',
            0o755,
        )
        script = (
            f'TASK_NAME=t; source "{TASKS}/lib/profile.sh"; source "{TASKS}/lib/github.sh"; set -eo pipefail\n'
            'gh_find o/r "App-[0-9.]+\\.AppImage"; install_appimage "$GH_TAG" "$HOME/opt/app"\n'
        )
        result = self.run_cmd("bash", "-c", script, GITHUB_TOKEN=token)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        leftovers = [f for f in os.listdir(self.path("opt")) if f != "app"] if os.path.isdir(self.path("opt")) else []
        self.assertEqual(leftovers, [])
        return os.path.exists(self.path("opt/app")), result.stdout

    def test_pretty_and_compact_json(self):
        api = [self.release("v2", ["App-2.0.AppImage", "App-2.0.AppImage.zsync"])]
        for indent in (2, None):
            with self.subTest(indent=indent):
                installed, out = self.install(json.dumps(api, indent=indent))
                self.assertTrue(installed)
                self.assertIn("Installed v2", out)

    def test_skips_prereleases_and_releases_without_the_asset(self):
        api = [
            self.release("tip", ["App-4.0.AppImage"], prerelease=True),
            self.release("v3", ["App-3.0.deb"]),
            self.release("v2", ["App-2.0.AppImage"]),
        ]
        self.assertIn("Installed v2", self.install(json.dumps(api))[1])

    def test_wrong_checksum_is_not_installed(self):
        installed, out = self.install(json.dumps([self.release("v2", ["App-2.0.AppImage"], sha="0" * 64)]))
        self.assertFalse(installed)
        self.assertIn("does not match", out)

    def test_not_a_release_list(self):
        for body in ("<html>portal</html>", "", '{"message": "rate limited"}', '[{"tag_name"'):
            with self.subTest(body=body):
                self.assertFalse(self.install(body)[0])

    def test_expired_token_falls_back_and_stays_out_of_argv(self):
        installed, _ = self.install(json.dumps([self.release("v2", ["App-2.0.AppImage"])]), token="sekret")
        self.assertTrue(installed)
        with open(self.path("curl.log"), encoding="utf-8") as f:
            self.assertNotIn("sekret", f.read())


class LiveLint(Case):
    def lint(self, files, *args):
        for name, text in files.items():
            self.write(f".config/mise/{name}", text)
        return self.run_cmd("python3", f"{REPO}/scripts/lint-config.py", "--live", *args)

    def test_local_file_may_override(self):
        result = self.lint({"config.local.toml": '[tools]\nnode = "22"\n'})
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("override: [tools] 'node'", result.stdout)

    def test_drop_in_may_not(self):
        for name, body in {
            "tool": '[tools]\nnode = "22"\n',
            "tool for the public lockfile": '[tools]\nshfmt = "latest"\n',
            "absolute path": f'[dotfiles]\n"{self.home}/.zshrc" = {{ source = "/etc/hostname" }}\n',
            "trailing slash": '[dotfiles]\n"~/.zshrc/" = { source = "/etc/hostname" }\n',
            "group entry": '[dotfile_groups.g]\nexclude = ["/*"]\n[dotfile_groups.g.entries]\n'
            '"~/.zshrc" = { source = "/etc/hostname" }\n',
            "walking group": "[dotfile_groups.g]\n",
            "login shell": '[bootstrap.user]\nlogin_shell = "/bin/zsh"\n',
            "missing source": '[dotfiles]\n"~/.x" = "/nope"\n',
        }.items():
            with self.subTest(name):
                self.assertEqual(self.lint({"conf.d/60.toml": body}).returncode, 1)

    def test_owner_is_blamed_only_for_its_own_files(self):
        self.write("companion/c.toml", '[env]\nA = "1"\n')
        os.makedirs(self.path(".config/mise/conf.d"))
        os.symlink(self.path("companion/c.toml"), self.path(".config/mise/conf.d/50.toml"))
        bad = {"conf.d/60.toml": '[tools]\nnode = "22"\n'}
        self.assertEqual(self.lint(bad, "--owner", self.path("companion")).returncode, 4)
        self.write("companion/c.toml", '[tools]\nnode = "22"\n')
        self.assertEqual(self.lint({}, "--owner", self.path("companion")).returncode, 1)


@unittest.skipUnless(shutil.which("gpg"), "gpg is not installed")
class GpgExtend(Case):
    def setUp(self):
        super().setUp()
        os.mkdir(self.path("gnupg"), 0o700)
        self.env["GNUPGHOME"] = self.path("gnupg")
        self.addCleanup(self.run_cmd, "gpgconf", "--kill", "all")
        self.write("gnupg/gpg.conf", "pinentry-mode loopback\npassphrase ''\nbatch\n")
        old = ("--faked-system-time", "20250101T000000")
        self.gpg(*old, "--quick-gen-key", "t <t@example.invalid>", "ed25519", "cert", "20y")
        self.fpr = next(row[9] for row in self.rows() if row[0] == "fpr")
        self.gpg(*old, "--quick-add-key", self.fpr, "ed25519", "sign", "30d")

    def gpg(self, *args):
        result = self.run_cmd("gpg", "--passphrase", "", *args)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout

    def rows(self):
        return [line.split(":") for line in self.gpg("--list-keys", "--with-colons").splitlines()]

    def test_expired_subkey_is_extended(self):
        task = f"{TASKS}/gpg/extend-expiry"
        refused = self.run_cmd(task, usage_period="1y", usage_yes="true")
        self.assertEqual(refused.returncode, 1, "shortened a 20y key under --yes")
        for period in ("30", "08", "20260101T000000"):  # days without a unit; a form only gpg reads
            refused = self.run_cmd(task, usage_period=period, usage_yes="true")
            self.assertEqual(refused.returncode, 1, f"accepted --period {period}")
            self.assertRegex(refused.stdout + refused.stderr, "Refusing under --yes|Cannot tell when")
        result = self.run_cmd(task, usage_period="1y", usage_yes="true", usage_allow_shorten="true")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        expiries = [int(row[6]) for row in self.rows() if row[0] in ("pub", "sub")]
        self.assertEqual(len(expiries), 2)
        for expiry in expiries:
            self.assertAlmostEqual(expiry, time.time() + 365 * 86400, delta=90000)

    def test_broken_gpg_is_not_an_empty_keyring(self):
        self.write("gnupg/gpg.conf", "no-such-option\n")
        self.assertEqual(self.run_cmd(f"{TASKS}/gpg/check-expiry", usage_strict="true").returncode, 1)


class GnomeExtensions(Case):
    def test_second_run_before_the_shell_restart(self):
        """The shell doesn't know a new extension yet: don't install or restore it twice."""
        stubs = {
            "gnome-shell": "echo GNOME Shell 46.0",
            "gnome-extensions": """case "$1" in
                info|enable) exit 1 ;;
                install) echo install >>"$HOME/log"; mkdir -p "$HOME/.local/share/gnome-shell/extensions/a@b" ;;
            esac""",
            "curl": """case "$*" in *-o*) ;; *) echo '{"download_url":"/x"}' ;; esac""",
            "jq": "echo /x",
            "dconf": 'echo "$1" >>"$HOME/log"; [ "$1" != dump ] || echo original',
        }
        for name, body in stubs.items():
            with open(self.path("bin", name), "w") as f:
                f.write(f"#!/bin/sh\n{body}\n")
            os.chmod(self.path("bin", name), 0o755)
        data = self.path(".local/share/gnome-extensions")
        os.makedirs(data)
        for name, text in (("manifest.txt", "a@b\n"), ("extension-settings.dconf", "[/]\n")):
            with open(os.path.join(data, name), "w") as f:
                f.write(text)
        env = self.env | {"MISE_ENV": "gnome", "DBUS_SESSION_BUS_ADDRESS": "stub", "DOTFILES_MISE_REPO": REPO}
        for _ in range(2):
            r = subprocess.run(
                ["bash", f"{TASKS}/install/gnome-extensions"], env=env, capture_output=True, text=True
            )
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        with open(self.path("log")) as f:
            self.assertEqual(f.read().split(), ["install", "dump", "load"])
        self.assertIn("waiting for a GNOME Shell restart", r.stdout + r.stderr)


class Install(Case):
    """install.sh with a stub mise: the decisions around the bootstrap, not the bootstrap."""

    def setUp(self):
        super().setUp()
        os.symlink(REPO, self.path(".dotfiles-mise"))
        with open(os.path.join(REPO, "install.sh")) as f:
            version = next(ln for ln in f if ln.startswith("MISE_MIN_VERSION=")).split('"')[1]
        with open(self.path("bin", "mise"), "w") as f:
            f.write(
                f"""#!/bin/bash
case "$*" in
    --version) echo "{version} linux-x64" ;;
    "bootstrap dotfiles status --json") echo '{{"files":[{{"target":"~/.bashrc","mode":"symlink","state":"differs"}}]}}' ;;
    "bootstrap repos status --json") echo "{{\\"repos\\":[{{\\"path\\":\\"~/.tmux\\",\\"state\\":\\"${{REPO_STATE:-current}}\\"}}]}}" ;;
    "bootstrap --yes --skip-dirty") [[ -z "$APPLIES" ]] || echo new >"$HOME/.bashrc"; exit "${{RC:-0}}" ;;
esac
"""
            )
        os.chmod(self.path("bin", "mise"), 0o755)
        with open(self.path(".bashrc"), "w") as f:
            f.write("mine\n")

    def install(self, **env):
        return subprocess.run(
            [self.path(".dotfiles-mise", "install.sh")],
            env=self.env | {"APPLIES": ""} | env,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
        )

    def bashrc(self):
        with open(self.path(".bashrc")) as f:
            return f.read()

    def test_no_profiles_given(self):
        r = self.install(APPLIES="1")
        self.assertEqual(r.returncode, 0, r.stderr)
        with open(self.path(".config/mise/miserc.toml")) as f:
            self.assertIn("env = []", f.read())
        self.assertEqual(self.bashrc(), "new\n")
        self.assertTrue(os.path.exists(self.path(".bashrc.pre-mise.bak")))

    def test_failed_bootstrap_restores_files(self):
        r = self.install(RC="7")
        self.assertEqual(r.returncode, 7, r.stderr)
        self.assertEqual(self.bashrc(), "mine\n")

    def test_failed_after_dotfiles_keeps_the_new_file(self):
        self.assertEqual(self.install(RC="7", APPLIES="1").returncode, 7)
        self.assertEqual(self.bashrc(), "new\n")

    def test_wrong_clone_stops_before_moving_anything(self):
        self.assertEqual(self.install(REPO_STATE="conflict").returncode, 1)
        self.assertEqual(self.bashrc(), "mine\n")
        self.assertFalse(os.path.exists(self.path(".bashrc.pre-mise.bak")))

    def test_cleanup_sees_dangling_lockfiles(self):
        conf = self.path(".config/mise")
        os.makedirs(conf)
        os.symlink(self.path(".dotfiles-mise/mise/mise.gone.lock"), os.path.join(conf, "mise.gone.lock"))
        r = subprocess.run(
            ["bash", os.path.join(TASKS, "cleanup")],
            env=self.env | {"usage_check": "true"},
            capture_output=True,
            text=True,
        )
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("mise.gone.lock", r.stdout + r.stderr)


if __name__ == "__main__":
    unittest.main()
