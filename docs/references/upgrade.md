# jidoka upgrade

Upgrades `shikiru-cli`, `shikiri-yaku` and the installed AI agents. Restarts only what an update affects.

## Usage

```sh
jidoka upgrade [--no-agents] [product]
```

| Argument | Meaning |
| --- | --- |
| `product` | A directory under `~/.shikiri-yaku` with a `config.toml`. Limits restarts to it. |
| `--no-agents` | Skip the agents. |

`jidoka upgrade --help` prints this usage and runs nothing.

An unknown `product` exits with status 1 before anything is upgraded.

## Steps

1. Upgrade `shikiru-cli` and `shikiri-yaku` with `uv tool upgrade`.
2. Upgrade each installed agent.
3. If `shikiru-cli` changed, restart its projects.
4. If `shikiri-yaku` changed, restart its instances.

- A tool counts as updated only if its version changed.
- A tool missing from `uv tool list` is skipped as `(not installed)`.
- Steps in one category run in parallel.
- An agent upgrade restarts nothing.

## Restarts

| Updated | Command |
| --- | --- |
| `shikiru-cli` | `shikiru --project <dir> restart --kill-session --force` |
| `shikiri-yaku` | `shikiri-yaku --product <name> service restart` |

- A project listed by several products restarts once.
- Without `product`, projects with a live engine in a Shikiru tmux session also restart. They show under `standalone`.

## Agents

The executable that `PATH` selects decides how an agent upgrades. Other copies on `PATH` are not upgraded.

| Install | Detected by | Update |
| --- | --- | --- |
| Homebrew cask | Resolves into the cask's Caskroom directory | `brew upgrade --cask <cask>` |
| npm global | Resolves into the agent's package under `npm root -g` | `npm install -g <package>@latest` |
| Debian package | `dpkg-query -S` names the owning package | `apt-get install --only-upgrade <package>` |
| Native | Claude: `~/.local/share/claude`. Codex and agy: any other install | `<agent> update` |

| Agent | Cask | npm package | Native |
| --- | --- | --- | --- |
| `claude` | `claude-code@latest` | `@anthropic-ai/claude-code` | Native installer layout only |
| `codex` | `codex` | `@openai/codex` | `codex update` |
| `muse` | `muse-code` | none | none |
| `agy` | `antigravity-cli` | none | `agy update` |

- An agent not on `PATH` is skipped.
- An install that matches no row is skipped and its path is shown. Update it with the method that installed it.
- The Debian package name comes from dpkg, not from the command name.
- apt needs root or `sudo -n` without a password. The script never prompts. Without either, it skips the agent and shows the command to run.
- apt uses the local package index. Run `sudo apt update` to refresh it first.
- Cask, npm and apt updates run one at a time for each manager, because each one holds a lock. Native updates run in parallel.
- The first line of `--version` before and after shows the change.

## Output

| Mark | Meaning |
| --- | --- |
| `✔` | Succeeded. |
| `✘` | Failed. The command output follows. |
| `–` | Skipped. |

- Output groups: `tools`, `agents`, then one section per product.
- A terminal shows a spinner. Redirected output shows `… <step>` lines.
- Colors show on a terminal only.

## Requirements

- `uv` (exits 1 if missing), `bash`
- `shikiru`, `shikiri-yaku` (optional)
- `tmux` and `python3` for standalone discovery
- `brew` for cask agents
- `npm` for npm agents
- `dpkg-query`, `apt-get`, and root or `sudo -n` for Debian agents

## Limits

- Exit status is 0 even if a step fails. Check for `✘`.
- Project paths come from `path = "..."` lines in `config.toml`.
