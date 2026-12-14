#!/usr/bin/env bash
# Check CPU, memory, disk and load, log the result and report it by exit code.
set -euo pipefail
export LC_ALL=C

# An unexpected failure must not look like "warning" (1) or "critical" (2).
trap 'echo "system_health: failed at line $LINENO" >&2; exit 3' ERR

CPU_LIMIT=90
MEM_LIMIT=85
DISK_LIMIT=80
CRIT_LIMIT=95
LOG_FILE=${LOG_FILE:-health_log.txt}
MAX_BYTES=1048576
KEEP=5
FORMAT=text

usage() {
  cat <<USAGE
Usage: ${0##*/} [options]

  --cpu N        CPU warning threshold in percent (default $CPU_LIMIT)
  --mem N        Memory warning threshold in percent (default $MEM_LIMIT)
  --disk N       Disk warning threshold in percent (default $DISK_LIMIT)
  --critical N   Critical threshold for all three (default $CRIT_LIMIT)
  --json         Print and log one JSON object per run
  --log FILE     Log file (default health_log.txt, or \$LOG_FILE)
  --max-size N   Rotate when the log reaches N bytes (default $MAX_BYTES)
  --keep N       Number of rotated files to keep (default $KEEP)
  -h, --help     Show this help

Exit codes: 0 healthy, 1 warning, 2 critical, 3 script or usage error.
A value above a threshold triggers it.
USAGE
}

die() {
  echo "system_health: $*" >&2
  exit 3
}

# need_number <flag> <value> <min> <max>
need_number() {
  if ! [[ $2 =~ ^(0|[1-9][0-9]{0,11})$ ]] || (($2 < $3 || $2 > $4)); then
    die "$1 needs a whole number from $3 to $4"
  fi
}

while (($#)); do
  case $1 in
    --cpu) need_number "$1" "${2-}" 0 100; CPU_LIMIT=$2; shift 2 ;;
    --mem) need_number "$1" "${2-}" 0 100; MEM_LIMIT=$2; shift 2 ;;
    --disk) need_number "$1" "${2-}" 0 100; DISK_LIMIT=$2; shift 2 ;;
    --critical) need_number "$1" "${2-}" 0 100; CRIT_LIMIT=$2; shift 2 ;;
    --max-size) need_number "$1" "${2-}" 1 999999999999; MAX_BYTES=$2; shift 2 ;;
    --keep) need_number "$1" "${2-}" 1 100; KEEP=$2; shift 2 ;;
    --log) [[ -n ${2-} ]] || die "--log needs a file name"; LOG_FILE=$2; shift 2 ;;
    --json) FORMAT=json; shift ;;
    -h | --help) usage; exit 0 ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
done

# Usage in percent over a one second sample of /proc/stat.
cpu_usage() {
  local u n s idle io irq sirq steal t1 t2 i1 i2
  read -r _ u n s idle io irq sirq steal _ </proc/stat
  t1=$((u + n + s + idle + io + irq + sirq + steal)) i1=$((idle + io))
  sleep 1
  read -r _ u n s idle io irq sirq steal _ </proc/stat
  t2=$((u + n + s + idle + io + irq + sirq + steal)) i2=$((idle + io))
  if ((t2 == t1)); then
    echo 0
  else
    echo $((100 * ((t2 - t1) - (i2 - i1)) / (t2 - t1)))
  fi
}

# MemAvailable counts reclaimable cache as free memory.
mem_usage() {
  awk '/^MemTotal:/ {t = $2} /^MemAvailable:/ {a = $2} END {printf "%d\n", (t - a) * 100 / t}' /proc/meminfo
}

# "percent<TAB>mount point" for every real filesystem. Memory-backed and
# read-only image filesystems are skipped, as squashfs is always 100% full.
disk_usage() {
  df -P -x tmpfs -x devtmpfs -x squashfs |
    awk 'NR > 1 && $5 ~ /%$/ {
      pct = $5; sub(/%/, "", pct)
      mount = $6; for (i = 7; i <= NF; i++) mount = mount " " $i
      printf "%s\t%s\n", pct, mount
    }'
}

# "pid<TAB>rss_kb<TAB>mem_percent<TAB>command", largest first. awk reads all
# input, so ps never gets SIGPIPE under pipefail.
top_processes() {
  ps -eo pid=,rss=,%mem=,comm= --sort=-rss |
    awk 'NR <= 5 {
      name = $4; for (i = 5; i <= NF; i++) name = name " " $i
      printf "%s\t%s\t%s\t%s\n", $1, $2, $3, name
    }'
}

