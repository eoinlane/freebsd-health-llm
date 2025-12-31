#!/bin/sh
PATH="/sbin:/bin:/usr/sbin:/usr/bin:/usr/local/sbin:/usr/local/bin"
export PATH

set -eu

TS="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
HOST="$(hostname)"
OUTDIR="/var/log/health"
OUT="$OUTDIR/snap-${TS}.txt"

mkdir -p "$OUTDIR"
umask 007

chown root:eoin "$OUTDIR"
chmod 0770 "$OUTDIR"
umask 007


# Prefer GNU coreutils timeout ("gtimeout") on FreeBSD; fall back to "timeout" if present.
TIMEOUT_CMD=""
if command -v gtimeout >/dev/null 2>&1; then
  TIMEOUT_CMD="gtimeout"
elif command -v timeout >/dev/null 2>&1; then
  TIMEOUT_CMD="timeout"
fi

run_with_timeout() {
  # usage: run_with_timeout <seconds> <command...>
  _secs="$1"; shift
  if [ -n "$TIMEOUT_CMD" ]; then
    "$TIMEOUT_CMD" "$_secs" "$@"
  else
    "$@"
  fi
}

{
  echo "context: <briefly describe what happened / what you observed before running this snapshot>"
  echo "goal: <what do you want to diagnose or understand?>"
  echo "suspected_area: <cpu|mem|disk|zfs|network|gpu|suspend|other>"
  echo

  echo "timestamp: $TS"
  echo "host: $HOST"
  echo

  echo "== uptime/load =="
  uptime || true
  echo

  echo "== df =="
  df -h || true
  echo

  echo "== loadavg =="
  sysctl -n vm.loadavg 2>/dev/null || true
  echo

  echo "== cpu summary =="
  sysctl -n kern.cp_time 2>/dev/null || true
  echo

  echo "== top procs by cpu =="
  ps -axo %cpu,pid,user,command | head -n 1 || true
  ps -axo %cpu,pid,user,command | sort -nr | head -n 15 || true
  echo

  echo "== top procs by mem =="
  ps -axo %mem,rss,pid,user,command | head -n 1 || true
  ps -axo %mem,rss,pid,user,command | sort -nr | head -n 15 || true
  echo

  echo "== vmstat (sampled) =="
  run_with_timeout 6 vmstat -H 1 3 || echo "vmstat timed out/failed"
  echo

  echo "== vmstat (summary top) =="
  vmstat -s 2>/dev/null | sed -n '1,40p' || true
  echo

  echo "== intr (top) =="
  vmstat -i 2>/dev/null | sed -n '1,25p' || true
  echo

  echo "== iostat =="
  # FreeBSD iostat: iostat [options] [drives] [interval [count]]
  # count must be >= 1. Use interval=1 count=2.
  run_with_timeout 6 iostat -x -c 1 2 2>/dev/null \
    || run_with_timeout 6 iostat 1 2 2>/dev/null \
    || echo "iostat timed out/failed"
  echo

  echo "== zpool iostat (1s x 5) =="
  run_with_timeout 8 zpool iostat -v 1 5 2>/dev/null || echo "zpool iostat failed"
  echo

  echo "== zpool status =="
  zpool status -x 2>/dev/null || true
  zpool status 2>/dev/null || true
  echo

  echo "== zfs list (top) =="
  zfs list 2>/dev/null | sed -n '1,40p' || true
  echo

  echo "== arc summary (sysctl) =="
  sysctl -n kstat.zfs.misc.arcstats.size 2>/dev/null | awk '{print "arc_size_bytes:", $1}' || true
  sysctl -n kstat.zfs.misc.arcstats.hits 2>/dev/null | awk '{print "arc_hits:", $1}' || true
  sysctl -n kstat.zfs.misc.arcstats.misses 2>/dev/null | awk '{print "arc_misses:", $1}' || true
  echo

  echo "== recent dmesg (last 200 lines) =="
  run_with_timeout 8 dmesg -a | tail -n 200 || echo "dmesg timed out/failed"
  echo

  echo "== /var/log/messages (last 200 lines) =="
  tail -n 200 /var/log/messages 2>/dev/null || true
  echo

  echo "== network errors (igc0) =="
  ifconfig igc0 2>/dev/null | egrep -i 'errors|dropped|collisions|overruns' || true
  echo

  echo "== sockets (top 40) =="
  sockstat -4 -6 2>/dev/null | sed -n '1,40p' || true
} > "$OUT"

echo "$OUT"

