#!/bin/bash
# Stop the GSQ-RCO IQ3_XXS Strata on 8081 (does not touch 8080). Bring 8080 back with:
#   bash /home/yys/project/bigmodelproject/Strata-data/dflash2/scripts/start-8080-official.sh
set -u
. /home/yys/project/bigmodelproject/Strata-data/gsq/scripts/common-8081.sh
P=$(cat $GSQ_PIDF 2>/dev/null || true)
[ -n "${P:-}" ] && kill -TERM $P 2>/dev/null || true
pkill -TERM -f "$GSQ_CFG_PAT" 2>/dev/null || true
for i in $(seq 1 90); do gsq_running || break; sleep 1; done
if pgrep -f "$GSQ_ENG_PAT" >/dev/null; then pkill -TERM -f "$GSQ_ENG_PAT"; sleep 10; fi
if pgrep -f "$GSQ_ENG_PAT" >/dev/null; then pkill -KILL -f "$GSQ_ENG_PAT"; sleep 3; fi
rm -f $GSQ_PIDF
for i in $(seq 1 30); do ss -ltn | grep -q ':8081 ' || break; sleep 1; done
gsq_running && { echo "8081 still running:"; pgrep -af "$GSQ_ENG_PAT|$GSQ_CFG_PAT"; exit 1; }
echo "stopped gsq 8081"
