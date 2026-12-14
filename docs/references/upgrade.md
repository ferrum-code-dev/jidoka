# scripts/upgrade.sh

Upgrades `shikiru-cli` and `shikiri-yaku` (installed as `uv` tools), upgrades the supported AI agents that are installed on the host, and restarts only the shikiru and shikiri-yaku instances that an update affects.

## Usage

```
./scripts/upgrade.sh [--no-agents] [product]
```

| Argument | Meaning |
| --- | --- |
| `product` (optional) | Name of a shikiri-yaku product, i.e. a directory under `~/.shikiri-yaku` that contains `config.toml`. |
| `--no-agents` | Skip all AI agent checks and upgrades. May appear before or after `product`. |

- **With `product`:** limits restarts to that product's shikiru projects and shikiri-yaku service.
- **Without `product`:** a shikiri-yaku version change triggers a service restart for every directory under `~/.shikiri-yaku` containing `config.toml`. A shikiru-cli version change triggers restarts for the projects listed below.
- An unknown product name prints an error and exits with status 1 before anything is upgraded.

## Behavior

1. Records the installed versions (`uv tool list`), then runs `uv tool upgrade` for `shikiru-cli` and `shikiri-yaku`.
2. A tool counts as updated only if its version changed.
3. Upgrades each installed AI agent (see [AI agents](#ai-agents)). Agents that are not installed are skipped.
4. If `shikiru-cli` updated, each shikiru project is restarted with `shikiru --project <dir> restart --kill-session --force`.
5. If `shikiri-yaku` updated, each product's instance is restarted with `shikiri-yaku --product <name> service restart`.
6. Tools that did not update are not restarted. Agent upgrades never trigger a restart.

Steps within one category run concurrently: the two tool upgrades run together, the agent upgrades run together, and all the restarts run together. The restarts start only after the tool upgrades, because they depend on whether the tools updated, so restart results appear after the upgrade results. Steps that run a command print a progress line or spinner for that step.

A project dir that appears in more than one product's config is still restarted only once; every product that lists it shows that result.

### AI agents

The script upgrades the supported AI agents (`claude`, `codex`, `muse`, `agy`). For each one, it compares the first line of `<agent> --version` before and after the upgrade.

The executable that the shell finds on `PATH` (`command -v <agent>`) decides how it is upgraded. The upgrade method follows that executable, not whatever else is installed:

| Agent | Executable is from Homebrew cask | Otherwise |
| --- | --- | --- |
| `claude` | `brew upgrade --cask claude-code@latest` | `claude update` |
| `codex` | `brew upgrade --cask codex` | `codex update` |
| `muse` | `brew upgrade --cask muse-code` | unsupported: reported and not upgraded |
| `agy` | `brew upgrade --cask antigravity-cli` | `agy update` |

- **Support boundary for `muse`:** the supported installation method is its Homebrew cask (`muse-code`). A `muse` on `PATH` that is not from that cask is reported as `– muse <version> (unsupported installation, not upgraded)`. It is not treated as absent or up to date, and the script does not run any command on it.
- "From Homebrew cask" means the executable's real path (symlinks resolved) is inside that cask's Caskroom directory (`$(brew --caskroom)/<cask>/`).
- A mixed installation is handled by the executable on `PATH`. For example, if `claude` on `PATH` is a native install and the Homebrew cask is also present, the native `claude update` runs and the cask is left alone.
- An agent that is not on `PATH` is skipped with `– <agent> (not installed)`.
- An agent upgrade does not restart shikiru projects or shikiri-yaku instances; new runs use the new version.

### Which shikiru projects are restarted

- **Product given:** the component paths (`[[components]]` → `path`) from `~/.shikiri-yaku/<product>/config.toml`.
- **No product:** the component paths of every product, plus any other project visible in a local Shikiru tmux session with a live engine (shown under `standalone`). The script reads `SHIKIRU_PROJECT_DIR` from the session and checks whether the engine holds `.shikiru/engine.lock`. Discovery works before the project's database schema is migrated. Configured projects are eligible even if their engine is down. When shikiru-cli stays at the same version, each discovered project is reported as `(no update)`.

## Output

Each step that runs a command shows progress while the command runs. Output is grouped under `tools` and `agents`, then one section per product. With `--no-agents`, the agents section is omitted. Steps of one category start together, so their progress lines appear together first; the result lines follow in the usual order.

When the output is a terminal, progress is a spinner line that animates in place, such as `⠋ upgrading claude`, and is cleared when the running steps finish, so only the result lines remain. The spinner starts at the left margin, like the result lines. When the output is redirected (for example to a file), there is no spinner animation; instead the script prints a `… <step>` line when each command starts, so the redirect shows both the start and the result.

```
tools
… upgrading shikiru-cli
… upgrading shikiri-yaku
✔ shikiru-cli v0.5.1 → v0.5.2
– shikiri-yaku v0.5.2 (up to date)

agents
… upgrading claude
… upgrading codex
✔ claude 2.1.332 (Claude Code) → 2.1.340 (Claude Code)
– codex codex-cli 0.172.0 (up to date)
– muse (not installed)
– agy (not installed)

… shikiru ferrumcode.dev restarting
… shikiru shikiru restarting

product: ferrumcode
✔ shikiru ferrumcode.dev restarted
✘ shikiru shikiru restarted
    <command output>
– shikiri-yaku (no update)
```

Steps that run a command print a progress line or spinner for that step: `… upgrading <tool>`, `… upgrading <agent>`, or `… <project> restarting`.

- `✔` (green): the step succeeded.
- `✘` (red): the step failed; the command output follows, indented.
- `–` (dim): the step was skipped because there was no update.
- `…` (or a spinner `⠋`–`⠏` on a terminal): the step is running.

Steps that run no command — an agent that is not installed or unsupported, and a restart skipped for no update — print no progress line. A tool check always runs, so it always prints a progress line even when the tool is up to date.

Colors are used only when the output is a terminal.

## Requirements

`uv`, `shikiru`, `shikiri-yaku`, and a POSIX userland (`sed`, `awk`, `grep`) with `bash`. Standalone project discovery requires `tmux` and `python3`. The agents are optional. `brew` is needed only for agents installed via Homebrew.

## Limitations

- Component paths are read from `config.toml` with `sed` and match only lines of the form `path = "..."`.
- Agent versions are compared by the first line of `--version` output, so a change in that line counts as an upgrade.
- `muse` is upgraded only when it comes from its Homebrew cask. Other `muse` installations are outside the supported set and are left unchanged.
- The script exits with status 0 even if an individual step fails; check the `✘` lines.
