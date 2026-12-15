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

The executable on `PATH` decides how an agent upgrades.

| Agent | From its Homebrew cask | Otherwise |
| --- | --- | --- |
| `claude` | `brew upgrade --cask claude-code@latest` | `claude update` |
| `codex` | `brew upgrade --cask codex` | `codex update` |
| `muse` | `brew upgrade --cask muse-code` | not upgraded |
| `agy` | `brew upgrade --cask antigravity-cli` | `agy update` |

- An agent not on `PATH` is skipped.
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

## Limits

- Exit status is 0 even if a step fails. Check for `✘`.
- Project paths come from `path = "..."` lines in `config.toml`.
