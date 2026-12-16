"""Tests for the agent step of `jidoka upgrade` (src/jidoka/scripts/upgrade.sh).

Each test runs the script with stub brew, npm, dpkg-query, apt-get, sudo, id
and tmux first on PATH, in a temporary home. The stubs log what they were asked
to do, so the tests check which update ran and how, not the network.
"""

import os
import shutil
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent.parent / "src" / "jidoka" / "scripts" / "upgrade.sh"
AGENTS = ("claude", "codex", "muse", "agy")

STUBS = {
    "uv": "exit 0\n",
    "tmux": 'echo "no server running on /tmp/tmux-test" >&2\nexit 1\n',
    "python3": "exit 0\n",
    "id": 'if [ "$1" = -u ]; then echo "$T5_UID"; else exec /usr/bin/id "$@"; fi\n',
    "sudo": textwrap.dedent("""\
        [ "$1" = -n ] || { echo "sudo: stub only supports -n" >&2; exit 1; }
        shift
        echo "sudo -n $*" >> "$T5_LOG"
        [ "$T5_SUDO_OK" = 1 ] || { echo "sudo: a password is required" >&2; exit 1; }
        exec "$@"
        """),
    "brew": textwrap.dedent("""\
        if [ "$1" = --caskroom ]; then echo "$T5_CASKROOM"; exit 0; fi
        echo "brew $*" >> "$T5_LOG"
        sleep "$T5_SLEEP"
        case " $T5_FAIL " in *" brew:$3 "*) echo "boom: $3"; exit 1 ;; esac
        echo "brew-done $3" >> "$T5_LOG"
        """),
    "npm": textwrap.dedent("""\
        if [ "$1" = root ]; then echo "$T5_NPM_ROOT"; exit 0; fi
        echo "npm $*" >> "$T5_LOG"
        sleep "$T5_SLEEP"
        pkg=${3%@latest}
        case " $T5_FAIL " in *" npm:$pkg "*) echo "boom: $pkg"; exit 1 ;; esac
        echo "npm-done $pkg" >> "$T5_LOG"
        """),
    # Like dpkg-query -S: prints every recorded output line whose path contains the
    # pattern (a substring match, as dpkg does for patterns that are not exact).
    "dpkg-query": textwrap.dedent("""\
        [ "$1" = -S ] || exit 2
        found=1
        while IFS=$'\\t' read -r path text; do
          case "$path" in *"$2"*) printf '%s\\n' "$text"; found=0 ;; esac
        done < "$T5_DPKG_DB"
        exit $found
        """),
    "apt-get": textwrap.dedent("""\
        echo "apt-get DEBIAN_FRONTEND=$DEBIAN_FRONTEND $*" >> "$T5_LOG"
        sleep "$T5_SLEEP"
        for pkg; do :; done
        case " $T5_FAIL " in *" apt:$pkg "*) echo "E: boom $pkg"; exit 100 ;; esac
        echo "apt-done $pkg" >> "$T5_LOG"
        """),
}


def agent_script(name):
    """An agent CLI stub: --version, a native `update`, and logging for anything else."""
    return textwrap.dedent(f"""\
        if [ "$1" = --version ]; then cat "$T5_VERDIR/{name}"; exit 0; fi
        if [ "$1" = update ]; then
          echo "{name} update" >> "$T5_LOG"
          case " $T5_FAIL " in *" native:{name} "*) echo "boom: {name}"; exit 1 ;; esac
          echo 2.0 > "$T5_VERDIR/{name}"
          exit 0
        fi
        echo "{name} $*" >> "$T5_LOG"
        exit 0
        """)


