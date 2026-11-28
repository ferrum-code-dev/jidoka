# scripts/upgrade.sh

Upgrades `shikiru-cli` and `shikiri-yaku` (installed as `uv` tools), upgrades the supported AI agents that are installed on the host, and restarts only the shikiru and shikiri-yaku instances that an update affects.

## Usage

```
./scripts/upgrade.sh [product]
```

| Argument | Meaning |
| --- | --- |
| `product` (optional) | Name of a shikiri-yaku product, i.e. a directory under `~/.shikiri-yaku` that contains `config.toml`. |

- **With `product`:** restarts only that product's shikiru projects and its shikiri-yaku instance.
- **Without `product`:** restarts all running shikiru projects and the shikiri-yaku instance of every product under `~/.shikiri-yaku`.
- An unknown product name prints an error and exits with status 1 before anything is upgraded.

## Behavior

1. Records the installed versions (`uv tool list`), then runs `uv tool upgrade` for `shikiru-cli` and `shikiri-yaku`.
2. A tool counts as updated only if its version changed.
3. Upgrades each installed AI agent (see [AI agents](#ai-agents)). Agents that are not installed are skipped.
4. If `shikiru-cli` updated, each shikiru project is restarted with `shikiru --project <dir> restart --kill-session --force`.
5. If `shikiri-yaku` updated, each product's instance is restarted with `shikiri-yaku --product <name> service restart`.
6. Tools that did not update are not restarted. Agent upgrades never trigger a restart.

### AI agents

The script upgrades the supported AI agents (`claude`, `codex`, `muse`). For each one, it compares the first line of `<agent> --version` before and after the upgrade.

The executable that the shell finds on `PATH` (`command -v <agent>`) decides how it is upgraded. The upgrade method follows that executable, not whatever else is installed:

| Agent | Executable is from Homebrew cask | Otherwise |
| --- | --- | --- |
| `claude` | `brew upgrade --cask claude-code@latest` | `claude update` |
| `codex` | `brew upgrade --cask codex` | `codex update` |
| `muse` | `brew upgrade --cask muse-code` | unsupported: reported and not upgraded |

- **Support boundary for `muse`:** the supported installation method is its Homebrew cask (`muse-code`). A `muse` on `PATH` that is not from that cask is reported as `– muse <version> (unsupported installation, not upgraded)`. It is not treated as absent or up to date, and the script does not run any command on it.
- "From Homebrew cask" means the executable's real path (symlinks resolved) is inside that cask's Caskroom directory (`$(brew --caskroom)/<cask>/`).
- A mixed installation is handled by the executable on `PATH`. For example, if `claude` on `PATH` is a native install and the Homebrew cask is also present, the native `claude update` runs and the cask is left alone.
- An agent that is not on `PATH` is skipped with `– <agent> (not installed)`.
- An agent upgrade does not restart shikiru projects or shikiri-yaku instances; new runs use the new version.

### Which shikiru projects are restarted

- **Product given:** the component paths (`[[components]]` → `path`) from `~/.shikiri-yaku/<product>/config.toml`.
- **No product:** the component paths of every product, plus every other running shikiru project reported by `shikiru ls --json` (shown under `(no product)`). Projects whose engine is down are skipped, so they are not started by this script.

## Output

Output is grouped: an `Upgrade` section, then one section per product.

```
Upgrade
✔ shikiru-cli v0.5.1 → v0.5.2
– shikiri-yaku v0.5.2 (up to date)
✔ claude 2.1.332 (Claude Code) → 2.1.340 (Claude Code)
– codex codex-cli 0.172.0 (up to date)
– muse (not installed)

ferrumcode
✔ shikiru ferrumcode.dev restarted
✘ shikiru shikiru restarted
    <command output>
– shikiri-yaku (no update)
```

- `✔` (green): the step succeeded.
- `✘` (red): the step failed; the command output follows, indented.
- `–` (dim): the step was skipped because there was no update.

Colors are used only when the output is a terminal.

## Requirements

`uv`, `shikiru`, `shikiri-yaku`, `jq`, and a POSIX userland (`sed`, `awk`, `grep`) with `bash`. The agents are optional; `brew` is needed only for agents installed via Homebrew.

## Limitations

- Component paths are read from `config.toml` with `sed` and match only lines of the form `path = "..."`.
- Agent versions are compared by the first line of `--version` output, so a change in that line counts as an upgrade.
- `muse` is upgraded only when it comes from its Homebrew cask. Other `muse` installations are outside the supported set and are left unchanged.
- The script exits with status 0 even if an individual step fails; check the `✘` lines.
