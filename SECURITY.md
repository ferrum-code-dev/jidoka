# Security policy

## Report a vulnerability

Do not open a public issue. Use GitHub's private reporting: **Security** tab, then **Report a vulnerability**.

## Scope

- Scripts run only fixed commands. Arguments never become commands.
- Problems in `shikiru`, `shikiri-yaku`, `uv`, `brew` or the agent CLIs belong to those projects.

## Supported versions

Only the latest commit on `main`.

## Threat model

Scripts run with your user rights. They trust the host user and the local `~/.shikiri-yaku/*/config.toml` files.
