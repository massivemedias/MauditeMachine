#!/bin/bash
# Compile tuner-demucs (universel arm64 + x86_64) depuis demucs.cpp (sevagh, MIT) + Eigen, avec le BLAS d'Accelerate.
# Sortie : vendor/demucs-bin/tuner-demucs
set -euo pipefail
cd "$(dirname "$0")/.."
REV=4edae497a114de1ccb17ac9b4a2b8fc0144714d7
SRC=vendor/demucs.cpp
OUT=vendor/demucs-bin
mkdir -p vendor "$OUT"
if [ ! -d "$SRC/.git" ]; then
  git clone https://github.com/sevagh/demucs.cpp "$SRC"
fi
git -C "$SRC" fetch --depth 1 origin "$REV" 2>/dev/null || true
git -C "$SRC" checkout -q "$REV"
git -C "$SRC" submodule update --init --depth 1 vendor/eigen

FLAGS=(-std=c++17 -O3 -DNDEBUG -fno-math-errno -freciprocal-math -fno-signed-zeros -ffp-contract=fast
       -arch arm64 -arch x86_64 -mmacosx-version-min=13.0 -w
       -I "$SRC/vendor/eigen" -I "$SRC/src")
if ! clang++ "${FLAGS[@]}" -DEIGEN_USE_BLAS "$SRC"/src/*.cpp demucs/tuner-demucs.cpp -framework Accelerate -o "$OUT/tuner-demucs"; then
  echo "BLAS Accelerate refusé : compilation Eigen seule"
  clang++ "${FLAGS[@]}" "$SRC"/src/*.cpp demucs/tuner-demucs.cpp -o "$OUT/tuner-demucs"
fi
lipo -archs "$OUT/tuner-demucs"
echo "OK : $OUT/tuner-demucs"
