#!/usr/bin/env python3
"""Compare Python bindings for JSON, MessagePack, CBOR, FlexBuffers, and the benchmark protobuf schema."""

import argparse
import base64
import json
import statistics
import time
from pathlib import Path

import cbor2
from flatbuffers import flexbuffers
import msgpack
from google.protobuf import descriptor_pb2, descriptor_pool, json_format, message_factory, struct_pb2


def parse_args():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--corpus", type=Path, default=Path(__file__).with_name("corpus.json"))
    parser.add_argument("--expected", type=Path, default=Path(__file__).with_name("corpus.expected.json"))
    parser.add_argument("--rounds", type=int, default=7)
    parser.add_argument("--iterations", type=int, default=80)
    return parser.parse_args()


def bytes_to_marker(value):
    if isinstance(value, (bytes, bytearray, memoryview)):
        return {"$bytes": base64.b64encode(value).decode("ascii")}
    if isinstance(value, list):
        return [bytes_to_marker(item) for item in value]
    if isinstance(value, dict):
        return {key: bytes_to_marker(item) for key, item in value.items()}
    return value


def marker_to_bytes(value):
    if isinstance(value, list):
        return [marker_to_bytes(item) for item in value]
    if isinstance(value, dict):
        if set(value) == {"$bytes"}:
            return base64.b64decode(value["$bytes"], validate=True)
        return {key: marker_to_bytes(item) for key, item in value.items()}
    return value


def make_proto_classes():
    """Build message classes from the checked-in benchmark.proto schema without protoc."""
    file = descriptor_pb2.FileDescriptorProto(
        name="benchmark.proto",
        package="swag.serialization.benchmark",
        syntax="proto3",
        dependency=["google/protobuf/struct.proto"],
    )
    row = file.message_type.add(name="Row")
    fields = [
        ("id", 1, 18, 1, ""),
        ("name", 2, 9, 1, ""),
        ("active", 3, 8, 1, ""),
        ("scores", 4, 17, 3, ""),
        ("payload", 6, 12, 1, ""),
        ("unknown", 7, 11, 1, ".google.protobuf.Struct"),
    ]
    for name, number, field_type, label, type_name in fields:
        field = row.field.add(name=name, number=number, type=field_type, label=label)
        if type_name:
            field.type_name = type_name
        if name == "scores":
            field.options.packed = True
    entry = row.nested_type.add(name="AttrsEntry")
    entry.options.map_entry = True
    entry.field.add(name="key", number=1, label=1, type=9)
    entry.field.add(name="value", number=2, label=1, type=9)
    row.field.add(name="attrs", number=5, label=3, type=11, type_name=".swag.serialization.benchmark.Row.AttrsEntry")
    corpus = file.message_type.add(name="Corpus")
    corpus.field.add(name="format", number=1, label=1, type=9)
    corpus.field.add(name="version", number=2, label=1, type=4)
    corpus.field.add(name="rows", number=3, label=3, type=11, type_name=".swag.serialization.benchmark.Row")

    static_row = file.message_type.add(name="StaticRow")
    for name, number, field_type, label in [
        ("id", 1, 18, 1),
        ("name", 2, 9, 1),
        ("active", 3, 8, 1),
        ("scores", 4, 17, 3),
        ("payload", 5, 12, 1),
    ]:
        field = static_row.field.add(name=name, number=number, type=field_type, label=label)
        if name == "scores":
            field.options.packed = True
    static_corpus = file.message_type.add(name="StaticCorpus")
    static_corpus.field.add(name="rows", number=1, label=3, type=11, type_name=".swag.serialization.benchmark.StaticRow")

    pool = descriptor_pool.DescriptorPool()
    pool.AddSerializedFile(struct_pb2.DESCRIPTOR.serialized_pb)
    pool.AddSerializedFile(file.SerializeToString())
    return (
        message_factory.GetMessageClass(pool.FindMessageTypeByName("swag.serialization.benchmark.Row")),
        message_factory.GetMessageClass(pool.FindMessageTypeByName("swag.serialization.benchmark.Corpus")),
        message_factory.GetMessageClass(pool.FindMessageTypeByName("swag.serialization.benchmark.StaticRow")),
        message_factory.GetMessageClass(pool.FindMessageTypeByName("swag.serialization.benchmark.StaticCorpus")),
    )


