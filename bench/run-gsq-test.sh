#!/bin/bash
# One-shot test session: wait for build+prep+download, stop 8080, bench GSQ on 8081 (DFlash2 / no DFlash2 / ctx 262k), restore 8080 (always), re-bench 8080.
set -u
B=/home/yys/project/bigmodelproject
G=$B/Strata-data/gsq
S80=$B/Strata-data/dflash2/scripts
PY=/home/yys/.local/share/strata/components/control/0.1.75.2/python/bin/python3.12
SES=$G/session-$(date +%Y%m%d-%H%M%S); mkdir -p $SES
exec > >(tee -a $SES/run.log) 2>&1
log() { echo "[$(date '+%F %T %Z')] $*"; }
snap() { nvidia-smi --query-gpu=memory.used,memory.total --format=csv,noheader > $SES/vram-$1.txt; log "VRAM $1: $(cat $SES/vram-$1.txt)"; }
RESTORED=0
restore() {
  [ $RESTORED = 1 ] && return; RESTORED=1
  log "== restore 8080"
  bash $G/scripts/stop-8081-gsq.sh
  bash $S80/start-8080-official.sh
  log "== verify 8080"
  curl -s -m 30 http://127.0.0.1:8080/v1/models | tee $SES/verify-8080-models.json; echo
  curl -s -m 300 http://127.0.0.1:8080/v1/chat/completions -H 'Content-Type: application/json' \
    -d '{"model":"qwen4-35b-a3b","messages":[{"role":"user","content":"用一句话介绍你自己。"}],"max_tokens":512}' | tee $SES/verify-8080-chat.json; echo
  grep -q '"choices"' $SES/verify-8080-chat.json && log "8080 VERIFY OK" || log "8080 VERIFY FAILED"
}
trap restore EXIT
log "== wait build / prep / download"
while ! grep -q BUILD_OK $G/logs/build-sm86.log; do grep -q "FAILED\|error:" $G/logs/build-sm86.log && ! pgrep -f build-gsq.sh >/dev/null && { log "BUILD FAILED"; RESTORED=1; exit 1; }; sleep 30; done
while ! grep -q "PREP DONE" $G/logs/prep.log; do grep -q "FAILED\|NOT OK" $G/logs/prep.log && { log "PREP FAILED"; RESTORED=1; exit 1; }; sleep 30; done
while ! grep -q NGRAM_DONE $G/logs/dl.log; do grep -q "MISMATCH" $G/logs/dl.log && { log "DOWNLOAD FAILED"; RESTORED=1; exit 1; }; pgrep -f dl-gsq.sh >/dev/null || { log "DOWNLOAD STOPPED"; RESTORED=1; exit 1; }; sleep 30; done
log "all inputs ready"
snap before
cp $G/scripts/*.json $SES/
run_prof() { # profile label
  local P=$1 L=$2
  log "== start 8081 $P"
  if ! bash $G/scripts/start-8081-gsq.sh $P --stop-8080 --no-restore; then log "START $P FAILED"; return 1; fi
  sleep 5; snap $L-idle
  cp $G/logs/strata-engine-*.log $SES/ 2>/dev/null
  return 0
}
bench() { # port model label
  log "== bench $3"
  BENCH_THINK=1 BENCH_SERVER_SAMPLING=1 $PY $S80/bench_opt_think.py --port $1 --model $2 --label $3 --runs 3 --groups chat,code,zh,doc4k,doc32k --out $SES/bench-$3.json 2>&1 | tee $SES/bench-$3.log | grep -E "MEDIAN|DONE|error"
}
if run_prof dflash2 gsq-df2; then
  bench 8081 qwen4-35b-a3b-gsq gsq-df2
  snap gsq-df2-after
  log "== quality gsq-df2"; $PY $G/scripts/quality.py --port 8081 --model qwen4-35b-a3b-gsq --out $SES/quality-gsq-df2.json
  cp $(ls -t $G/logs/strata-serve-gsq-dflash2-8081-*.log | head -1) $SES/serve-gsq-df2.log
fi
bash $G/scripts/stop-8081-gsq.sh
if run_prof nodf2 gsq-nodf2; then
  bench 8081 qwen4-35b-a3b-gsq gsq-nodf2
  cp $(ls -t $G/logs/strata-serve-gsq-nodf2-8081-*.log | head -1) $SES/serve-gsq-nodf2.log
fi
bash $G/scripts/stop-8081-gsq.sh
if run_prof ctx262k gsq-ctx262k; then
  log "== ctx262k doc32k probe"
  BENCH_THINK=1 BENCH_SERVER_SAMPLING=1 $PY $S80/bench_opt_think.py --port 8081 --model qwen4-35b-a3b-gsq --label gsq-ctx262k --runs 1 --groups doc32k --out $SES/bench-gsq-ctx262k.json 2>&1 | grep -E "MEDIAN|error"
  cp $(ls -t $G/logs/strata-serve-gsq-ctx262k-8081-*.log | head -1) $SES/serve-gsq-ctx262k.log
fi
restore
snap 8080-idle
bench 8080 qwen4-35b-a3b official8080
log "== quality 8080"; $PY $G/scripts/quality.py --port 8080 --model qwen4-35b-a3b --out $SES/quality-8080.json
snap 8080-after
log "SESSION DONE $SES"
