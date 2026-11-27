#!/bin/bash
# Reports memory and CPU of the single running Quick Loop process.
# Physical footprint (what Activity Monitor calls "Memory") is the target metric;
# RSS includes shared framework pages and is informational only.
set -euo pipefail
if [[ "$(uname -s)" != Darwin ]]; then echo 'This measurement requires macOS.' >&2; exit 1; fi
pids="$(/usr/bin/pgrep -f '/Quick Loop\.app/Contents/MacOS/QuickLookHelper$' || true)"
if [[ -z "$pids" ]]; then echo 'Start Quick Loop first.' >&2; exit 1; fi
if [[ "$pids" == *$'\n'* ]]; then echo 'Multiple Quick Loop processes; quit extra copies and retry.' >&2; exit 1; fi
pid="$pids"
printf 'Quick Loop PID: %s  (%s, macOS %s, %s)\n' "$pid" "$(/usr/sbin/sysctl -n hw.model)" "$(/usr/bin/sw_vers -productVersion)" "$(/usr/bin/uname -m)"
/bin/ps -p "$pid" -o rss=,vsz=,%cpu=,time= | /usr/bin/awk '{printf "RSS: %.2f MiB  VSZ: %.0f MiB  CPU: %s%%  CPU time: %s\n", $1/1024, $2/1024, $3, $4}'
summary="$(/usr/bin/vmmap -summary "$pid" 2>&1)" || { printf '%s\n' "$summary"; exit 1; }
printf '%s\n' "$summary" | /usr/bin/grep -i 'physical footprint' || { echo 'Physical footprint not reported; use Activity Monitor.' >&2; exit 1; }
bytes="$(/usr/bin/footprint -p "$pid" -f bytes 2>/dev/null | /usr/bin/awk '/Footprint:/{for(i=1;i<NF;i++) if($i=="Footprint:"){print $(i+1); exit}}' || true)"
if [[ "$bytes" =~ ^[0-9]+$ ]]; then
  /usr/bin/awk -v b="$bytes" 'BEGIN{printf "Footprint: %d bytes = %.2f MB = %.2f MiB (target <= 15,000,000 bytes: %s)\n", b, b/1e6, b/1048576, (b<=15000000?"PASS":"FAIL")}'
fi