class Sandbox:
    """A temporary home, caskroom, npm prefix and dpkg database for one test."""

    def __init__(self, test):
        self.root = Path(tempfile.mkdtemp(prefix="jidoka-upgrade-")).resolve()
        test.addCleanup(shutil.rmtree, self.root, True)
        self.stubs = self.root / "stubs"
        self.home = self.root / "home"
        self.caskroom = self.root / "caskroom"
        self.npm_root = self.root / "npm" / "lib" / "node_modules"
        self.verdir = self.root / "versions"
        self.log = self.root / "log"
        self.dpkg_db = self.root / "dpkg.db"
        self.bin_dirs = []
        for d in (self.stubs, self.home, self.caskroom, self.npm_root, self.verdir):
            d.mkdir(parents=True)
        for name, body in STUBS.items():
            self.write(self.stubs / name, "#!/bin/bash\n" + body)
        for agent in AGENTS:
            (self.verdir / agent).write_text("1.0\n")
        self.log.touch()
        self.dpkg_db.touch()
        self.uid = "501"
        self.sudo_ok = "0"
        self.fail = ""
        self.sleep = "0"
        self.muse_no_auto_update = "0"

    def write(self, path, text):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        path.chmod(0o755)

    def bin_dir(self):
        d = self.root / f"bin{len(self.bin_dirs)}"
        d.mkdir()
        self.bin_dirs.append(d)
        return d

    def agent(self, path, name):
        """A real agent executable at `path`, reporting itself as `name`."""
        self.write(path, "#!/bin/bash\n" + agent_script(name))
        return path

    def codex_standalone(self, release="0.177.4-aarch64-apple-darwin", manifest=True):
        """Upstream Codex standalone layout under HOME: launcher, current link, release."""
        packages = self.home / ".codex" / "packages" / "standalone"
        rel = packages / "releases" / release
        real = self.agent(rel / "bin" / "codex", "codex")
        if manifest:
            (rel / "codex-package.json").write_text("{}\n")
        os.symlink(rel, packages / "current")
        local_bin = self.home / ".local" / "bin"
        local_bin.mkdir(parents=True, exist_ok=True)
        if local_bin not in self.bin_dirs:
            self.bin_dirs.append(local_bin)
        os.symlink(packages / "current" / "bin" / "codex", local_bin / "codex")
        return real

    def muse_native(self):
        """Official Muse launcher layout with its versioned binary and state."""
        install_dir = self.home / ".local" / "bin"
        install_dir.mkdir(parents=True, exist_ok=True)
        if install_dir not in self.bin_dirs:
            self.bin_dirs.append(install_dir)
        version = "1.4.28-R4161.1"
        (install_dir / ".muse-version").write_text(version + "\n")
        self.write(install_dir / f"muse-bin-{version}", "#!/bin/bash\nexit 0\n")
        self.write(install_dir / "muse", textwrap.dedent("""\
            #!/usr/bin/env bash
            # Official launcher markers: MUSE_SYNC_UPDATE and MUSE_LAUNCHER_INSTALL
            # MUSE_NO_AUTO_UPDATE takes precedence over the synchronous update flag.
            if [ "${MUSE_NO_AUTO_UPDATE:-0}" = 1 ]; then
              if [ "${MUSE_SYNC_UPDATE:-0}" = 1 ]; then
                echo "muse update disabled" >> "$T5_LOG"
              fi
              if [ "$1" = --version ]; then cat "$T5_VERDIR/muse"; exit 0; fi
            fi
            if [ "${MUSE_SYNC_UPDATE:-0}" = 1 ]; then
              echo "muse synchronous update" >> "$T5_LOG"
              echo 2.0 > "$T5_VERDIR/muse"
              exit 0
            fi
            if [ "$1" = --version ]; then
              if [ "${MUSE_NO_AUTO_UPDATE:-0}" != 1 ]; then
                echo "muse background update" >> "$T5_LOG"
              fi
              cat "$T5_VERDIR/muse"
              exit 0
            fi
            exit 0
            """))

    def dpkg_text(self, path, text):
        """Record one dpkg-query -S output line for `path`."""
        with self.dpkg_db.open("a") as db:
            db.write(f"{path}\t{text}\n")

    def own_dpkg(self, path, owners):
        """Record `path` as owned by `owners` ("name" or "name:arch")."""
        self.dpkg_text(path, f"{owners}: {path}")

    def run(self, *args):
        env = {
            "PATH": os.pathsep.join([*map(str, self.bin_dirs), str(self.stubs), "/usr/bin", "/bin"]),
            "HOME": str(self.home),
            "T5_LOG": str(self.log),
            "T5_CASKROOM": str(self.caskroom),
            "T5_NPM_ROOT": str(self.npm_root),
            "T5_DPKG_DB": str(self.dpkg_db),
            "T5_VERDIR": str(self.verdir),
            "T5_UID": self.uid,
            "T5_SUDO_OK": self.sudo_ok,
            "T5_FAIL": self.fail,
            "T5_SLEEP": self.sleep,
            "MUSE_NO_AUTO_UPDATE": self.muse_no_auto_update,
        }
        proc = subprocess.run(
            ["/bin/bash", str(SCRIPT), *args],
            env=env, capture_output=True, text=True, encoding="utf-8", timeout=120,
        )
        lines = self.log.read_text().splitlines()
        return proc.returncode, proc.stdout + proc.stderr, lines


