#!/bin/bash
# Usage: upgrade.sh [product]
#   Upgrades shikiru-cli, shikiri-yaku and the installed AI agents (claude, codex, muse).
#   product given:   restart only that product's shikiru projects and shikiri-yaku instance
#   product omitted: restart all running shikiru projects and all shikiri-yaku instances
#
#   Steps run concurrently within each category: the tool upgrades, the
#   agent upgrades, and the restarts. Restarts start only after the tool
#   upgrades, because they depend on whether the tools updated.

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

# Steps run as background jobs within one category and are waited on
# together; results are printed afterwards in the original order.
# begin_job starts a command, capturing its output so it can be shown on
# failure. Sets J_LABEL/J_PID/J_TMP for the job.
# On redirected output it prints a newline "… <label>" line so the file
# shows both the start and the result. On a terminal the spinner in
# wait_jobs shows the running step instead.
declare -a J_LABEL=() J_PID=() J_TMP=() J_STATUS=() J_CAPTURED=()
begin_job() {
  local label="$1" tmp; shift
  tmp=$(mktemp) || tmp="/tmp/upgrade-job.$$.${#J_LABEL[@]}.tmp"
  [ "$IS_TTY" = 0 ] && printf "… %s\n" "$label"
  "$@" >"$tmp" 2>&1 &
  J_LABEL+=("$label"); J_PID+=("$!"); J_TMP+=("$tmp")
}

