#!/bin/bash
# Shared helpers for the GSQ-RCO IQ3_XXS server on 8081. Sourced, not run.
B=/home/yys/project/bigmodelproject
G=$B/Strata-data/gsq
GSQ_PIDF=$G/strata-gsq-8081.pid
GSQ_ENG_PAT='Strata-gsq/build-sm86/strata'
GSQ_CFG_PAT='gsq/scripts/gsq-.*-8081.*\.json'
PY=/home/yys/.local/share/strata/components/control/0.1.75.2/python/bin/python3.12
T=$B/Strata-gsq/terminal
gsq_running() { pgrep -f "$GSQ_ENG_PAT|$GSQ_CFG_PAT" >/dev/null; }
e8080_running() { pgrep -f 'Strata-dflash2/build-sm86/strata|dflash2-s6-8080.json|components/shapes/q4_lite/engine' >/dev/null || ss -ltn | grep -q ':8080 '; }