class AgentUpgrade(unittest.TestCase):
    def setUp(self):
        self.box = Sandbox(self)


class Detection(AgentUpgrade):
    def test_cask_agent_uses_its_cask(self):
        target = self.box.agent(
            self.box.caskroom / "claude-code@latest" / "2.1.347" / "claude", "claude")
        bin_dir = self.box.bin_dir()
        os.symlink(target, bin_dir / "claude")
        code, out, log = self.box.run()
        self.assertEqual(code, 0)
        self.assertIn("brew upgrade --cask claude-code@latest", log)
        self.assertNotIn("claude update", log)
        self.assertIn("claude 1.0 (up to date)", out)

    def test_symlink_chain_resolves_to_the_cask_binary(self):
        target = self.box.agent(
            self.box.caskroom / "claude-code@latest" / "2.1.347" / "claude", "claude")
        alias = self.box.root / "alias"
        alias.mkdir()
        os.symlink(target, alias / "claude")
        bin_dir = self.box.bin_dir()
        os.symlink(alias / "claude", bin_dir / "claude")
        _, _, log = self.box.run()
        self.assertIn("brew upgrade --cask claude-code@latest", log)

    def test_codex_standalone_uses_its_own_updater(self):
        self.box.codex_standalone()
        code, out, log = self.box.run()
        self.assertEqual(code, 0)
        self.assertIn("codex update", log)
        self.assertNotIn("brew upgrade", "\n".join(log))
        self.assertIn("✔ codex 1.0 → 2.0", out)

    def test_verified_muse_launcher_uses_its_synchronous_updater(self):
        self.box.muse_native()
        self.box.muse_no_auto_update = "1"
        code, out, log = self.box.run()
        self.assertEqual(code, 0)
        self.assertIn("muse synchronous update", log)
        self.assertNotIn("muse update disabled", log)
        self.assertIn("✔ muse 1.0 → 2.0", out)

    def test_unverified_muse_at_default_path_is_skipped(self):
        self.box.muse_native()
        install_dir = self.box.bin_dirs[-1]
        (install_dir / ".muse-version").unlink()
        _, out, log = self.box.run()
        self.assertNotIn("muse update", log)
        self.assertNotIn("muse synchronous update", log)
        self.assertNotIn("muse background update", log)
        self.assertIn(f"unknown installation at {install_dir / 'muse'}", out)

    def test_codex_release_without_manifest_is_skipped(self):
        self.box.codex_standalone(manifest=False)
        _, out, log = self.box.run()
        self.assertNotIn("codex update", log)
        self.assertIn("codex (unknown installation at", out)

    def test_codex_nested_release_path_is_skipped(self):
        self.box.codex_standalone(release="nested/0.177.4")
        _, out, log = self.box.run()
        self.assertNotIn("codex update", log)
        self.assertIn("unknown installation", out)

    def test_codex_copy_under_pnpm_is_skipped_with_path(self):
        real = self.box.agent(
            self.box.root / "pnpm" / "global" / "5" / "node_modules" / ".pnpm" / "codex" / "codex",
            "codex")
        bin_dir = self.box.bin_dir()
        os.symlink(real, bin_dir / "codex")
        _, out, log = self.box.run()
        self.assertNotIn("codex update", log)
        self.assertIn(f"codex (unknown installation at {bin_dir / 'codex'}", out)
        self.assertIn("rerun the standalone installer", out)

    def test_agy_in_local_bin_without_provenance_is_skipped(self):
        local_bin = self.box.home / ".local" / "bin"
        local_bin.mkdir(parents=True)
        self.box.agent(local_bin / "agy", "agy")
        self.box.bin_dirs.append(local_bin)
        _, out, log = self.box.run()
        self.assertNotIn("agy update", log)
        self.assertIn(f"unknown installation at {local_bin / 'agy'}", out)
        self.assertIn("if that was Google's installer, run agy update", out)

    def test_agy_in_an_ide_directory_is_skipped(self):
        real = self.box.agent(self.box.root / "IDE" / "bin" / "agy", "agy")
        os.symlink(real, self.box.bin_dir() / "agy")
        _, out, log = self.box.run()
        self.assertNotIn("agy update", log)
        self.assertIn("agy (unknown installation at", out)
        self.assertIn("use the method that installed it", out)

    def test_agy_homebrew_cask_remains_supported(self):
        target = self.box.agent(
            self.box.caskroom / "antigravity-cli" / "1.5.22" / "agy", "agy")
        os.symlink(target, self.box.bin_dir() / "agy")
        _, _, log = self.box.run()
        self.assertIn("brew upgrade --cask antigravity-cli", log)
        self.assertNotIn("agy update", log)

    def test_agy_symlinked_out_of_local_bin_is_skipped(self):
        local_bin = self.box.home / ".local" / "bin"
        local_bin.mkdir(parents=True)
        real = self.box.agent(self.box.root / "elsewhere" / "agy", "agy")
        os.symlink(real, local_bin / "agy")
        self.box.bin_dirs.append(local_bin)
        _, out, log = self.box.run()
        self.assertNotIn("agy update", log)
        self.assertIn("unknown installation", out)

    def test_agy_hard_link_at_default_path_is_skipped(self):
        source = self.box.agent(self.box.root / "IDE" / "bin" / "agy", "agy")
        local_bin = self.box.home / ".local" / "bin"
        local_bin.mkdir(parents=True)
        os.link(source, local_bin / "agy")
        self.box.bin_dirs.append(local_bin)
        _, out, log = self.box.run()
        self.assertNotIn("agy update", log)
        self.assertIn(f"unknown installation at {local_bin / 'agy'}", out)

    def test_unknown_agy_is_not_run_to_read_its_version(self):
        real = self.box.root / "unmanaged" / "agy"
        self.box.write(real, '#!/bin/bash\necho "agy --version" >> "$T5_LOG"\n')
        os.symlink(real, self.box.bin_dir() / "agy")
        _, out, log = self.box.run()
        self.assertFalse([line for line in log if line.startswith("agy")])
        self.assertIn("unknown installation", out)

    def test_npm_codex_uses_npm_install_not_codex_update(self):
        real = self.box.agent(self.box.npm_root / "@openai" / "codex" / "bin" / "codex.js", "codex")
        os.symlink(real, self.box.bin_dir() / "codex")
        _, _, log = self.box.run()
        self.assertIn("npm install -g @openai/codex@latest", log)
        self.assertNotIn("codex update", log)

    def test_npm_package_in_another_prefix_is_skipped(self):
        real = self.box.agent(
            self.box.root / "other-npm" / "lib" / "node_modules" / "@openai" / "codex" / "bin" / "codex.js",
            "codex")
        os.symlink(real, self.box.bin_dir() / "codex")
        _, out, log = self.box.run()
        self.assertFalse([line for line in log if line.startswith("npm install")])
        self.assertIn("codex (unknown installation at", out)

    def test_npm_claude_uses_npm_install(self):
        real = self.box.agent(
            self.box.npm_root / "@anthropic-ai" / "claude-code" / "cli.js", "claude")
        os.symlink(real, self.box.bin_dir() / "claude")
        _, _, log = self.box.run()
        self.assertIn("npm install -g @anthropic-ai/claude-code@latest", log)
        self.assertNotIn("claude update", log)

    def test_claude_native_installer_layout_uses_claude_update(self):
        versions = self.box.home / ".local" / "share" / "claude" / "versions"
        real = self.box.agent(versions / "2.1.347", "claude")
        bin_dir = self.box.home / ".local" / "bin"
        bin_dir.mkdir(parents=True)
        os.symlink(real, bin_dir / "claude")
        self.box.bin_dirs.append(bin_dir)
        _, out, log = self.box.run()
        self.assertIn("claude update", log)
        self.assertNotIn("brew upgrade", "\n".join(log))
        self.assertIn("✔ claude 1.0 → 2.0", out)

    def test_claude_outside_native_layout_is_skipped(self):
        real = self.box.agent(self.box.root / "elsewhere" / "claude", "claude")
        os.symlink(real, self.box.bin_dir() / "claude")
        code, out, log = self.box.run()
        self.assertEqual(code, 0)
        self.assertNotIn("claude update", log)
        self.assertIn("claude (unknown installation at", out)
        self.assertIn("not upgraded", out)

    def test_claude_outside_versions_directory_is_skipped(self):
        real = self.box.agent(self.box.home / ".local" / "share" / "claude" / "bin" / "claude", "claude")
        os.symlink(real, self.box.bin_dir() / "claude")
        _, out, log = self.box.run()
        self.assertNotIn("claude update", log)
        self.assertIn("claude (unknown installation at", out)

    def test_muse_is_cask_only(self):
        cask = self.box.agent(self.box.caskroom / "muse-code" / "1.4" / "muse-aarch64-macos", "muse")
        os.symlink(cask, self.box.bin_dir() / "muse")
        _, _, log = self.box.run()
        self.assertIn("brew upgrade --cask muse-code", log)

    def test_muse_outside_its_cask_is_skipped(self):
        real = self.box.agent(self.box.root / "elsewhere" / "muse", "muse")
        os.symlink(real, self.box.bin_dir() / "muse")
        _, out, log = self.box.run()
        self.assertFalse([line for line in log if line.startswith("muse")])
        self.assertIn("muse (unknown installation at", out)

    def test_missing_agents_are_skipped(self):
        code, out, log = self.box.run()
        self.assertEqual(code, 0)
        for agent in AGENTS:
            self.assertIn(f"{agent} (not installed)", out)
        self.assertEqual(log, [])

    def test_dangling_symlink_is_not_run(self):
        os.symlink(self.box.root / "missing" / "muse", self.box.bin_dir() / "muse")
        code, _, log = self.box.run()
        self.assertEqual(code, 0)
        self.assertFalse([line for line in log if line.startswith("muse")])


