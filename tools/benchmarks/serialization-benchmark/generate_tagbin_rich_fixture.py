#!/usr/bin/env python3
"""Generate or check the rich TagBin reference binary from corpus.json.

Generate:
    python3 tools/benchmarks/serialization-benchmark/generate_tagbin_rich_fixture.py
Check the checked-in bytes without rewriting them:
    python3 tools/benchmarks/serialization-benchmark/generate_tagbin_rich_fixture.py --check

This uses the independent draft reference codec under tools/tagbin-reference and only the
Python standard library. The explicit IDs below define this benchmark fixture's schema contract.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
from pathlib import Path
import sys
from typing import Any


HERE = Path(__file__).resolve().parent
REFERENCE = HERE.parents[1] / "tagbin-reference"
sys.path.insert(0, str(REFERENCE))

from tagbin import (  # noqa: E402
    Document,
    MapValue,
    Record,
    RecordField,
    UInt,
    decode_document,
    encode_document,
    type_id_bytes,
)


# Rich benchmark schema: root fields format=1, version=2, rows=3; row fields
# id=1, name=2, active=3, scores=4, attrs=5, payload=6, unknown=7.
# This has distinct type IDs from the static subset, whose field IDs differ.
ROOT_TYPE_ID = "fbe02e30-c64b-4b17-8f37-53ceac992001"
ROW_TYPE_ID = "fbe02e30-c64b-4b17-8f37-53ceac992002"
SCHEMA_VERSION = 1


def json_to_value(value: Any) -> Any:
    """Convert JSON marker values into their native TagBin Value equivalents."""
    if isinstance(value, dict):
        if set(value) == {"$bytes"}:
            return base64.b64decode(value["$bytes"], validate=True)
        return MapValue.from_items((key, json_to_value(item)) for key, item in value.items())
    if isinstance(value, list):
        return [json_to_value(item) for item in value]
    return value


def build_document(data: dict[str, Any]) -> Document:
    rows = []
    for row in data["rows"]:
        payload = base64.b64decode(row["payload"]["$bytes"], validate=True)
        nested = Record(
            type_id_bytes(ROW_TYPE_ID),
            SCHEMA_VERSION,
            [
                RecordField(1, row["id"]),
                RecordField(2, row["name"]),
                RecordField(3, row["active"]),
                RecordField(4, row["scores"]),
                RecordField(5, json_to_value(row["attrs"])),
                RecordField(6, payload),
                RecordField(7, json_to_value(row["unknown"])),
            ],
        )
        rows.append(nested)
    return Document(
        type_id_bytes(ROOT_TYPE_ID),
        SCHEMA_VERSION,
        [
            RecordField(1, data["format"]),
            RecordField(2, UInt(data["version"])),
            RecordField(3, rows),
        ],
    )


def value_to_json(value: Any) -> Any:
    if isinstance(value, UInt):
        return value.value
    if isinstance(value, bytes):
        return {"$bytes": base64.b64encode(value).decode("ascii")}
    if isinstance(value, MapValue):
        return {key: value_to_json(item) for key, item in value.entries}
    if isinstance(value, list):
        return [value_to_json(item) for item in value]
    if isinstance(value, dict):
        return {key: value_to_json(item) for key, item in value.items()}
    return value


def decoded_to_json(document: Document) -> dict[str, Any]:
    if document.type_id != type_id_bytes(ROOT_TYPE_ID) or document.schema_version != SCHEMA_VERSION:
        raise ValueError("decoded document root schema does not match the benchmark contract")
    rows = document.get(3)
    if not isinstance(rows, list):
        raise ValueError("root rows field is not an array")
    result_rows = []
    for row in rows:
        if not isinstance(row, Record) or row.type_id != type_id_bytes(ROW_TYPE_ID) or row.schema_version != SCHEMA_VERSION:
            raise ValueError("decoded row does not match the benchmark contract")
        result_rows.append(
            {
                "id": value_to_json(row.get(1)),
                "name": value_to_json(row.get(2)),
                "active": value_to_json(row.get(3)),
                "scores": value_to_json(row.get(4)),
                "attrs": value_to_json(row.get(5)),
                "payload": value_to_json(row.get(6)),
                "unknown": value_to_json(row.get(7)),
            }
        )
    return {
        "format": value_to_json(document.get(1)),
        "version": value_to_json(document.get(2)),
        "rows": result_rows,
    }


def canonical_json(value: Any) -> str:
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--corpus", type=Path, default=HERE / "corpus.json")
    parser.add_argument("--expected", type=Path, default=HERE / "corpus.expected.json")
    parser.add_argument("--output", type=Path, default=HERE / "corpus.tagbin.bin")
    parser.add_argument("--check", action="store_true", help="compare generated canonical bytes with the existing output")
    args = parser.parse_args()

    data = json.loads(args.corpus.read_text(encoding="utf-8"))
    expected = json.loads(args.expected.read_text(encoding="utf-8"))
    if canonical_json(data) != canonical_json(expected):
        raise SystemExit("input corpus differs from its expected fixture")
    if data.get("format") != "swag.serialization.benchmark.corpus" or data.get("version") != 1:
        raise SystemExit("unsupported rich corpus marker or version")

    wire = encode_document(build_document(data))
    reopened = decode_document(wire)
    if canonical_json(decoded_to_json(reopened)) != canonical_json(expected):
        raise SystemExit("TagBin reference round trip differs from corpus.expected.json")

    if args.check:
        if not args.output.is_file():
            raise SystemExit(f"missing generated fixture: {args.output}")
        current = args.output.read_bytes()
        if current != wire:
            raise SystemExit(f"fixture differs from canonical encoding: {args.output}")
        action = "checked"
    else:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_bytes(wire)
        action = "wrote"
    print(f"{action} {args.output} bytes={len(wire)} sha256={hashlib.sha256(wire).hexdigest()}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
