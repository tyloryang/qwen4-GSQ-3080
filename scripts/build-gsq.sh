#!/bin/bash
# Build Strata dflash2-local 6172a47b + PR #8514 (GSQ-RCO) for RTX 3080 sm_86, CUDA 13.0
set -e
S=/home/yys/project/bigmodelproject/Strata-gsq
export PATH=/home/yys/.local/bin:/usr/local/cuda-13.0/bin:$PATH
cmake -S $S/engine -B $S/build-sm86 -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_CUDA_ARCHITECTURES=86 -DCMAKE_CUDA_COMPILER=/usr/local/cuda-13.0/bin/nvcc \
  -DSTRATA_ENABLE_CUDA=ON -DSTRATA_GEOMETRY=q4_lite -DSTRATA_BUILD_TESTS=OFF
nice -n 10 cmake --build $S/build-sm86 -j 16 --target strata
echo BUILD_OK