class MixedInstalls(AgentUpgrade):
    def test_only_the_copy_selected_on_path_is_upgraded(self):
        first = self.box.bin_dir()
        second = self.box.bin_dir()
        os.symlink(self.box.agent(
            self.box.npm_root / "@anthropic-ai" / "claude-code" / "cli.js", "claude"),
            first / "claude")
        os.symlink(self.box.agent(
            self.box.caskroom / "claude-code@latest" / "2.1.347" / "claude", "claude"),
            second / "claude")
        _, _, log = self.box.run()
        self.assertIn("npm install -g @anthropic-ai/claude-code@latest", log)
        self.assertFalse([line for line in log if line.startswith("brew")])

    def test_cask_and_apt_copies_use_their_own_method(self):
        cask_copy = self.box.bin_dir()
        apt_copy = self.box.bin_dir()
        os.symlink(self.box.agent(
            self.box.caskroom / "codex" / "0.177.4" / "codex", "codex"), cask_copy / "codex")
        apt_real = self.box.agent(self.box.root / "usr" / "codex", "codex")
        self.box.own_dpkg(apt_real, "openai-codex-cli")
        os.symlink(apt_real, apt_copy / "codex")
        # The cask copy is first on PATH, so the apt copy is only a shadowed copy.
        _, _, log = self.box.run()
        self.assertIn("brew upgrade --cask codex", log)
        self.assertFalse([line for line in log if "apt-get" in line])


