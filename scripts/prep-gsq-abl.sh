#!/bin/bash
# Split and pack SC117 IQ3_XXS-abliterated shard 1 into Strata GSQ format (compat-bf16)
set -euo pipefail
B=/home/yys/project/bigmodelproject
T=$B/Strata-gsq-0230-3080opt/terminal
P=/home/yys/.local/share/strata/components/control/0.1.83/python/bin/python3.12
[ -x "$P" ] || P=python3
S1=/home/yys/models/Qwen4-35B-A3B-GSQ-RCO-abliterated-GGUF/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-abliterated-00001-of-00002.gguf
D=$B/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs-abliterated

mkdir -p "$D"
cd "$T"
nice -n 15 "$P" tools/qwen4_split_gguf.py --gguf "$S1" --out "$D/trunk40-GSQ-RCO-IQ3_XXS-abliterated.gguf"
nice -n 15 "$P" tools/iq_pack.py --gguf "$D/trunk40-GSQ-RCO-IQ3_XXS-abliterated.gguf" --out "$D/pack-GSQ-RCO-IQ3_XXS-abliterated" --compat-bf16
ls -lh "$D" "$D/pack-GSQ-RCO-IQ3_XXS-abliterated"
