#!/bin/bash
# Download SC117/Qwen4-35B-A3B-abliterated-GSQ-RCO-GGUF IQ3_XXS-abliterated shard 1 (sha256 verified)
set -euo pipefail
M="${MODEL_DIR:-/home/yys/models/Qwen4-35B-A3B-GSQ-RCO-abliterated-GGUF}"
REV="main"
FILE="Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-abliterated-00001-of-00002.gguf"
SIZE="15537914144"
SHA="8c10000e08a4c97def0fdddf0aeda3bb9c801c832eb256d56aee03c0b5e4b4f3"
HF_URL="https://huggingface.co/SC117/Qwen4-35B-A3B-abliterated-GSQ-RCO-GGUF/resolve/$REV/$FILE"
MIRROR_URL="https://hf-mirror.com/SC117/Qwen4-35B-A3B-abliterated-GSQ-RCO-GGUF/resolve/$REV/$FILE"

mkdir -p "$M"
if [ -f "$M/$FILE" ] && [ "$(stat -c %s "$M/$FILE")" = "$SIZE" ]; then
  echo "already exists: $M/$FILE"
else
  for i in $(seq 1 20); do
    URL="$HF_URL"
    [ $((i % 2)) -eq 0 ] && URL="$MIRROR_URL"
    echo "attempt $i -> $URL"
    curl -fL -C - --speed-limit 200000 --speed-time 20 -o "$M/$FILE.part" "$URL" && break || true
    sleep 5
  done
  [ "$(stat -c %s "$M/$FILE.part")" = "$SIZE" ] || { echo "SIZE_MISMATCH"; exit 1; }
  sha256sum "$M/$FILE.part" | tee "$M/$FILE.sha256"
  grep -q "$SHA" "$M/$FILE.sha256" || { echo "SHA_MISMATCH"; exit 1; }
  mv "$M/$FILE.part" "$M/$FILE"
fi
echo "OK: $M/$FILE"
