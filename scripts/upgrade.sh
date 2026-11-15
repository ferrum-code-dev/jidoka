#!/bin/bash
# Usage: upgrade.sh [product]
#   product given:   restart only that product's shikiru projects and shikiri-yaku instance
#   product omitted: restart all running shikiru projects and all shikiri-yaku instances

product="$1"
yaku_home="$HOME/.shikiri-yaku"

if [ -t 1 ]; then
  GREEN=$'\033[32m'; RED=$'\033[31m'; DIM=$'\033[2m'; BOLD=$'\033[1m'; CYAN=$'\033[36m'; RESET=$'\033[0m'
fi
ok()   { echo "${GREEN}✔${RESET} $*"; }
fail() { echo "${RED}✘${RESET} $*"; }
skip() { echo "${DIM}– $*${RESET}"; }

version() { uv tool list 2>/dev/null | grep -E "^$1 " | awk '{print $2}'; }

# Run a command quietly; print ok/fail line, and the command output on failure.
run() {
  local label="$1" out; shift
  if out=$("$@" 2>&1); then ok "$label"; else fail "$label"; echo "$out" | sed 's/^/    /'; fi
}

# Upgrade a uv tool; sets <var> to 1 if its version changed.
upgrade() {
  local tool="$1" var="$2" before after out
  before=$(version "$tool")
  if ! out=$(uv tool upgrade "$tool" 2>&1); then
    fail "$tool upgrade failed"; echo "$out" | sed 's/^/    /'; return
  fi
  after=$(version "$tool")
  if [ "$before" != "$after" ]; then ok "$tool $before → $after"; printf -v "$var" 1
  else skip "$tool $after (up to date)"; fi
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