json_string() {
  local s=${1//\\/\\\\}
  s=${s//\"/\\\"}
  s=${s//[[:cntrl:]]/ }
  printf '"%s"' "$s"
}

STATUS=0
WARNINGS=()

# check <name> <value> <warning threshold>
check() {
  local name=$1 value=$2 limit=$3 critical=$CRIT_LIMIT
  # A warning threshold set above the critical one raises the critical one too.
  if ((limit > critical)); then critical=$limit; fi
  if ((value > critical)); then
    WARNINGS+=("[WARNING] $name is ${value}%, above the critical threshold ${critical}%")
    STATUS=2
  elif ((value > limit)); then
    WARNINGS+=("[WARNING] $name is ${value}%, above the threshold ${limit}%")
    if ((STATUS < 1)); then STATUS=1; fi
  fi
}

# Shift health_log.txt -> .1 -> .2 ... and drop the oldest.
rotate_log() {
  [[ -f $LOG_FILE ]] || return 0
  (($(stat -c %s "$LOG_FILE") >= MAX_BYTES)) || return 0
  local i
  for ((i = KEEP - 1; i >= 1; i--)); do
    if [[ -f $LOG_FILE.$i ]]; then mv -f "$LOG_FILE.$i" "$LOG_FILE.$((i + 1))"; fi
  done
  mv -f "$LOG_FILE" "$LOG_FILE.1"
}

# Plain assignments, so that a failing command stops the script.
timestamp=$(date -u +%Y-%m-%dT%H:%M:%SZ)
host=$(uname -n)
cpu=$(cpu_usage)
mem=$(mem_usage)
read -r load1 load5 load15 _ </proc/loadavg
disks=$(disk_usage)
processes=$(top_processes)

check "CPU usage" "$cpu" "$CPU_LIMIT"
check "Memory usage" "$mem" "$MEM_LIMIT"
while IFS=$'\t' read -r pct mount; do
  if [[ -n $pct ]]; then check "Disk usage of $mount" "$pct" "$DISK_LIMIT"; fi
done <<<"$disks"

names=(healthy warning critical)

text_report() {
  echo "=== $timestamp host=$host status=${names[STATUS]} ==="
  echo "CPU: ${cpu}%  Memory: ${mem}%  Load: $load1 $load5 $load15"
  echo "Disks:"
  while IFS=$'\t' read -r pct mount; do
    if [[ -n $pct ]]; then echo "  ${pct}%  $mount"; fi
  done <<<"$disks"
  echo "Top 5 processes by memory (PID, RSS KB, %MEM, command):"
  while IFS=$'\t' read -r pid rss pmem name; do
    echo "  $pid  $rss  $pmem  $name"
  done <<<"$processes"
  if ((${#WARNINGS[@]})); then printf '%s\n' "${WARNINGS[@]}"; fi
}

json_report() {
  local sep='' pct mount pid rss pmem name warning
  printf '{"timestamp":"%s","host":%s,"status":"%s","cpu_percent":%d,"memory_percent":%d' \
    "$timestamp" "$(json_string "$host")" "${names[STATUS]}" "$cpu" "$mem"
  printf ',"load":[%s,%s,%s],"disks":[' "$load1" "$load5" "$load15"
  while IFS=$'\t' read -r pct mount; do
    if [[ -z $pct ]]; then continue; fi
    printf '%s{"mount":%s,"used_percent":%d}' "$sep" "$(json_string "$mount")" "$pct"
    sep=,
  done <<<"$disks"
  printf '],"top_processes":['
  sep=''
  while IFS=$'\t' read -r pid rss pmem name; do
    printf '%s{"pid":%d,"rss_kb":%d,"mem_percent":%s,"command":%s}' \
      "$sep" "$pid" "$rss" "$pmem" "$(json_string "$name")"
    sep=,
  done <<<"$processes"
  printf '],"warnings":['
  sep=''
  for warning in "${WARNINGS[@]}"; do
    printf '%s%s' "$sep" "$(json_string "$warning")"
    sep=,
  done
  printf ']}\n'
}

if [[ $FORMAT == json ]]; then
  report=$(json_report)
else
  report=$(text_report)
fi
printf '%s\n' "$report"
# In JSON mode stdout stays valid JSON, so warnings are repeated on stderr.
if [[ $FORMAT == json ]] && ((${#WARNINGS[@]})); then
  printf '%s\n' "${WARNINGS[@]}" >&2
fi

mkdir -p "$(dirname "$LOG_FILE")"
# The lock stops two runs from rotating the log at the same time.
exec 9>>"$LOG_FILE.lock"
flock -w 10 9 || die "could not lock $LOG_FILE"
rotate_log
printf '%s\n' "$report" >>"$LOG_FILE"

exit "$STATUS"
