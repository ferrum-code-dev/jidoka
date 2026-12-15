# jidoka (自動化)

[![License](https://img.shields.io/github/license/ferrum-code-dev/jidoka)](https://github.com/ferrum-code-dev/jidoka/blob/main/LICENSE)

Host maintenance for [shikiru](https://github.com/ferrum-code-dev/shikiru) and [shikiri-yaku](https://github.com/ferrum-code-dev/shikiri-yaku): upgrades, restarts, routine chores.

## Install

```sh
uv tool install git+https://github.com/ferrum-code-dev/jidoka.git
```

Update with `uv tool upgrade jidoka`.

## Commands

| Command | Description |
| --- | --- |
| [`jidoka upgrade`](docs/references/upgrade.md) | Upgrade the tools and AI agents. Restart what changed. |

Run `jidoka --help` to list commands, `jidoka <command> --help` for usage.

## License

[MIT](LICENSE)
