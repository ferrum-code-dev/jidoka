# jidoka (自動化)

[![License](https://img.shields.io/github/license/ferrum-code-dev/jidoka)](https://github.com/ferrum-code-dev/jidoka/blob/main/LICENSE)

Scripts that automate maintenance of [shikiru](https://github.com/ferrum-code-dev/shikiru) and [shikiri-yaku](https://github.com/ferrum-code-dev/shikiri-yaku) installations on a host: upgrading the tools, restarting their instances, and similar routine chores.

## Scripts

| Script | Description |
| --- | --- |
| [`upgrade.sh`](scripts/upgrade.sh) | Upgrade `shikiru-cli`, `shikiri-yaku` and the installed AI agents (`claude`, `codex`, `muse`, `agy`), and restart only the instances affected by an update. [Details](docs/references/upgrade.md). |

## License

[MIT](LICENSE)
