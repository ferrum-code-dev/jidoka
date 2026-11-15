# scripts/upgrade.sh

Upgrades `shikiru-cli` and `shikiri-yaku` (installed as `uv` tools) and restarts only the instances that an update affects.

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
3. If `shikiru-cli` updated, each shikiru project is restarted with `shikiru --project <dir> restart --kill-session --force`.
4. If `shikiri-yaku` updated, each product's instance is restarted with `shikiri-yaku --product <name> service restart`.
5. Tools that did not update are not restarted.

### Which shikiru projects are restarted

- **Product given:** the component paths (`[[components]]` → `path`) from `~/.shikiri-yaku/<product>/config.toml`.
- **No product:** the component paths of every product, plus every other running shikiru project reported by `shikiru ls --json` (shown under `(no product)`). Projects whose engine is down are skipped, so they are not started by this script.

## Output

Output is grouped: an `Upgrade` section, then one section per product.

```
Upgrade
✔ shikiru-cli v0.5.1 → v0.5.2
– shikiri-yaku v0.5.2 (up to date)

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

`uv`, `shikiru`, `shikiri-yaku`, `jq`, and a POSIX userland (`sed`, `awk`, `grep`) with `bash`.

## Limitations

- Component paths are read from `config.toml` with `sed` and match only lines of the form `path = "..."`.
- The script exits with status 0 even if an individual step fails; check the `✘` lines.
