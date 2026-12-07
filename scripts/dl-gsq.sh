#!/bin/bash
# Download ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF IQ3_XXS shard 1 + BF16 n-gram PLE table (pinned revision, resumable, sha256 checked)
export HTTPS_PROXY=http://192.168.9.111:7890 HTTP_PROXY=http://192.168.9.111:7890
M=/home/yys/models/Qwen4-35B-A3B-GSQ-RCO-GGUF
REV=e16ce2d2a5dd6d30fbb0b65b53b98043a484ffce
BASE=https://huggingface.co/ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF/resolve/$REV
mkdir -p $M
get() { # remote local size sha
  local R=$1 F=$2 SZ=$3 SHA=$4
  if [ -f $M/$F ]; then echo "have $F"; return 0; fi
  echo "== $F start $(date)"
  for i in $(seq 1 20); do
    curl -sS -L -C - --retry 5 --retry-delay 5 -o $M/$F.part "$BASE/$R" && [ "$(stat -c %s $M/$F.part)" = "$SZ" ] && break
    echo "retry $i $(date) size=$(stat -c %s $M/$F.part 2>/dev/null)"; sleep 15
  done
  S=$(stat -c %s $M/$F.part); echo "size $S"
  [ "$S" = "$SZ" ] || { echo "SIZE_MISMATCH $F"; return 1; }
  sha256sum $M/$F.part | tee $M/$F.sha256
  grep -q $SHA $M/$F.sha256 && mv $M/$F.part $M/$F && echo "SHA_OK $F" || { echo "SHA_MISMATCH $F"; return 1; }
}
echo "start $(date)"
get Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf 15537914144 187f5736fdbb6e5a9446ac3b84f3f161a5c031fb29ebd0d413d62b7ed3d5457d && echo SHARD1_DONE
get ngram/Qwen4-35B-A3B-ngram-BF16.gguf Qwen4-35B-A3B-ngram-BF16.gguf 40960917696 7acac59cc1bc60d702b85cb99bee81f9912a011b91e6051f836af5d45f70ad49 && echo NGRAM_DONE
echo "end $(date)"
