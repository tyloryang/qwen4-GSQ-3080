#!/bin/bash
# Build Strata-gsq-0230-3080opt for RTX 3080 20GB (sm_86, q4_lite, WINDOW_MAX_T=64).
set -euo pipefail
WT="${WT:-/home/yys/project/bigmodelproject/Strata-gsq-0230-3080opt}"
OUT="${OUT:-$WT/build-sm86}"
CUDA="${CUDA_HOME:-/usr/local/cuda-13.0}"
export PATH="/home/yys/.local/bin:$CUDA/bin:$PATH"

mkdir -p "$OUT/link-only"
ln -sfn "$CUDA/lib64/stubs/libcuda.so" "$OUT/link-only/libcuda.so.1"

cmake -G Ninja -S "$WT/engine" -B "$OUT" -DCMAKE_BUILD_TYPE=Release \
  -DSTRATA_ENABLE_CUDA=ON -DCMAKE_CUDA_ARCHITECTURES=86 \
  -DCMAKE_CUDA_COMPILER="$CUDA/bin/nvcc" -DCUDAToolkit_ROOT="$CUDA" \
  -DCMAKE_EXE_LINKER_FLAGS="-Wl,-rpath-link,$OUT/link-only" \
  -DSTRATA_GEOMETRY=q4_lite -DSTRATA_WINDOW_MAX_T=64 -DSTRATA_PORTABLE=OFF \
  -DSTRATA_NATIVE_EXPERTS=ON -DSTRATA_Q6K_EXPERTS=ON -DSTRATA_OWN_CPU_QUANT=ON \
  -DSTRATA_BUILD_TESTS=ON

nice -n 10 cmake --build "$OUT" --parallel "${JOBS:-24}" \
  --target strata qsa_topk_policy_test qsa_topk_graph_test qsa_topk_parity

"$OUT/strata" --version
"$OUT/qsa_topk_policy_test"
