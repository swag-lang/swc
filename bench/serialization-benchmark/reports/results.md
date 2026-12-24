# Serialization formats

| Item | Value |
|---|---|
| `swc` | 0.1.1201-dev, built from commit 7c5ddce655 |
| Date | 2026-12-24 |
| Host | Intel Xeon at 2.1 GHz, 4 virtual cores, 15 GB, Linux x86-64, a shared virtual machine |
| References | Protobuf 36.2, FlatBuffers 25.12.19, `g++ -O3 -march=native` |
| Run | pinned to one core, `run_native.sh 7 80` |

Median of 5 alternating process runs, in microseconds per operation.

## Swag

| Path | Bytes | Encode | Decode |
|---|---:|---:|---:|
| TagBin generic static subset | 76759 | 237 | 464 |
| TagBin generic rich subset | 154226 | 792 | 1482 |
| TagBin typed static subset | 76759 | 83 | 211 |
| TagBin direct Encoder/Decoder static subset | 76759 | 75 | 125 |
| JSON static subset | 186158 | 685 | 2539 |

## C++ with Protobuf and FlatBuffers

| Path | Bytes | Encode | Decode |
|---|---:|---:|---:|
| protobuf-static-parse-only | 60554 | 50 | 149 |
| protobuf-static-parse-walk | 60554 | shared | 366 |
| protobuf-static-envelope | 60602 | 61 | 156 |
| protobuf-static-envelope-parse-walk | 60602 | shared | 365 |
| protobuf-rich | 148516 | 436 | 1777 |
| flatbuffers-static-trusted-direct | 102072 | 74 | 195 |
| flatbuffers-static-trusted-unpack | 102072 | shared | 281 |
| flatbuffers-static-verified-direct | 102072 | shared | 208 |
| flatbuffers-static-verified-unpack | 102072 | shared | 298 |
| flatbuffers-static-verified-unpack-only | 102072 | shared | 95 |
| flatbuffers-static-envelope-verified-unpack-only | 102120 | 76 | 107 |
| flatbuffers-static-envelope-verified-unpack-walk | 102120 | shared | 319 |
| flatbuffers-static-envelope-verified-direct-walk | 102120 | shared | 224 |
| protobuf-static-nested-tags-envelope | 71092 | 62 | 213 |
| protobuf-static-nested-tags-envelope-parse-walk | 71092 | shared | 441 |
| flatbuffers-static-nested-tags-envelope-verified-unpack-only | 117568 | 85 | 135 |
| flatbuffers-static-nested-tags-envelope-verified-unpack-walk | 117568 | shared | 361 |
| flatbuffers-static-nested-tags-envelope-verified-direct-walk | 117568 | shared | 250 |
| flexbuffers-rich-direct | 188622 | 2596 | 228 |
| flatbuffers-rich-union-envelope-verified-unpack-only | 472048 | 1108 | 1521 |
| flatbuffers-rich-union-envelope-verified-unpack-walk | 472048 | shared | 2048 |
| flatbuffers-rich-union-envelope-verified-direct-view-walk | 472048 | shared | 878 |

## Maps and packed arrays

```text
# tagbin-maps
text-map entries=1000 bytes=13819 encode=71 us/op
mixed-map entries=1000 bytes=9853 encode=240 us/op
long-prefix-byte-map entries=1000 bytes=37931 encode=209 us/op
# tagbin-packed-arrays
packed-f32 count=10000 bytes=40060 encode median=28 us/op
packed-f64 count=10000 bytes=80060 encode median=32 us/op
packed-bool count=10000 bytes=1308 encode median=18 us/op
```

## Python bindings

These measure the bindings and their conversions. Do not rank compiled code with them.

```text
Python 3.13.18, rows=500, rounds=7, iterations/round=80
Each encode/decode includes conversion between the shared JSON-compatible corpus graph and the selected format's native object model.
JSON	bytes=236089	encode_ms=1.942	decode_ms=2.189	encode_MiB_s=116.0	decode_MiB_s=102.8
MessagePack	bytes=154096	encode_ms=5.155	decode_ms=10.687	encode_MiB_s=28.5	decode_MiB_s=13.8
CBOR	bytes=153671	encode_ms=11.285	decode_ms=12.365	encode_MiB_s=13.0	decode_MiB_s=11.9
FlexBuffers	bytes=211454	encode_ms=139.890	decode_ms=144.313	encode_MiB_s=1.4	decode_MiB_s=1.4
Protobuf	bytes=148516	encode_ms=8.390	decode_ms=6.975	encode_MiB_s=16.9	decode_MiB_s=20.3
## static
Python 3.13.18, static rows=500, rounds=7, iterations/round=80
closed-schema common fields only: id/name/active/scores and 48-byte payload represented as Array<u8> in JSON/Swag.
Python binding conversion is included; use encoded sizes for cross-format comparison, not cross-language timing rankings.
JSON	bytes=186158	encode_ms=3.623	decode_ms=2.600	encode_MiB_s=49.0	decode_MiB_s=68.3
MessagePack	bytes=85620	encode_ms=0.735	decode_ms=0.682	encode_MiB_s=111.1	decode_MiB_s=119.7
CBOR	bytes=85195	encode_ms=2.264	decode_ms=1.340	encode_MiB_s=35.9	decode_MiB_s=60.7
Protocol Buffers static schema	bytes=60554	encode_ms=2.042	decode_ms=1.964	encode_MiB_s=28.3	decode_MiB_s=29.4
FlatBuffers static schema	bytes=102072	encode_ms=49.670	decode_ms=10.684	encode_MiB_s=2.0	decode_MiB_s=9.1
```