# Wait for all started jobs. Sets J_STATUS and J_CAPTURED for each job.
# On a terminal, progress is one spinner line animating in place, starting
# at column 0 like the result lines, cleared once the jobs finish.
wait_jobs() {
  [ "${#J_PID[@]}" = 0 ] && return
  local k i any label extra
  local -a frames=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
  trap 'kill "${J_PID[@]}" 2>/dev/null; rm -f "${J_TMP[@]}"; exit 130' INT TERM
  i=0
  while :; do
    any=0; label=""; extra=0
    for ((k=0; k<${#J_PID[@]}; k++)); do
      if kill -0 "${J_PID[$k]}" 2>/dev/null; then
        any=1
        if [ -z "$label" ]; then label="${J_LABEL[$k]}"; else extra=$((extra+1)); fi
      fi
    done
    [ "$any" = 0 ] && break
    if [ "$IS_TTY" = 1 ]; then
      [ "$extra" -gt 0 ] && label="$label (+$extra more)"
      printf "\r\033[K%s %s" "${frames[$i]}" "$label"
      i=$(( (i + 1) % 10 ))
    fi
    sleep 0.1
  done
  for ((k=0; k<${#J_PID[@]}; k++)); do
    wait "${J_PID[$k]}" 2>/dev/null
    J_STATUS[$k]=$?
    J_CAPTURED[$k]=$(cat "${J_TMP[$k]}"); rm -f "${J_TMP[$k]}"
  done
  trap - INT TERM
  [ "$IS_TTY" = 1 ] && printf "\r\033[K"
}

reset_jobs() { J_LABEL=(); J_PID=(); J_TMP=(); J_STATUS=(); J_CAPTURED=(); }

if [ -n "$product" ] && [ ! -f "$yaku_home/$product/config.toml" ]; then
  fail "Unknown product: $product (no $yaku_home/$product/config.toml)"
  exit 1
fi

# Upgrade the uv tools concurrently; sets <var> to 1 if its version changed.
tools=(shikiru-cli shikiri-yaku)
tool_vars=(cli_updated yaku_updated)
tool_before=()
cli_updated=0 yaku_updated=0
echo "${BOLD}Upgrade${RESET}"
for ((i=0; i<${#tools[@]}; i++)); do
  tool_before[i]=$(version "${tools[$i]}")
  begin_job "upgrading ${tools[i]}" uv tool upgrade "${tools[i]}"
done
wait_jobs
for ((i=0; i<${#tools[@]}; i++)); do
  tool="${tools[i]}"
  if [ "${J_STATUS[i]}" != 0 ]; then
    fail "$tool upgrade failed"; echo "${J_CAPTURED[i]}" | sed 's/^/    /'; continue
  fi
  after=$(version "$tool")
  if [ "${tool_before[i]}" != "$after" ]; then ok "$tool ${tool_before[i]} → $after"; printf -v "${tool_vars[i]}" 1
  else skip "$tool $after (up to date)"; fi
done
reset_jobs

# Upgrade the AI agents concurrently.
agents=(claude codex muse)
agent_casks=(claude-code@latest codex muse-code)
agent_updaters=(update update "")
agent_before=(); agent_skip=(); agent_job=()
for ((i=0; i<${#agents[@]}; i++)); do
  agent="${agents[i]}"; cask="${agent_casks[i]}"; updater="${agent_updaters[i]}"
  agent_before[i]=""; agent_skip[i]=""; agent_job[i]=-1
  bin=$(command -v "$agent" 2>/dev/null) || { agent_skip[i]="$agent (not installed)"; continue; }
  agent_before[i]=$(agent_version "$agent")
  cmd=()
  if [ -n "$cask" ] && owned_by_cask "$bin" "$cask"; then cmd=(brew upgrade --cask "$cask")
  elif [ -n "$updater" ]; then cmd=("$agent" "$updater")
  else agent_skip[i]="$agent ${agent_before[i]} (unsupported installation, not upgraded)"; continue; fi
  agent_job[i]=${#J_LABEL[@]}
  begin_job "upgrading $agent" "${cmd[@]}"
done
wait_jobs
for ((i=0; i<${#agents[@]}; i++)); do
  agent="${agents[i]}"
  if [ -n "${agent_skip[i]}" ]; then skip "${agent_skip[i]}"; continue; fi
  j="${agent_job[i]}"
  if [ "${J_STATUS[j]}" != 0 ]; then
    fail "$agent upgrade failed"; echo "${J_CAPTURED[j]}" | sed 's/^/    /'; continue
  fi
  after=$(agent_version "$agent")
  if [ "${agent_before[i]}" != "$after" ]; then ok "$agent ${agent_before[i]} → $after"
  else skip "$agent $after (up to date)"; fi
done
reset_jobs

# Project dirs of a product's components, from its config.toml.
product_projects() { sed -nE 's/^path *= *"(.*)"/\1/p' "$yaku_home/$1/config.toml"; }

# Project dirs of all running shikiru engines on this host.
running_projects() { shikiru ls --json | jq -r '.[] | select(.engine_state == "up") | .project_dir'; }

if [ -n "$product" ]; then
  products=("$product")
else
  products=()
  for dir in "$yaku_home"/*/; do [ -f "${dir}config.toml" ] && products+=("$(basename "$dir")"); done
fi

# Restart steps (shikiru projects and shikiri-yaku instances) are collected
# first, then run concurrently; the result lines print per product after.
# rk: row kind (h header, job restart, skip); rr: header name, job index or
# skip message; rl: result label of a restart job.
declare -a rk=() rr=() rl=()

# A project dir may appear in more than one product configuration; it is
# restarted only once, and every product that lists it shows that result.
# seen_projects/seen_job hold the restart job index per project dir;
# job_for_project sets J_FOR to the job index for a project dir.
declare -a seen_projects=() seen_job=()
J_FOR=-1
job_for_project() {
  local project="$1" k
  for ((k=0; k<${#seen_projects[@]}; k++)); do
    if [ "${seen_projects[k]}" = "$project" ]; then J_FOR="${seen_job[k]}"; return; fi
  done
  J_FOR=${#J_LABEL[@]}
  begin_job "shikiru $(basename "$project") restarting" shikiru --project "$project" restart --kill-session --force
  seen_projects+=("$project"); seen_job+=("$J_FOR")
}
claimed=""
for p in "${products[@]}"; do
  rk+=(h); rr+=("$p"); rl+=("")
  projects=$(product_projects "$p")
  claimed+="$projects"$'\n'
  while IFS= read -r project; do
    [ -z "$project" ] && continue
    if [ "$cli_updated" = 1 ]; then
      job_for_project "$project"
      rk+=(job); rr+=("$J_FOR"); rl+=("shikiru $(basename "$project") restarted")
    else
      rk+=(skip); rr+=("shikiru $(basename "$project") (no update)"); rl+=("")
    fi
  done <<< "$projects"
  if [ "$yaku_updated" = 1 ]; then
    j=${#J_LABEL[@]}
    begin_job "shikiri-yaku restarting" shikiri-yaku --product "$p" service restart
    rk+=(job); rr+=("$j"); rl+=("shikiri-yaku restarted")
  else
    rk+=(skip); rr+=("shikiri-yaku (no update)"); rl+=("")
  fi
done

# Running projects that belong to no product (only when no product was requested).
if [ -z "$product" ]; then
  others=$(running_projects | grep -vxFf <(echo "$claimed") )
  if [ -n "$others" ]; then
    rk+=(h); rr+=("(no product)"); rl+=("")
    while IFS= read -r project; do
      [ -z "$project" ] && continue
      if [ "$cli_updated" = 1 ]; then
        job_for_project "$project"
        rk+=(job); rr+=("$J_FOR"); rl+=("shikiru $(basename "$project") restarted")
      else
        rk+=(skip); rr+=("shikiru $(basename "$project") (no update)"); rl+=("")
      fi
    done <<< "$others"
  fi
fi

wait_jobs
for ((i=0; i<${#rk[@]}; i++)); do
  if [ "${rk[i]}" = h ]; then echo; echo "${BOLD}${CYAN}${rr[i]}${RESET}"; continue; fi
  if [ "${rk[i]}" = skip ]; then skip "${rr[i]}"; continue; fi
  j="${rr[i]}"
  if [ "${J_STATUS[j]}" = 0 ]; then ok "${rl[i]}"; else fail "${rl[i]}"; echo "${J_CAPTURED[j]}" | sed 's/^/    /'; fi
done
reset_jobs