def to_proto_object(data, corpus_class):
    message = corpus_class()
    message.format = data["format"]
    message.version = data["version"]
    for item in data["rows"]:
        row = message.rows.add(
            id=item["id"],
            name=item["name"],
            active=item["active"],
            scores=item["scores"],
            attrs=item["attrs"],
            payload=base64.b64decode(item["payload"]["$bytes"], validate=True),
        )
        json_format.ParseDict(item["unknown"], row.unknown)
    return message


def from_proto_object(message):
    rows = []
    for row in message.rows:
        rows.append({
            "id": row.id,
            "name": row.name,
            "active": row.active,
            "scores": list(row.scores),
            "attrs": dict(row.attrs),
            "payload": bytes_to_marker(bytes(row.payload)),
            "unknown": json_format.MessageToDict(row.unknown, preserving_proto_field_name=True),
        })
    return {"format": message.format, "version": message.version, "rows": rows}


def median_ms(function, argument, iterations, rounds):
    values = []
    for _ in range(rounds):
        start = time.perf_counter_ns()
        for _ in range(iterations):
            function(argument)
        values.append((time.perf_counter_ns() - start) / iterations / 1_000_000)
    return statistics.median(values)


def main():
    args = parse_args()
    if args.rounds < 1 or args.iterations < 1:
        raise SystemExit("rounds and iterations must be positive")
    data = json.loads(args.corpus.read_text(encoding="utf-8"))
    expected_data = json.loads(args.expected.read_text(encoding="utf-8"))
    if data != expected_data:
        raise SystemExit("expected fixture must describe the canonical round-trip output")
    if data.get("format") != "swag.serialization.benchmark.corpus" or data.get("version") != 1:
        raise SystemExit("unsupported corpus format or version")
    rows_class, corpus_class, _, _ = make_proto_classes()
    methods = [
        ("JSON", lambda x: json.dumps(x, separators=(",", ":")).encode(), lambda b: json.loads(b)),
        ("MessagePack", lambda x: msgpack.packb(marker_to_bytes(x), use_bin_type=True), lambda b: bytes_to_marker(msgpack.unpackb(b, raw=False))),
        ("CBOR", lambda x: cbor2.dumps(marker_to_bytes(x)), lambda b: bytes_to_marker(cbor2.loads(b))),
        ("FlexBuffers", lambda x: bytes(flexbuffers.Dumps(marker_to_bytes(x))), lambda b: bytes_to_marker(flexbuffers.Loads(b))),
        ("Protobuf", lambda x: to_proto_object(x, corpus_class).SerializeToString(), lambda b: from_proto_object(corpus_class.FromString(b))),
    ]

    print(f"Python {__import__('sys').version.split()[0]}, rows={len(data['rows'])}, rounds={args.rounds}, iterations/round={args.iterations}")
    print("Each encode/decode includes conversion between the shared JSON-compatible corpus graph and the selected format's native object model.")
    for label, encode, decode in methods:
        encoded = encode(data)
        decoded = decode(encoded)
        actual = json.dumps(decoded, sort_keys=True, separators=(",", ":"), ensure_ascii=True)
        expected = json.dumps(expected_data, sort_keys=True, separators=(",", ":"), ensure_ascii=True)
        if actual != expected:
            raise SystemExit(f"round-trip mismatch for {label}")
        encode_ms = median_ms(encode, data, args.iterations, args.rounds)
        decode_ms = median_ms(decode, encoded, args.iterations, args.rounds)
        mib = len(encoded) / (1024 * 1024)
        enc_rate = mib / (encode_ms / 1000)
        dec_rate = mib / (decode_ms / 1000)
        print(f"{label}\tbytes={len(encoded)}\tencode_ms={encode_ms:.3f}\tdecode_ms={decode_ms:.3f}\tencode_MiB_s={enc_rate:.1f}\tdecode_MiB_s={dec_rate:.1f}")


if __name__ == "__main__":
    main()
