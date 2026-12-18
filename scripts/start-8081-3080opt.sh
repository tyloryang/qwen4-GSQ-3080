#!/bin/bash
# Start 3080-optimized Qwen4-35B-A3B GSQ-RCO on 0.0.0.0:8081 (default: iq3xxs 320K full-VRAM; pass 'iq3s' for iq3s 229K).
set -eu
B=/home/yys/project/bigmodelproject
G=$B/Strata-data/gsq
PY=/home/yys/.local/share/strata/components/control/0.1.83/python/bin/python3.12
[ -x "$PY" ] || PY=python3
T=$B/Strata-gsq-0230-3080opt/terminal
QUANT="${1:-iq3xxs}"
if [ "$QUANT" = "iq3s" ]; then
  CFG=$G/scripts/gsq-iq3s-3080opt-229k-8081.json
elif [ "$QUANT" = "iq3xxs-abl" ] || [ "$QUANT" = "abl" ]; then
  CFG=$G/scripts/gsq-iq3xxs-abl-3080opt-320k-8081.json
else
  CFG=$G/scripts/gsq-iq3xxs-3080opt-320k-8081.json
fi

# Stop any running 8081 server cleanly
if pgrep -f 'server\.py.*--port 8081|Strata-gsq.*/strata --serve|strata-3080-author.*/strata --serve' >/dev/null; then
  echo "=== stopping existing 8081 ==="
  P=$(cat $G/strata-gsq-8081.pid 2>/dev/null || true)
  [ -n "${P:-}" ] && kill -TERM "$P" 2>/dev/null || true
  pkill -TERM -f 'server\.py.*--port 8081' 2>/dev/null || true
  for i in $(seq 1 45); do pgrep -f 'server\.py.*--port 8081' >/dev/null || break; sleep 1; done
  if pgrep -f 'build-sm86/strata --serve' >/dev/null; then
    pkill -TERM -f 'build-sm86/strata --serve' 2>/dev/null || true
    for i in $(seq 1 20); do pgrep -f 'build-sm86/strata --serve' >/dev/null || break; sleep 1; done
  fi
  if pgrep -f 'build-sm86/strata --serve' >/dev/null; then
    pkill -KILL -f 'build-sm86/strata --serve' 2>/dev/null || true
    sleep 2
  fi
  rm -f $G/strata-gsq-8081.pid
fi

export PATH="/usr/lib/wsl/lib:$PATH"
for i in $(seq 1 90); do
  U=$(nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits | head -1)
  [ "${U:-99999}" -lt 2500 ] && break
  sleep 1
done
echo "GPU memory used before launch: ${U:-unknown} MiB"

mkdir -p $G/logs $G/spill
LOG=$G/logs/strata-serve-3080opt-${QUANT}-8081-$(date +%Y%m%d-%H%M%S).log
cd "$T"
nohup setsid taskset -c 0-23 env -i HOME=/home/yys USER=yys LOGNAME=yys LANG=C.UTF-8 SHELL=/bin/bash \
  PATH=/home/yys/.local/bin:/usr/local/cuda-13.0/bin:/usr/lib/wsl/lib:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
  LD_LIBRARY_PATH=/usr/local/cuda-13.0/lib64 \
  HTTPS_PROXY=http://192.168.9.111:7890 HTTP_PROXY=http://192.168.9.111:7890 \
  "$PY" "$T/serve/server.py" --engine strata --config "$CFG" --port 8081 --host 0.0.0.0 --shutdown-timeout 30 \
  > "$LOG" 2>&1 < /dev/null &
echo $! > $G/strata-gsq-8081.pid
echo "launched pid $! quant $QUANT (log $LOG)"

ok=0
for i in $(seq 1 180); do
  if ! pgrep -f "$CFG" >/dev/null && [ "$i" -gt 6 ]; then tail -40 "$LOG"; echo "ERROR: server exited before ready"; exit 1; fi
  R=$(curl -s -m 120 http://127.0.0.1:8081/v1/chat/completions -H 'Content-Type: application/json' \
      -d '{"model":"qwen4-35b-a3b-gsq","messages":[{"role":"user","content":"Say OK."}],"max_tokens":16,"reasoning_effort":"none"}' 2>/dev/null || true)
  if echo "$R" | grep -q '"choices"'; then echo "8081 ready: $(echo "$R" | cut -c1-200)"; ok=1; break; fi
  sleep 5
done
[ "$ok" -eq 1 ] || { tail -40 "$LOG"; echo "ERROR: not ready within 15 minutes"; exit 1; }
echo "3080opt ($QUANT) is serving on 0.0.0.0:8081"