class AptInstalls(AgentUpgrade):
    def setUp(self):
        super().setUp()
        self.real = self.box.agent(self.box.root / "usr" / "codex-bin", "codex")
        self.box.own_dpkg(self.real, "openai-codex-cli")
        os.symlink(self.real, self.box.bin_dir() / "codex")

    def test_package_name_comes_from_dpkg_not_the_command(self):
        self.box.uid = "0"
        code, _, log = self.box.run()
        self.assertEqual(code, 0)
        self.assertIn(
            "apt-get DEBIAN_FRONTEND=noninteractive -o DPkg::Lock::Timeout=60 "
            "install --only-upgrade -y openai-codex-cli", log)
        self.assertNotIn("codex update", log)

    def test_dpkg_owner_precedes_npm_membership(self):
        npm_real = self.box.agent(
            self.box.npm_root / "@openai" / "codex" / "bin" / "codex.js", "codex")
        link = self.box.bin_dirs[0] / "codex"
        link.unlink()
        os.symlink(npm_real, link)
        self.box.dpkg_db.write_text("")
        self.box.own_dpkg(link, "codex-debian")
        self.box.own_dpkg(npm_real, "codex-debian")
        self.box.uid = "0"

        _, _, log = self.box.run()

        self.assertIn(
            "apt-get DEBIAN_FRONTEND=noninteractive -o DPkg::Lock::Timeout=60 "
            "install --only-upgrade -y codex-debian", log)
        self.assertFalse([line for line in log if line.startswith("npm install")])

    def test_ambiguous_dpkg_owner_inside_npm_prefix_is_skipped(self):
        npm_real = self.box.agent(
            self.box.npm_root / "@openai" / "codex" / "bin" / "codex.js", "codex")
        link = self.box.bin_dirs[0] / "codex"
        link.unlink()
        os.symlink(npm_real, link)
        self.box.dpkg_db.write_text("")
        self.box.own_dpkg(npm_real, "codex-debian")
        self.box.own_dpkg(npm_real, "other-codex-package")
        self.box.uid = "0"

        _, out, log = self.box.run()

        self.assertFalse([line for line in log if line.startswith("apt-get")])
        self.assertFalse([line for line in log if line.startswith("npm install")])
        self.assertIn("codex (apt ownership", out)
        self.assertIn("several packages own it", out)

    def test_non_root_without_passwordless_sudo_is_skipped_with_command(self):
        self.box.uid = "501"
        self.box.sudo_ok = "0"
        code, out, log = self.box.run()
        self.assertEqual(code, 0)
        self.assertFalse([line for line in log if "apt-get" in line])
        self.assertIn("sudo apt-get install --only-upgrade openai-codex-cli", out)
        self.assertNotIn("codex update", log)

    def test_non_root_with_passwordless_sudo_runs_apt_noninteractively(self):
        self.box.uid = "501"
        self.box.sudo_ok = "1"
        code, _, log = self.box.run()
        self.assertEqual(code, 0)
        self.assertIn("sudo -n env DEBIAN_FRONTEND=noninteractive apt-get", "\n".join(log))
        self.assertIn(
            "apt-get DEBIAN_FRONTEND=noninteractive -o DPkg::Lock::Timeout=60 "
            "install --only-upgrade -y openai-codex-cli", log)

    def test_apt_failure_is_reported_and_the_run_continues(self):
        self.box.uid = "0"
        self.box.fail = "apt:openai-codex-cli"
        code, out, log = self.box.run()
        self.assertEqual(code, 0)
        self.assertIn("✘ codex upgrade failed", out)
        self.assertIn("E: boom openai-codex-cli", out)


    def reset_dpkg(self):
        self.box.dpkg_db.write_text("")

    def test_architecture_qualifier_is_kept(self):
        self.reset_dpkg()
        self.box.own_dpkg(self.real, "openai-codex-cli:amd64")
        self.box.uid = "0"
        _, _, log = self.box.run()
        self.assertIn(
            "apt-get DEBIAN_FRONTEND=noninteractive -o DPkg::Lock::Timeout=60 "
            "install --only-upgrade -y openai-codex-cli:amd64", log)

    def test_same_owner_for_path_and_target_is_updated(self):
        link = self.box.bin_dirs[0] / "codex"
        self.reset_dpkg()
        self.box.own_dpkg(link, "openai-codex-cli")
        self.box.own_dpkg(self.real, "openai-codex-cli")
        self.box.uid = "0"
        _, _, log = self.box.run()
        self.assertIn(
            "apt-get DEBIAN_FRONTEND=noninteractive -o DPkg::Lock::Timeout=60 "
            "install --only-upgrade -y openai-codex-cli", log)

    def test_diverted_file_is_skipped_without_apt(self):
        self.reset_dpkg()
        self.box.dpkg_text(self.real, f"diversion by local-admin from: {self.real}")
        self.box.uid = "0"
        _, out, log = self.box.run()
        self.assertFalse([line for line in log if "apt-get" in line])
        self.assertIn("the file is diverted", out)
        self.assertIn("not upgraded", out)

    def test_conflicting_path_and_target_owners_are_skipped(self):
        link = self.box.bin_dirs[0] / "codex"
        self.reset_dpkg()
        self.box.own_dpkg(link, "codex-launcher")
        self.box.own_dpkg(self.real, "openai-codex-cli")
        self.box.uid = "0"
        _, out, log = self.box.run()
        self.assertFalse([line for line in log if "apt-get" in line])
        self.assertIn("conflicting owners", out)
        self.assertIn("codex-launcher", out)
        self.assertIn("openai-codex-cli", out)

    def test_diverted_resolved_target_is_skipped(self):
        link = self.box.bin_dirs[0] / "codex"
        self.reset_dpkg()
        self.box.own_dpkg(link, "codex-launcher")
        self.box.dpkg_text(self.real, f"diversion by local-admin from: {self.real}")
        self.box.uid = "0"
        _, out, log = self.box.run()
        self.assertFalse([line for line in log if "apt-get" in line])
        self.assertIn("the file is diverted", out)
        self.assertIn("resolved target", out)

    def test_several_owners_on_one_line_are_skipped(self):
        self.reset_dpkg()
        self.box.own_dpkg(self.real, "openai-codex-cli, codex-legacy")
        self.box.uid = "0"
        _, out, log = self.box.run()
        self.assertFalse([line for line in log if "apt-get" in line])
        self.assertIn("several packages own it", out)

    def test_owner_lines_for_two_packages_are_skipped(self):
        self.reset_dpkg()
        self.box.own_dpkg(self.real, "openai-codex-cli")
        self.box.own_dpkg(self.real, "codex-legacy")
        self.box.uid = "0"
        _, out, log = self.box.run()
        self.assertFalse([line for line in log if "apt-get" in line])
        self.assertIn("several packages own it", out)

    def test_owner_text_that_is_not_a_package_name_is_skipped(self):
        self.reset_dpkg()
        self.box.dpkg_text(self.real, f"Not A Package: {self.real}")
        self.box.uid = "0"
        _, out, log = self.box.run()
        self.assertFalse([line for line in log if "apt-get" in line])
        self.assertIn("the owner name is not a package name", out)

    def test_match_must_be_the_exact_path(self):
        # dpkg-query matched a longer path that only contains ours; that is not an owner.
        self.reset_dpkg()
        self.box.own_dpkg(str(self.real) + "-extra", "other-package")
        self.box.uid = "0"
        _, out, log = self.box.run()
        self.assertFalse([line for line in log if "apt-get" in line])
        self.assertIn("unknown installation", out)

    def test_glob_characters_in_path_are_not_sent_to_dpkg(self):
        odd = self.box.root / "odd[1]" / "codex"
        real = self.box.agent(odd, "codex")
        self.box.own_dpkg(real, "openai-codex-cli")
        # setUp already linked codex in the first PATH directory: repoint that link.
        link = self.box.bin_dirs[0] / "codex"
        os.unlink(link)
        os.symlink(real, link)
        self.box.uid = "0"
        _, out, log = self.box.run()
        self.assertFalse([line for line in log if "apt-get" in line])
        self.assertIn("the path has glob characters", out)


