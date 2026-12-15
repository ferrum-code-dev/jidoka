#!/bin/bash
# Upgrade tools and AI agents, restart what changed.
# Usage: jidoka upgrade [--no-agents] [product]
#   --no-agents  skip the AI agents
#   product      restart only that product's instances
#
#   Upgrades shikiru-cli, shikiri-yaku and the installed AI agents (claude, codex, muse, agy).
#   product given:   restart only that product's shikiru projects and shikiri-yaku instance
#   product omitted: restart configured shikiru projects, other live tmux-backed
#                    shikiru projects, and every configured shikiri-yaku instance
#
#   Steps run concurrently within each category: the tool upgrades, the
#   agent upgrades, and the restarts. Restarts start only after the tool
#   upgrades, because they depend on whether the tools updated.

product=""
no_agents=0
for arg in "$@"; do
  case "$arg" in
    --no-agents) no_agents=1 ;;
    -*) echo "Unknown option: $arg" >&2; exit 1 ;;
    *)
      if [ -n "$product" ]; then
        echo "Usage: jidoka upgrade [--no-agents] [product]" >&2
        exit 1
      fi
      product="$arg"
      ;;
  esac
done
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
tool_before=(); tool_job=()
cli_updated=0 yaku_updated=0
command -v uv >/dev/null || { fail "uv not found"; exit 1; }
echo "${BOLD}${CYAN}tools${RESET}"
for ((i=0; i<${#tools[@]}; i++)); do
  tool_before[i]=$(version "${tools[$i]}")
  tool_job[i]=-1
  [ -n "${tool_before[i]}" ] || continue
  tool_job[i]=${#J_LABEL[@]}
  begin_job "upgrading ${tools[i]}" uv tool upgrade "${tools[i]}"
done
wait_jobs
for ((i=0; i<${#tools[@]}; i++)); do
  tool="${tools[i]}"; j="${tool_job[i]}"
  if [ "$j" = -1 ]; then skip "$tool (not installed)"; continue; fi
  if [ "${J_STATUS[j]}" != 0 ]; then
    fail "$tool upgrade failed"; echo "${J_CAPTURED[j]}" | sed 's/^/    /'; continue
  fi
  after=$(version "$tool")
  if [ "${tool_before[i]}" != "$after" ]; then ok "$tool ${tool_before[i]} → $after"; printf -v "${tool_vars[i]}" 1
  else skip "$tool $after (up to date)"; fi
done
reset_jobs

# Upgrade the AI agents concurrently.
if [ "$no_agents" = 0 ]; then
echo
echo "${BOLD}${CYAN}agents${RESET}"
agents=(claude codex muse agy)
agent_casks=(claude-code@latest codex muse-code antigravity-cli)
agent_updaters=(update update "" update)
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
fi

# Project dirs of a product's components, from its config.toml.
product_projects() { sed -nE 's/^path *= *"(.*)"/\1/p' "$yaku_home/$1/config.toml"; }

# Discover live engines from tmux without opening a project's state database.
running_projects() {
  LC_ALL=C python3 - <<'PY'
import fcntl
import os
from pathlib import Path
import subprocess
import sys

try:
    sessions = subprocess.run(
        ["tmux", "-u", "list-sessions", "-F", "#{session_id} #{session_name}"],
        capture_output=True, text=True, errors="surrogateescape",
    )
except OSError as error:
    sys.exit(str(error))

if sessions.returncode:
    error = sessions.stderr.strip()
    if error.startswith("no server running on ") or (
        error.startswith("error connecting to ") and error.endswith("(No such file or directory)")
    ):
        sys.exit(0)
    sys.exit(error or f"tmux list-sessions exited with status {sessions.returncode}")

failed = False
for row in sessions.stdout.splitlines():
    session_id, _, name = row.partition(" ")
    if not name.startswith("[shikiru] "):
        continue
    result = subprocess.run(
        ["tmux", "-u", "show-environment", "-t", session_id, "SHIKIRU_PROJECT_DIR"],
        capture_output=True, text=True, errors="surrogateescape",
    )
    key, _, project = result.stdout.rstrip("\n").partition("=")
    if (
        result.returncode
        or key != "SHIKIRU_PROJECT_DIR"
        or not os.path.isabs(project)
        or "\n" in project
    ):
        detail = result.stderr.strip() or "missing or invalid SHIKIRU_PROJECT_DIR"
        print(f"{name}: {detail}", file=sys.stderr)
        failed = True
        continue
    try:
        with (Path(project) / ".shikiru" / "engine.lock").open("rb") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                print(project)
    except FileNotFoundError:
        continue
    except OSError as error:
        print(f"{name}: {error}", file=sys.stderr)
        failed = True
sys.exit(failed)
PY
}

if [ -n "$product" ]; then
  products=("$product")
else
  products=()
  for dir in "$yaku_home"/*/; do [ -f "${dir}config.toml" ] && products+=("$(basename "$dir")"); done
fi

# Discover before launching any restarts. Keep projects from readable sessions
# even if another session fails to inspect.
discovered=""
if [ -z "$product" ]; then
  discovered=$(running_projects) || fail "Shikiru discovery incomplete"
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
  rk+=(h); rr+=("product: $p"); rl+=("")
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

# Running projects that belong to no product.
if [ -n "$discovered" ]; then
  others=$(printf '%s\n' "$discovered" | grep -vxFf <(printf '%s' "$claimed"))
  if [ -n "$others" ]; then
    rk+=(h); rr+=("standalone"); rl+=("")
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
