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
#   agent upgrades, and the restarts. Agent upgrades through one package
#   manager (brew, npm, apt) run one at a time. Restarts start only after the
#   tool upgrades, because they depend on whether the tools updated.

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
agent_version() {
  case "$1" in
    claude) DISABLE_AUTOUPDATER=1 "$1" --version 2>/dev/null | head -n 1 ;;
    muse) MUSE_NO_AUTO_UPDATE=1 "$1" --version 2>/dev/null | head -n 1 ;;
    agy) AGY_CLI_DISABLE_AUTO_UPDATE=true "$1" --version 2>/dev/null | head -n 1 ;;
    *) "$1" --version 2>/dev/null | head -n 1 ;;
  esac
}

# True if path $1 is directory $2 or inside it. An empty $2 matches nothing.
under() {
  [ -n "$2" ] || return 1
  case "$1" in "$2"|"$2"/*) return 0 ;; esac
  return 1
}

# True if executable $1 is the binary of Homebrew cask $2, i.e. it resolves into that cask's Caskroom directory.
owned_by_cask() {
  local caskroom
  caskroom=$(brew --caskroom 2>/dev/null) || return 1
  [ -n "$caskroom" ] || return 1
  under "$(readlink -f "$1")" "$(readlink -f "$caskroom")/$2"
}

# Looks up the Debian package that owns the exact path $1, with dpkg-query -S.
# Returns 0 and sets DPKG_SPEC to the package as dpkg names it, keeping any
# architecture (openai-codex-cli:amd64), when exactly one package owns the path.
# Returns 1 when no package owns it. Returns 2 and sets DPKG_REASON when the
# answer is unsafe to act on: a diverted file, several owners, or a path with
# glob characters (dpkg-query treats those as patterns).
dpkg_lookup() {
  local path=$1 out line owner="" n=0 diverted=0 re='^[a-z0-9][a-z0-9+.-]*(:[a-z0-9-]+)?$'
  DPKG_SPEC=""; DPKG_REASON=""
  [ -n "$path" ] || return 1
  command -v dpkg-query >/dev/null 2>&1 || return 1
  case "$path" in *'*'*|*'?'*|*'['*|*'\'*)
    DPKG_REASON="the path has glob characters"; return 2 ;;
  esac
  out=$(dpkg-query -S "$path" 2>/dev/null) || return 1
  while IFS= read -r line; do
    case "$line" in "diversion by "*|"local diversion "*) diverted=1; continue ;; esac
    [ "${line#*: }" = "$path" ] || continue
    owner=${line%%: *}
    n=$((n + 1))
  done <<EOF
$out
EOF
  if [ "$diverted" = 1 ]; then DPKG_REASON="the file is diverted"; return 2; fi
  [ "$n" = 0 ] && return 1
  if [ "$n" != 1 ] || [[ $owner == *,* ]]; then DPKG_REASON="several packages own it"; return 2; fi
  if ! [[ $owner =~ $re ]]; then DPKG_REASON="the owner name is not a package name"; return 2; fi
  DPKG_SPEC=$owner
  return 0
}

# Looks up dpkg ownership for the PATH entry and, when different, its resolved
# executable. A package owner for only the symlink does not prove that the
# executable it selects belongs to the same install, so that case is skipped.
dpkg_lookup_executable() {
  local path=$1 real=$2 path_rc target_rc path_spec path_reason target_spec target_reason
  DPKG_SPEC=""; DPKG_REASON=""
  dpkg_lookup "$path"; path_rc=$?; path_spec=$DPKG_SPEC; path_reason=$DPKG_REASON
  if [ -n "$real" ] && [ "$real" != "$path" ]; then
    dpkg_lookup "$real"; target_rc=$?; target_spec=$DPKG_SPEC; target_reason=$DPKG_REASON
  else
    target_rc=$path_rc; target_spec=$path_spec; target_reason=$path_reason
  fi

  if [ "$path_rc" = 2 ]; then
    DPKG_REASON="$path_reason (PATH entry $path)"; return 2
  fi
  if [ "$target_rc" = 2 ]; then
    DPKG_REASON="$target_reason (resolved target $real)"; return 2
  fi
  if [ "$path_rc" = 0 ] && [ "$target_rc" = 0 ]; then
    if [ "$path_spec" != "$target_spec" ]; then
      DPKG_REASON="the PATH entry and resolved target have conflicting owners ($path_spec and $target_spec)"
      return 2
    fi
    DPKG_SPEC=$path_spec
    return 0
  fi
  if [ "$path_rc" = 0 ]; then
    DPKG_REASON="the PATH entry is package-owned but its resolved target is not"
    return 2
  fi
  if [ "$target_rc" = 0 ]; then
    DPKG_SPEC=$target_spec
    return 0
  fi
  return 1
}

# Sets APT_PRIV to the prefix for apt-get: "" as root, "sudo -n" when sudo needs no
# password. Returns 1 otherwise. It never prompts for a password.
apt_privilege() {
  if [ "$(id -u)" = 0 ]; then APT_PRIV=""; return 0; fi
  if sudo -n true 2>/dev/null; then APT_PRIV="sudo -n"; return 0; fi
  return 1
}

# True if executable $1 is a Codex standalone install (upstream scripts/install/install.sh):
# $CODEX_HOME/packages/standalone/releases/<release>/bin/codex, where the release
# directory has its codex-package.json manifest. The launcher ~/.local/bin/codex
# links to the same file through packages/standalone/current.
codex_standalone() {
  local releases rest rel
  releases=$(readlink -f "${CODEX_HOME:-$HOME/.codex}/packages/standalone/releases") || return 1
  under "$1" "$releases" || return 1
  rest=${1#"$releases"/}
  case "$rest" in */bin/codex) ;; *) return 1 ;; esac
  rel=${rest%/bin/codex}
  case "$rel" in ""|*/*) return 1 ;; esac
  [ -f "$releases/$rel/codex-package.json" ]
}

# True if executable $1 is Meta's Muse launcher with its matching installed
# binary and state file. The official launcher uses this layout for updates.
muse_native() {
  local launcher=$1 dir version
  [ "${launcher##*/}" = muse ] || return 1
  [ -x "$launcher" ] && [ "$(head -n 1 "$launcher" 2>/dev/null)" = "#!/usr/bin/env bash" ] || return 1
  grep -Fq 'MUSE_SYNC_UPDATE' "$launcher" 2>/dev/null || return 1
  grep -Fq 'MUSE_LAUNCHER_INSTALL' "$launcher" 2>/dev/null || return 1
  dir=${launcher%/*}
  [ -r "$dir/.muse-version" ] || return 1
  IFS= read -r version <"$dir/.muse-version" || return 1
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+-R[0-9]+(\.[0-9]+)?$ ]] || return 1
  [ -x "$dir/muse-bin-$version" ]
}

# True if agent $1, resolved to executable $2, has a native install that its own
# updater is documented or verified to handle. Anything else is not upgraded.
#   claude  its native installer layout: a file under ~/.local/share/claude/versions
#   codex   its standalone installer layout (see codex_standalone); codex update
#   muse    its official launcher and matching versioned binary (see muse_native)
#   agy     no verified native layout: its installer records no provenance marker
native_ok() {
  [ -n "$2" ] || return 1
  case "$1" in
    claude) under "$2" "$(readlink -f "$HOME/.local/share/claude/versions")" ;;
    codex) codex_standalone "$2" ;;
    muse) muse_native "$2" ;;
    *) return 1 ;;
  esac
}

# Guidance printed with a skipped agent whose install no method verifies.
unknown_hint() {
  case "$1" in
    claude) echo "run the native installer or the package manager that installed it" ;;
    codex) echo "rerun the standalone installer or use the package manager that installed it" ;;
    muse) echo "use its official launcher installer or the method that installed it" ;;
    agy) echo "use the method that installed it; if that was Google's installer, run agy update" ;;
    *) echo "use the method that installed it" ;;
  esac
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

# Upgrade the AI agents. classify_agent picks each agent's method from the
# executable that PATH selects. The cask, npm and apt updates each run as one
# lane, one command after another, because brew, npm and apt hold locks. Lanes
# and native updaters run concurrently.
if [ "$no_agents" = 0 ]; then
echo
echo "${BOLD}${CYAN}agents${RESET}"
agents=(claude codex muse agy)
agent_casks=(claude-code@latest codex muse-code antigravity-cli)
agent_npm=(@anthropic-ai/claude-code @openai/codex "" "")
agent_method=(); agent_target=(); agent_skip=(); agent_before=()
UPGRADE_DIR=$(mktemp -d) || { fail "cannot create a temporary directory"; exit 1; }
trap 'rm -rf "$UPGRADE_DIR"' EXIT
npm_root=$(npm root -g 2>/dev/null) || npm_root=""

# Sets agent_method, agent_target, agent_skip and agent_before for agent $1.
# Methods, checked in this order:
#   cask    the executable is inside the agent's Homebrew cask (Caskroom)
#   apt     a Debian package owns the executable; the package name comes from dpkg
#   npm     the executable is inside the agent's package in the npm global root
#   native  the agent's own updater handles this install (see native_ok)
# Anything else is "none": it is skipped with a message.
classify_agent() {
  local i=$1 agent bin real ver npm_pkg rc target_label
  agent="${agents[i]}"
  agent_method[i]=none; agent_target[i]=""; agent_skip[i]=""
  if ! bin=$(command -v "$agent" 2>/dev/null); then
    agent_skip[i]="$agent (not installed)"; return
  fi
  real=$(readlink -f "$bin" 2>/dev/null) || real=""
  ver="$agent"
  if [ -n "${agent_casks[i]}" ] && owned_by_cask "$bin" "${agent_casks[i]}"; then
    agent_method[i]=cask; agent_target[i]=${agent_casks[i]}
    agent_before[i]=$(agent_version "$agent"); ver="$agent ${agent_before[i]}"; return
  fi
  rc=1
  dpkg_lookup_executable "$bin" "$real"; rc=$?
  if [ "$rc" = 2 ]; then
    target_label=${real:-unresolved target}
    agent_skip[i]="$agent (apt ownership of $bin or $target_label is unclear: $DPKG_REASON; not upgraded: inspect both paths with dpkg -S)"
    return
  fi
  if [ "$rc" = 0 ]; then
    agent_before[i]=$(agent_version "$agent"); ver="$agent ${agent_before[i]}"
    if apt_privilege; then agent_method[i]=apt; agent_target[i]=$DPKG_SPEC
    else agent_skip[i]="$ver (apt package $DPKG_SPEC needs root, not upgraded: run sudo apt-get install --only-upgrade $DPKG_SPEC)"
    fi
    return
  fi
  npm_pkg=${agent_npm[i]}
  if [ -n "$npm_pkg" ] && [ -n "$npm_root" ] && [ -n "$real" ] \
      && under "$real" "$(readlink -f "$npm_root")/$npm_pkg"; then
    agent_method[i]=npm; agent_target[i]=$npm_pkg
    agent_before[i]=$(agent_version "$agent"); ver="$agent ${agent_before[i]}"; return
  fi
  if native_ok "$agent" "$real"; then
    agent_method[i]=native; agent_target[i]=$agent
    agent_before[i]=$(agent_version "$agent"); ver="$agent ${agent_before[i]}"; return
  fi
  agent_skip[i]="$agent (unknown installation at $bin, not upgraded: $(unknown_hint "$agent"))"
}

# Runs agent $1's update; its exit status goes to status.$1 and its output to out.$1.
run_update() {
  local i=$1
  case "${agent_method[i]}" in
    cask) brew upgrade --cask "${agent_target[i]}" ;;
    npm) npm install -g "${agent_target[i]}@latest" ;;
    apt) $APT_PRIV env DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=60 install --only-upgrade -y "${agent_target[i]}" ;;
    native)
      if [ "${agents[i]}" = muse ]; then MUSE_NO_AUTO_UPDATE=0 MUSE_SYNC_UPDATE=1 "${agents[i]}" --version
      else "${agents[i]}" update
      fi
      ;;
  esac >"$UPGRADE_DIR/out.$i" 2>&1
  echo $? >"$UPGRADE_DIR/status.$i"
}

# Runs the updates of the agents given by index, one after another.
run_lane() {
  local i
  for i in "$@"; do run_update "$i"; done
}

# Prints the agent names of the given indexes, comma-separated.
agent_names() {
  local out="" i
  for i in "$@"; do out="${out:+$out, }${agents[i]}"; done
  printf '%s' "$out"
}

for ((i=0; i<${#agents[@]}; i++)); do classify_agent "$i"; done
for method in cask npm apt; do
  lane=()
  for ((i=0; i<${#agents[@]}; i++)); do
    if [ "${agent_method[i]}" = "$method" ]; then lane+=("$i"); fi
  done
  if [ "${#lane[@]}" != 0 ]; then begin_job "upgrading $(agent_names "${lane[@]}")" run_lane "${lane[@]}"; fi
done
for ((i=0; i<${#agents[@]}; i++)); do
  if [ "${agent_method[i]}" = native ]; then begin_job "upgrading ${agents[i]}" run_lane "$i"; fi
done
wait_jobs
for ((i=0; i<${#agents[@]}; i++)); do
  agent="${agents[i]}"
  if [ "${agent_method[i]}" = none ]; then skip "${agent_skip[i]}"; continue; fi
  if [ "$(cat "$UPGRADE_DIR/status.$i" 2>/dev/null)" != 0 ]; then
    fail "$agent upgrade failed"; sed 's/^/    /' "$UPGRADE_DIR/out.$i" 2>/dev/null; continue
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