class Concurrency(AgentUpgrade):
    def events(self, log, prefixes):
        return [line for line in log if line.startswith(prefixes)]

    def assert_one_at_a_time(self, events, start, done):
        self.assertEqual(len(events), 4, events)
        for k in range(0, 4, 2):
            self.assertTrue(events[k].startswith(start), events)
            self.assertTrue(events[k + 1].startswith(done), events)

    def test_cask_upgrades_run_one_at_a_time(self):
        self.box.sleep = "0.3"
        for agent, cask in (("claude", "claude-code@latest"), ("muse", "muse-code")):
            real = self.box.agent(self.box.caskroom / cask / "1" / agent, agent)
            os.symlink(real, self.box.bin_dir() / agent)
        _, _, log = self.box.run()
        self.assert_one_at_a_time(
            self.events(log, ("brew upgrade", "brew-done")), "brew upgrade", "brew-done")

    def test_npm_installs_run_one_at_a_time(self):
        self.box.sleep = "0.3"
        for agent, rel in (("claude", "@anthropic-ai/claude-code/cli.js"),
                           ("codex", "@openai/codex/bin/codex.js")):
            real = self.box.agent(self.box.npm_root / rel, agent)
            os.symlink(real, self.box.bin_dir() / agent)
        _, _, log = self.box.run()
        self.assert_one_at_a_time(
            self.events(log, ("npm install", "npm-done")), "npm install", "npm-done")

    def test_apt_installs_run_one_at_a_time(self):
        self.box.sleep = "0.3"
        self.box.uid = "0"
        for agent, package in (("claude", "claude-code"), ("codex", "openai-codex-cli")):
            real = self.box.agent(self.box.root / "usr" / agent, agent)
            self.box.own_dpkg(real, package)
            os.symlink(real, self.box.bin_dir() / agent)
        _, _, log = self.box.run()
        self.assert_one_at_a_time(
            self.events(log, ("apt-get", "apt-done")), "apt-get", "apt-done")


