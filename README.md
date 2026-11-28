# jido-ka (自動化)

Scripts that automate maintenance of [shikiru](https://github.com/ferrum-code-dev/shikiru) and [shikiri-yaku](https://github.com/ferrum-code-dev/shikiri-yaku) installations on a host: upgrading the tools, restarting their instances, and similar routine chores.

## Scripts

| Script | Description |
| --- | --- |
| [`upgrade.sh`](scripts/upgrade.sh) | Upgrade `shikiru-cli`, `shikiri-yaku` and the installed AI agents (`claude`, `codex`, `muse`), and restart only the instances affected by an update. [Details](docs/references/upgrade.md). |

Supported AI agent installations for `upgrade.sh`: `claude` and `codex` are upgraded through their Homebrew cask or their own `update` command; `muse` is supported only through its Homebrew cask (`muse-code`). Other `muse` installations are reported as unsupported and not upgraded.
