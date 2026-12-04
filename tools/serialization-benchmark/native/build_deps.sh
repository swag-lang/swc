#!/usr/bin/env bash
set -euo pipefail

# Build official, checksum-pinned source releases outside the checkout.
SCRATCH=${SCRATCH:-/workspace/scratch/tagbin-native-20261204}
mkdir -p "$SCRATCH/src" "$SCRATCH/build" "$SCRATCH/prefix"
need() { command -v "$1" >/dev/null || { echo "missing prerequisite: $1" >&2; exit 2; }; }
need curl; need sha256sum; need tar; need g++; need python3
if [[ ! -x "$SCRATCH/venv/bin/cmake" || ! -x "$SCRATCH/venv/bin/ninja" ]]; then
  python3 -m venv "$SCRATCH/venv"
  "$SCRATCH/venv/bin/python" -m pip install cmake==4.2.0 ninja==1.13.0
fi
export PATH="$SCRATCH/venv/bin:$PATH"
fetch() {
  local name="$1" url="$2" hash="$3"
  local file="$SCRATCH/$name.tar.gz"
  if [[ ! -f "$file" ]]; then curl -fL "$url" -o "$file"; fi
  echo "$hash  $file" | sha256sum -c -
  tar -xzf "$file" -C "$SCRATCH/src"
}
fetch flatbuffers-v25.12.19 https://github.com/google/flatbuffers/archive/refs/tags/v25.12.19.tar.gz f81c3162b1046fe8b84b9a0dbdd383e24fdbcf88583b9cb6028f90d04d90696a
fetch protobuf-v36.2 https://github.com/protocolbuffers/protobuf/archive/refs/tags/v36.2.tar.gz 7e7eaf580ec77f1a392ff1ab1013c13d3b04a6716f002f697f67f3c1113f0530
fetch abseil-cpp-20250512.1 https://github.com/abseil/abseil-cpp/archive/refs/tags/20250512.1.tar.gz 9b7a064305e9fd94d124ffa6cc358592eb42b5da588fb4e07d09254aa40086db
cmake -S "$SCRATCH/src/flatbuffers-25.12.19" -B "$SCRATCH/build/flatbuffers" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$SCRATCH/prefix/flatbuffers" \
  -DFLATBUFFERS_BUILD_TESTS=OFF -DFLATBUFFERS_BUILD_FLATC=ON -DFLATBUFFERS_BUILD_FLATLIB=ON -DFLATBUFFERS_INSTALL=ON
cmake --build "$SCRATCH/build/flatbuffers" --target flatc flatbuffers --parallel 3
cmake --install "$SCRATCH/build/flatbuffers"
cmake -S "$SCRATCH/src/protobuf-36.2" -B "$SCRATCH/build/protobuf-36.2" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$SCRATCH/prefix/protobuf-36.2" \
  -DFETCHCONTENT_SOURCE_DIR_ABSL="$SCRATCH/src/abseil-cpp-20250512.1" \
  -Dprotobuf_BUILD_TESTS=OFF -Dprotobuf_BUILD_SHARED_LIBS=OFF \
  -Dprotobuf_BUILD_PROTOC_BINARIES=ON -Dprotobuf_WITH_ZLIB=OFF -Dprotobuf_INSTALL=ON
cmake --build "$SCRATCH/build/protobuf-36.2" --target protoc libprotobuf --parallel 3
