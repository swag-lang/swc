#!/usr/bin/env python3
"""Benchmark the closed, TagBin v1-compatible corpus against competing encodings."""

import argparse
import json
from pathlib import Path

import cbor2
import flatbuffers
from flatbuffers import encode, number_types
from flatbuffers.table import Table
import msgpack
from google.protobuf import message_factory

from bench import make_proto_classes, median_ms


def parse_args():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--corpus", type=Path, default=Path(__file__).with_name("static.corpus.json"))
    parser.add_argument("--expected", type=Path, default=Path(__file__).with_name("static.expected.json"))
    parser.add_argument("--rounds", type=int, default=7)
    parser.add_argument("--iterations", type=int, default=80)
    return parser.parse_args()


def to_native_bytes(data):
    return {"rows": [dict(row, payload=bytes(row["payload"])) for row in data["rows"]]}


def to_json_bytes(data):
    return {"rows": [dict(row, payload=list(row["payload"])) for row in data["rows"]]}


def make_proto(data, corpus_class):
    message = corpus_class()
    for item in data["rows"]:
        message.rows.add(
            id=item["id"],
            name=item["name"],
            active=item["active"],
            scores=item["scores"],
            payload=bytes(item["payload"]),
        )
    return message


def proto_to_json(message):
    return {"rows": [{
        "id": row.id,
        "name": row.name,
        "active": row.active,
        "scores": list(row.scores),
        "payload": list(row.payload),
    } for row in message.rows]}



def flatbuffers_encode(data):
    builder = flatbuffers.Builder(1024)
    row_offsets = []
    for item in data["rows"]:
        name_offset = builder.CreateString(item["name"])
        builder.StartVector(4, len(item["scores"]), 4)
        for score in reversed(item["scores"]):
            builder.PrependInt32(score)
        scores_offset = builder.EndVector()
        builder.StartVector(1, len(item["payload"]), 1)
        for value in reversed(item["payload"]):
            builder.PrependUint8(value)
        payload_offset = builder.EndVector()

        builder.StartObject(5)
        builder.PrependInt64Slot(0, item["id"], 0)
        builder.PrependUOffsetTRelativeSlot(1, name_offset, 0)
        builder.PrependBoolSlot(2, item["active"], False)
        builder.PrependUOffsetTRelativeSlot(3, scores_offset, 0)
        builder.PrependUOffsetTRelativeSlot(4, payload_offset, 0)
        row_offsets.append(builder.EndObject())

    builder.StartVector(4, len(row_offsets), 4)
    for offset in reversed(row_offsets):
        builder.PrependUOffsetTRelative(offset)
    rows_offset = builder.EndVector()
    builder.StartObject(1)
    builder.PrependUOffsetTRelativeSlot(0, rows_offset, 0)
    root = builder.EndObject()
    builder.Finish(root)
    return bytes(builder.Output())


def flatbuffers_decode(wire):
    root = encode.Get(number_types.UOffsetTFlags.packer_type, wire, 0)
    corpus = Table(wire, root)
    rows_slot = corpus.Offset(4)
    if rows_slot == 0:
        return {"rows": []}
    rows_start = corpus.Vector(rows_slot)
    rows_count = corpus.VectorLen(rows_slot)
    rows = []
    for index in range(rows_count):
        row_position = rows_start + index * number_types.UOffsetTFlags.bytewidth
        row = Table(wire, corpus.Indirect(row_position))
        id_value = row.GetSlot(4, 0, number_types.Int64Flags)
        name_slot = row.Offset(6)
        name = row.String(name_slot + row.Pos).decode("utf-8") if name_slot else ""
        active = row.GetSlot(8, False, number_types.BoolFlags)
        scores_slot = row.Offset(10)
        if scores_slot:
            scores_start = row.Vector(scores_slot)
            scores_count = row.VectorLen(scores_slot)
            scores = [row.Get(number_types.Int32Flags, scores_start + j * 4) for j in range(scores_count)]
        else:
            scores = []
        payload_slot = row.Offset(12)
        if payload_slot:
            payload_start = row.Vector(payload_slot)
            payload_count = row.VectorLen(payload_slot)
            payload = list(wire[payload_start:payload_start + payload_count])
        else:
            payload = []
        rows.append({"id": id_value, "name": name, "active": active, "scores": scores, "payload": payload})
    return {"rows": rows}


def main():
    args = parse_args()
    if args.rounds < 1 or args.iterations < 1:
        raise SystemExit("rounds and iterations must be positive")
    data = json.loads(args.corpus.read_text(encoding="utf-8"))
    expected = json.loads(args.expected.read_text(encoding="utf-8"))
    if data != expected:
        raise SystemExit("expected fixture must describe the canonical round-trip output")
    _, _, _, static_corpus_class = make_proto_classes()
    canonical = json.dumps(expected, sort_keys=True, separators=(",", ":"))

    def json_encode(value):
        return json.dumps(value, separators=(",", ":")).encode()

    def msgpack_encode(value):
        return msgpack.packb(to_native_bytes(value), use_bin_type=True)

    def msgpack_decode(value):
        decoded = msgpack.unpackb(value, raw=False)
        return to_json_bytes(decoded)

    def cbor_encode(value):
        return cbor2.dumps(to_native_bytes(value))

    def cbor_decode(value):
        return to_json_bytes(cbor2.loads(value))

    def protobuf_encode(value):
        return make_proto(value, static_corpus_class).SerializeToString()

    def protobuf_decode(value):
        return proto_to_json(static_corpus_class.FromString(value))

    methods = [
        ("JSON", json_encode, lambda value: json.loads(value)),
        ("MessagePack", msgpack_encode, msgpack_decode),
        ("CBOR", cbor_encode, cbor_decode),
        ("Protocol Buffers static schema", protobuf_encode, protobuf_decode),
        ("FlatBuffers static schema", flatbuffers_encode, flatbuffers_decode),
    ]
    print(f"Python {__import__('sys').version.split()[0]}, static rows={len(data['rows'])}, rounds={args.rounds}, iterations/round={args.iterations}")
    print("TagBin v1-compatible common fields only: id/name/active/scores and 48-byte payload represented as Array<u8> in JSON/Swag.")
    print("Python binding conversion is included; use encoded sizes for cross-format comparison, not cross-language timing rankings.")
    for label, encode, decode in methods:
        encoded = encode(data)
        decoded = decode(encoded)
        if json.dumps(decoded, sort_keys=True, separators=(",", ":")) != canonical:
            raise SystemExit(f"round-trip mismatch for {label}")
        encode_ms = median_ms(encode, data, args.iterations, args.rounds)
        decode_ms = median_ms(decode, encoded, args.iterations, args.rounds)
        mib = len(encoded) / (1024 * 1024)
        print(f"{label}\tbytes={len(encoded)}\tencode_ms={encode_ms:.3f}\tdecode_ms={decode_ms:.3f}\tencode_MiB_s={mib / (encode_ms / 1000):.1f}\tdecode_MiB_s={mib / (decode_ms / 1000):.1f}")


if __name__ == "__main__":
    main()
