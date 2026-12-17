#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SCRATCH=${SCRATCH:-/workspace/scratch/tagbin-native-20261204}
if [[ -d "$SCRATCH/venv/bin" ]]; then export PATH="$SCRATCH/venv/bin:$PATH"; fi
PB_SRC="$SCRATCH/src/protobuf-36.2"
PB_BUILD="$SCRATCH/build/protobuf-36.2"
FB="$SCRATCH/prefix/flatbuffers"
GEN="$SCRATCH/generated"
OUT="$SCRATCH/native-runner"
mkdir -p "$GEN" "$OUT"
[[ "$("$PB_BUILD/protoc" --version)" == "libprotoc 36.2" ]] || { echo "expected protoc 36.2" >&2; exit 2; }
[[ "$("$FB/bin/flatc" --version)" == "flatc version 25.12.19" ]] || { echo "expected flatc 25.12.19" >&2; exit 2; }

if [[ ! -f "$GEN/benchmark.pb.cc" || "$ROOT/benchmark.proto" -nt "$GEN/benchmark.pb.cc" ]]; then
  "$PB_BUILD/protoc" -I "$ROOT" -I "$PB_SRC/src" --cpp_out="$GEN" "$ROOT/benchmark.proto"
fi
if [[ ! -f "$GEN/static_generated.h" || "$ROOT/static.fbs" -nt "$GEN/static_generated.h" ]]; then
  "$FB/bin/flatc" --cpp --gen-object-api -o "$GEN" "$ROOT/static.fbs"
fi
if [[ ! -f "$GEN/rich_generated.h" || "$ROOT/rich.fbs" -nt "$GEN/rich_generated.h" ]]; then
  "$FB/bin/flatc" --cpp --gen-object-api -o "$GEN" "$ROOT/rich.fbs"
fi

ABSL_LIBS=()
while IFS= read -r lib; do ABSL_LIBS+=("$lib"); done < <(find "$PB_BUILD/_deps/absl-build" "$PB_BUILD/third_party/utf8_range" -name '*.a' -type f | sort)
if [[ ! -x "$OUT/benchmark" || "$ROOT/native/benchmark.cpp" -nt "$OUT/benchmark" || "$GEN/benchmark.pb.cc" -nt "$OUT/benchmark" || "$GEN/static_generated.h" -nt "$OUT/benchmark" || "$GEN/rich_generated.h" -nt "$OUT/benchmark" ]]; then
  g++ -std=c++17 -O3 -DNDEBUG -march=native \
    -I "$GEN" -I "$PB_SRC/src" -I "$PB_BUILD" -I "$PB_BUILD/src" -I "$SCRATCH/src/abseil-cpp-20250512.1" \
    -I "$PB_SRC/third_party/utf8_range" -I "$FB/include" \
    "$ROOT/native/benchmark.cpp" "$GEN/benchmark.pb.cc" \
    "$PB_BUILD/libprotobuf.a" -Wl,--start-group "${ABSL_LIBS[@]}" -Wl,--end-group \
    -L "$FB/lib" -lflatbuffers -pthread -o "$OUT/benchmark"
fi
exec "$OUT/benchmark" "$ROOT/static.corpus.json" "$ROOT/corpus.json" "${1:-7}" "${2:-80}" "$ROOT/static.schema.json"
