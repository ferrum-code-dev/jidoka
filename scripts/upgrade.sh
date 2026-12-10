#!/bin/bash
# Usage: upgrade.sh [product]
#   Upgrades shikiru-cli, shikiri-yaku and the installed AI agents (claude, codex, muse).
#   product given:   restart only that product's shikiru projects and shikiri-yaku instance
#   product omitted: restart all running shikiru projects and all shikiri-yaku instances

product="$1"
yaku_home="$HOME/.shikiri-yaku"

if [ -t 1 ]; then
  GREEN=$'\033[32m'; RED=$'\033[31m'; DIM=$'\033[2m'; BOLD=$'\033[1m'; CYAN=$'\033[36m'; RESET=$'\033[0m'
  IS_TTY=1
else
  IS_TTY=0
fi
ok()   { echo "${GREEN}✔${RESET} $*"; }
fail() { echo "${RED}✘${RESET} $*"; }
skip() { echo "${DIM}– $*${RESET}"; }

version() { uv tool list 2>/dev/null | grep -E "^$1 " | awk '{print $2}'; }

# Run a command for a step; show progress while it runs, capture its
# output so it can be shown on failure. Sets CAPTURED and RUN_STATUS.
# On a terminal, progress is a spinner animating in place and cleared before
# the result line. When redirected, progress is a newline "… <label>" line so
# the file shows both the start and the result.
CAPTURED=""; RUN_STATUS=0
run_captured() {
  local label="$1"; shift
  local tmp pid i
  if [ "$IS_TTY" = 1 ] && tmp=$(mktemp) && [ -n "$tmp" ]; then
    "$@" >"$tmp" 2>&1 &
    pid=$!
    trap 'kill "$pid" 2>/dev/null; rm -f "$tmp"; exit 130' INT TERM
    local -a frames=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
    i=0
    while kill -0 "$pid" 2>/dev/null; do
      printf "\r  %s %s" "${frames[$i]}" "$label"
      i=$(( (i + 1) % 10 ))
      sleep 0.1
    done
    wait "$pid" 2>/dev/null
    RUN_STATUS=$?
    trap - INT TERM
    printf "\r\033[K"
    CAPTURED=$(cat "$tmp")
    rm -f "$tmp"
  else
    printf "… %s\n" "$label"
    CAPTURED=$("$@" 2>&1)
    RUN_STATUS=$?
  fi
}

# Run a command quietly; print ok/fail line, and the command output on failure.
run() {
  local label="$1" plabel; shift
  plabel="$label"
  case "$label" in *restarted) plabel="${label%restarted}restarting" ;; esac
  run_captured "$plabel" "$@"
  if [ "$RUN_STATUS" = 0 ]; then ok "$label"; else fail "$label"; echo "$CAPTURED" | sed 's/^/    /'; fi
}

# Upgrade a uv tool; sets <var> to 1 if its version changed.
upgrade() {
  local tool="$1" var="$2" before after
  before=$(version "$tool")
  run_captured "upgrading $tool" uv tool upgrade "$tool"
  if [ "$RUN_STATUS" != 0 ]; then
    fail "$tool upgrade failed"; echo "$CAPTURED" | sed 's/^/    /'; return
  fi
  after=$(version "$tool")
  if [ "$before" != "$after" ]; then ok "$tool $before → $after"; printf -v "$var" 1
  else skip "$tool $after (up to date)"; fi
}

# First line of an agent CLI's --version output.
agent_version() { "$1" --version 2>/dev/null | head -n 1; }

# True if executable $1 is the binary of Homebrew cask $2, i.e. it resolves into that cask's Caskroom directory.
owned_by_cask() {
  local caskroom
  caskroom=$(brew --caskroom 2>/dev/null) || return 1
  [ -n "$caskroom" ] || return 1
  case "$(readlink -f "$1")" in "$(readlink -f "$caskroom")/$2/"*) return 0 ;; esac
  return 1
}

# Upgrade an AI agent CLI if it is installed. The executable found on PATH decides the method: if it
# belongs to <cask>, brew upgrades it; otherwise the agent's own <updater> subcommand (empty when it
# has none) is used, and an installation matching neither is reported as unsupported and left alone.
# Skips agents that are not installed.
upgrade_agent() {
  local agent="$1" cask="$2" updater="$3" before after bin
  local -a cmd
  bin=$(command -v "$agent" 2>/dev/null) || { skip "$agent (not installed)"; return; }
  before=$(agent_version "$agent")
  if [ -n "$cask" ] && owned_by_cask "$bin" "$cask"; then cmd=(brew upgrade --cask "$cask")
  elif [ -n "$updater" ]; then cmd=("$agent" "$updater")
  else skip "$agent $before (unsupported installation, not upgraded)"; return; fi
  run_captured "upgrading $agent" "${cmd[@]}"
  if [ "$RUN_STATUS" != 0 ]; then
    fail "$agent upgrade failed"; echo "$CAPTURED" | sed 's/^/    /'; return
  fi
  after=$(agent_version "$agent")
  if [ "$before" != "$after" ]; then ok "$agent $before → $after"
  else skip "$agent $after (up to date)"; fi
}

# Project dirs of a product's components, from its config.toml.
product_projects() { sed -nE 's/^path *= *"(.*)"/\1/p' "$yaku_home/$1/config.toml"; }

# Project dirs of all running shikiru engines on this host.
running_projects() { shikiru ls --json | jq -r '.[] | select(.engine_state == "up") | .project_dir'; }

restart_projects() {
  local project
  while IFS= read -r project; do
    [ -z "$project" ] && continue
    if [ "$cli_updated" = 1 ]; then
      run "shikiru $(basename "$project") restarted" shikiru --project "$project" restart --kill-session --force
    else
      skip "shikiru $(basename "$project") (no update)"
    fi
  done <<< "$1"
}

if [ -n "$product" ] && [ ! -f "$yaku_home/$product/config.toml" ]; then
  fail "Unknown product: $product (no $yaku_home/$product/config.toml)"
  exit 1
fi

cli_updated=0 yaku_updated=0
echo "${BOLD}Upgrade${RESET}"
upgrade shikiru-cli cli_updated
upgrade shikiri-yaku yaku_updated
upgrade_agent claude claude-code@latest update
upgrade_agent codex codex update
upgrade_agent muse muse-code ""

if [ -n "$product" ]; then
  products=("$product")
else
  products=()
  for dir in "$yaku_home"/*/; do [ -f "${dir}config.toml" ] && products+=("$(basename "$dir")"); done
fi

claimed=""
for p in "${products[@]}"; do
  echo; echo "${BOLD}${CYAN}$p${RESET}"
  projects=$(product_projects "$p")
  claimed+="$projects"$'\n'
  restart_projects "$projects"
  if [ "$yaku_updated" = 1 ]; then
    run "shikiri-yaku restarted" shikiri-yaku --product "$p" service restart
  else
    skip "shikiri-yaku (no update)"
  fi
done

# Running projects that belong to no product (only when no product was requested).
if [ -z "$product" ]; then
  others=$(running_projects | grep -vxFf <(echo "$claimed") )
  if [ -n "$others" ]; then
    echo; echo "${BOLD}${CYAN}(no product)${RESET}"
    restart_projects "$others"
  fi
fi
