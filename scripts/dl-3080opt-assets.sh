#!/bin/bash
# Download pinned Q8_0 n-gram PLE table and DFlash2 Q4_0 sel4 drafter (resumable, SHA-256 verified).
# Set HTTPS_PROXY/HTTP_PROXY before running if your network requires a proxy.
set -euo pipefail
DEST="${DEST:-/home/yys/project/bigmodelproject/strata-3080-author/downloads}"
mkdir -p "$DEST"
cd "$DEST"

HF_BASE="https://huggingface.co"
fetch() {
  local url="$1" name="$2" size="$3" sha="$4"
  if [ -f "$name" ] && [ "$(sha256sum "$name" | cut -d' ' -f1)" = "$sha" ]; then
    echo "$name already verified"
    return 0
  fi
  for i in 1 2 3 4 5; do
    echo "fetching $name (attempt $i)"
    curl -fL --retry 3 --connect-timeout 25 -C - -o "$name.part" "$url" && break
    sleep 5
  done
  [ -f "$name.part" ] || { echo "ERROR: download failed for $name"; return 1; }
  local s h
  s="$(stat -c %s "$name.part")"
  h="$(sha256sum "$name.part" | cut -d' ' -f1)"
  echo "$name size=$s expected=$size sha=$h"
  if [ "$s" = "$size" ] && [ "$h" = "$sha" ]; then
    mv "$name.part" "$name"
    echo "$name OK"
  else
    echo "ERROR: checksum or size mismatch for $name"
    return 1
  fi
}

fetch "$HF_BASE/alesha-pro/Qwen4-35B-A3B-GSQ-RCO-Uncensored-GGUF/resolve/59f77ab10d7e4ff89294806b0c9d2ca3ab705487/dflash2-q4_0-sel4.pack" \
  "dflash2-q4_0-sel4.pack" 222655488 "5998c27230a728413d0011a3f9522ea9f856b1ccd8d7f078c4a3335b62ff008b"

fetch "$HF_BASE/ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF/resolve/5ad37d0645bfce69cab202c1077fad1243e25bed/ngram/Qwen4-35B-A3B-ngram-Q8_0.gguf" \
  "Qwen4-35B-A3B-ngram-Q8_0.gguf" 21760487616 "537fac733dd303202d4d13e517fd27eb0726b4e6452a45ae6540fa5db067ba0e"
