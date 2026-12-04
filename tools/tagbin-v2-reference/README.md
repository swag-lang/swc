# TagBin v2 wire reference (draft)

This is an independent Python reference for a proposed next TagBin generation. It is not the
Swag implementation, not a released format, and not compatible with TagBin v1. The wire choices
are collected in [`SPEC.md`](SPEC.md); several important policy decisions are intentionally still
open there.

## Run the regression corpus

The implementation uses only Python's standard library:

```sh
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover \
  -s tools/tagbin-v2-reference/tests -v
```

`golden_vectors.json` carries fixed bytes that an eventual Swag implementation and a second
language implementation must consume and reproduce. Tests cover every assigned value kind,
canonical integers and maps, future opaque tags, unknown field/extension preservation across an
edit, CRC-32C, size/depth/node limits, and malformed envelopes and values.

## Small API example

```python
from tagbin_v2 import Document, RecordField, UInt, decode_document, encode_document

document = Document(
    bytes.fromhex("000102030405060708090a0b0c0d0e0f"),
    1,
    [RecordField(1, UInt(300)), RecordField(2, "settings")],
)
wire = encode_document(document)
reopened = decode_document(wire)
assert reopened.get(1) == UInt(300)
```

Decoded record fields retain their original canonical Value bytes. Use `Document.set` or
`Record.set` when replacing a field so that the changed value is encoded anew; untouched unknown
fields keep their raw bytes. When editing a nested record, set it back into its parent record to
mark that containing field as changed. `Extension` and `OpaqueValue` retain unknown wire nodes.

## Scope

The draft demonstrates portable fixed-endian headers, stable 128-bit IDs, stable numeric field
IDs, length-delimited recursive values, canonical varints, unknown-value relay, and strict reader
limits. It deliberately omits compression, a schema registry, migration/default policies, and a
typed Swag API. Those must be designed and benchmarked before the wire format can be called
complete or standardized.