class Failures(AgentUpgrade):
    def test_failed_cask_is_reported_and_other_agents_still_run(self):
        real = self.box.agent(self.box.caskroom / "claude-code@latest" / "2.1.347" / "claude", "claude")
        os.symlink(real, self.box.bin_dir() / "claude")
        self.box.codex_standalone()
        self.box.fail = "brew:claude-code@latest"
        code, out, log = self.box.run()
        self.assertEqual(code, 0)
        self.assertIn("✘ claude upgrade failed", out)
        self.assertIn("boom: claude-code@latest", out)
        self.assertIn("codex update", log)
        self.assertIn("✔ codex 1.0 → 2.0", out)

    def test_failed_native_update_is_reported(self):
        self.box.codex_standalone()
        self.box.fail = "native:codex"
        _, out, _ = self.box.run()
        self.assertIn("✘ codex upgrade failed", out)
        self.assertIn("boom: codex", out)


class Options(AgentUpgrade):
    def test_no_agents_skips_the_agent_step(self):
        real = self.box.agent(self.box.root / "opt" / "codex", "codex")
        os.symlink(real, self.box.bin_dir() / "codex")
        code, out, log = self.box.run("--no-agents")
        self.assertEqual(code, 0)
        self.assertNotIn("agents", out)
        self.assertEqual(log, [])


if __name__ == "__main__":
    unittest.main()
