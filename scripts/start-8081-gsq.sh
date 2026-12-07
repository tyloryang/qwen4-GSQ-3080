#!/bin/bash
# Start Qwen4-35B-A3B GSQ-RCO IQ3_XXS (ISTA-DASLab) on 0.0.0.0:8081, model id qwen4-35b-a3b-gsq.
# Engine: Strata-gsq (dflash2-local 6172a47b + PR #8514), sm_86. The 3080 holds only one Qwen4, so 8080 must be stopped first.
# usage: bash start-8081-gsq.sh [dflash2|nodf2|ctx262k] [--stop-8080] [--no-restore]
#   dflash2 (default): DFlash2 spec 6 (same flags as 8080) ; nodf2: no DFlash2 (--spec 2 suffix drafts) ; ctx262k: dflash2 with --max-context 262144
#   --stop-8080 : stop 8080 first; if 8081 then fails, 8080 is restarted (unless --no-restore)
# back to 8080: bash stop-8081-gsq.sh && bash /home/yys/project/bigmodelproject/Strata-data/dflash2/scripts/start-8080-official.sh
set -u
. /home/yys/project/bigmodelproject/Strata-data/gsq/scripts/common-8081.sh
PROF=dflash2; STOP80=0; RESTORE=1
for a in "$@"; do case $a in dflash2|nodf2|ctx262k) PROF=$a;; --stop-8080) STOP80=1;; --no-restore) RESTORE=0;; *) echo "unknown arg $a"; exit 2;; esac; done
case $PROF in dflash2) CFG=$G/scripts/gsq-dflash2-s6-8081.json;; nodf2) CFG=$G/scripts/gsq-nodf2-s2-8081.json;; ctx262k) CFG=$G/scripts/gsq-dflash2-s6-8081-ctx262k.json;; esac
S80=$B/Strata-data/dflash2/scripts
STOPPED80=0
fail() {
  echo "ERROR: $1" >&2
  bash $G/scripts/stop-8081-gsq.sh >/dev/null 2>&1 || true
  if [ $STOPPED80 = 1 ] && [ $RESTORE = 1 ]; then echo "restarting 8080"; bash $S80/start-8080-official.sh; fi
  exit 1
}
D=$B/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs
for f in $B/Strata-gsq/build-sm86/strata $CFG $D/trunk40-GSQ-RCO-IQ3_XXS.gguf $D/pack-GSQ-RCO-IQ3_XXS/index.txt $D/expert-profile-40x256.bin /home/yys/models/Qwen4-35B-A3B-GSQ-RCO-GGUF/Qwen4-35B-A3B-ngram-BF16.gguf; do
  [ -e $f ] || { echo "missing $f (nothing changed)"; exit 1; }
done
if gsq_running; then echo "gsq already running on 8081 (stop it first: bash $G/scripts/stop-8081-gsq.sh)"; exit 0; fi
if e8080_running; then
  [ $STOP80 = 1 ] || { echo "8080 is running and the 3080 holds one Qwen4 only. Re-run with --stop-8080 (nothing changed)"; exit 1; }
  echo "=== stopping 8080 ==="
  bash $S80/stop-8080-dflash2.sh || { echo "could not stop 8080"; exit 1; }
  STOPPED80=1
fi
for i in $(seq 1 90); do U=$(nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits | head -1); [ "${U:-99999}" -lt 2500 ] && break; sleep 1; done
[ "${U:-99999}" -lt 2500 ] || fail "GPU still occupied: ${U} MiB"
mkdir -p $G/logs
LOG=$G/logs/strata-serve-gsq-$PROF-8081-$(date +%Y%m%d-%H%M%S).log
cd $T || fail "cannot cd $T"
nohup setsid env -i HOME=/home/yys USER=yys LOGNAME=yys LANG=C.UTF-8 SHELL=/bin/bash \
  PATH=/home/yys/.local/bin:/usr/local/cuda-13.0/bin:/usr/lib/wsl/lib:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
  LD_LIBRARY_PATH=/usr/local/cuda-13.0/lib64 STRATA_DF2_HEAD=native \
  HTTPS_PROXY=http://192.168.9.111:7890 HTTP_PROXY=http://192.168.9.111:7890 \
  $PY $T/serve/server.py --engine strata --config $CFG --port 8081 --host 0.0.0.0 --shutdown-timeout 30 \
  > $LOG 2>&1 < /dev/null &
echo $! > $GSQ_PIDF
echo "launched pid $! profile $PROF (log $LOG)"
ok=0
for i in $(seq 1 180); do
  if ! gsq_running && [ $i -gt 6 ]; then tail -40 $LOG; fail "server exited before ready"; fi
  R=$(curl -s -m 120 http://127.0.0.1:8081/v1/chat/completions -H 'Content-Type: application/json' \
      -d '{"model":"qwen4-35b-a3b-gsq","messages":[{"role":"user","content":"Say OK."}],"max_tokens":16,"reasoning_effort":"none"}' 2>/dev/null || true)
  if echo "$R" | grep -q '"choices"'; then echo "8081 ready: $(echo $R | cut -c1-200)"; ok=1; break; fi
  sleep 5
done
[ $ok -eq 1 ] || { tail -40 $LOG; fail "not ready within 15 minutes"; }
echo "GSQ-RCO IQ3_XXS ($PROF) is serving on 0.0.0.0:8081"
