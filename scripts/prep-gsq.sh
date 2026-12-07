#!/bin/bash
# Prepare GSQ-RCO IQ3_XXS for the Strata engine: trunk view (qwen4_split_gguf) + pack (iq_pack), tools from Strata-gsq (PR #8514 merged)
set -o pipefail
B=/home/yys/project/bigmodelproject
T=$B/Strata-gsq/terminal
P=$B/Strata-official-v0.2.27/terminal/.venv/bin/python
M=/home/yys/models/Qwen4-35B-A3B-GSQ-RCO-GGUF
S1=$M/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf
D=$B/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs
G=$B/Strata-data/gsq
mkdir -p $D
echo "== wait shard1 $(date)"
while [ ! -f $S1 ]; do grep -q "SHA_MISMATCH\|SIZE_MISMATCH" $G/logs/dl.log && { echo "DOWNLOAD NOT OK"; exit 1; }; sleep 20; done
cd $T
echo "== split $(date)"
nice -n 15 $P tools/qwen4_split_gguf.py --gguf $S1 --out $D/trunk40-GSQ-RCO-IQ3_XXS.gguf 2>&1 | tail -20 || { echo SPLIT FAILED; exit 1; }
echo "== pack $(date)"
nice -n 15 $P tools/iq_pack.py --gguf $D/trunk40-GSQ-RCO-IQ3_XXS.gguf --out $D/pack-GSQ-RCO-IQ3_XXS --compat-bf16 2>&1 | tail -20 || { echo PACK FAILED; exit 1; }
cp $B/Strata-data/qwen4-35b-a3b-iq4xs-official/expert-profile-40x256.bin $D/expert-profile-40x256.bin
ls -la $D $D/pack-GSQ-RCO-IQ3_XXS
echo "== PREP DONE $(date)"
