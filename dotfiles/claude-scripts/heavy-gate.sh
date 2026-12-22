#!/bin/bash
# Claude Code PreToolUse hook for the Bash tool.
#
# Blocks a heavy command (tests, type checks, builds, installs, git push) when
# another heavy run is already going anywhere on this machine, or when little
# memory is free. Every Claude session in every worktree runs this, so two
# sessions cannot stack test runs and freeze the computer.
#
# stdin: the hook's JSON. exit 0 = run it. exit 2 = block; stderr goes to Claude.
# It checks only when a command starts. Tune with:
#   HEAVY_GATE_MIN_FREE_GB  (default 4)   block under this much free memory
#   HEAVY_GATE_OFF=1                      allow everything
[ -n "$HEAVY_GATE_OFF" ] && exit 0
MIN_FREE_GB=${HEAVY_GATE_MIN_FREE_GB:-4}

cmd=$(python3 -c 'import json,sys; print(json.load(sys.stdin).get("tool_input",{}).get("command",""))' 2>/dev/null) || exit 0
HEAVY='(^|[ ;&|(])((pnpm|npx|yarn|npm) (exec |run |-s |--filter [^ ]+ )*(vitest|test[^ ]*|check-types|build|install|i)([ ;&|)]|$)|vitest run|turbo run (test|build|check-types)|git push)'
echo "$cmd" | grep -qE "$HEAVY" || exit 0

running=$(ps -axo pid=,comm=,args= | awk '
  { comm=$2; args=$0 }
  comm ~ /node$/ && args ~ /vitest/ { print $1; next }
  comm ~ /node$/ && args ~ /\/bin\/tsc( |$)/ { print $1; next }
  comm ~ /turbo$/ && args ~ /(test|check-types|build)/ { print $1; next }')
count=$(printf '%s' "$running" | grep -c .)
where=""
if [ "$count" -gt 0 ]; then
  where=$(printf '%s\n' "$running" | head -30 | while read -r p; do lsof -a -p "$p" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p'; done \
    | sed -E 's#^.*/Projects/[^/]+/([^/]+).*#\1#' | sort | uniq -c | sort -rn | awk '{printf "%s (%s) ", $2, $1}')
fi
page=$(sysctl -n hw.pagesize)
free_gb=$(vm_stat | awk -v p="$page" '/Pages free|Pages inactive|Pages speculative|Pages purgeable/ {gsub("\\.","",$NF); s+=$NF} END {printf "%.1f", s*p/1073741824}')
swap_gb=$(sysctl -n vm.swapusage | awk '{for(i=1;i<=NF;i++) if($i=="used") {v=$(i+2); gsub("M","",v); printf "%.1f", v/1024}}')
state="free ${free_gb} GB, swap used ${swap_gb} GB, heavy processes running: ${count} ${where}"

if [ "$count" -gt 0 ]; then
  echo "BLOCKED by heavy-gate: another heavy run is going on this machine. ${state}. Do not retry in a loop: tell the user, wait for that run to end, then run this." >&2
  exit 2
fi
if awk -v f="$free_gb" -v m="$MIN_FREE_GB" 'BEGIN{exit !(f<m)}'; then
  echo "BLOCKED by heavy-gate: under ${MIN_FREE_GB} GB free. ${state}. Tell the user; run it later or smaller (TEST_CONCURRENCY=1 VITEST_MAX_WORKERS=2)." >&2
  exit 2
fi
exit 0
