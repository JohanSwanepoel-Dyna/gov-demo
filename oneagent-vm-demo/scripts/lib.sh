# Shared helpers. Source from other scripts. Works on bash 3.2 (macOS) and 5 (Ubuntu).
# shellcheck shell=bash
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
STATE="$ROOT/.state"
mkdir -p "$STATE"
chmod 700 "$STATE"
if [ -f "$ROOT/config.env" ]; then set -a; . "$ROOT/config.env"; set +a; fi
log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# Run jobs in parallel. par_init, then par_start NAME cmd args... for each job, then par_wait.
# Output streams live, each line prefixed with the job name. While jobs run, par_wait prints a "still running" line
# every 15 seconds. It returns 1 if any job failed. Needs pipefail (the scripts that use it set -o pipefail).
par_init() { PAR_NAMES=(); PAR_PIDS=(); }
par_start() {
  local name=$1; shift
  ( "$@" 2>&1 | while IFS= read -r line; do printf '[%s] %s\n' "$name" "$line"; done ) &
  PAR_NAMES+=("$name"); PAR_PIDS+=($!)
}
par_wait() {
  local i p t=0 bad=0 running alive
  while :; do
    running=" $(jobs -pr | tr '\n' ' ') "; alive=""
    for i in "${!PAR_PIDS[@]}"; do case "$running" in *" ${PAR_PIDS[$i]} "*) alive="$alive ${PAR_NAMES[$i]}";; esac; done
    [ -n "$alive" ] || break
    sleep 1; t=$((t+1))
    [ $((t % 15)) -ne 0 ] || log "still running after ${t}s:$alive"
  done
  for p in "${PAR_PIDS[@]}"; do wait "$p" || bad=1; done
  return $bad
}
