# TagBin v2 wire draft

Status: independent prototype for review. This document and implementation are not an
approved TagBin standard and do not change the existing v1 format.

## Document envelope

All integers in the envelope are little-endian. The fixed 48-byte header is:

| Offset | Width | Field |
| ---: | ---: | --- |
| 0 | 8 | ASCII `SWAGTB2` followed by NUL |
| 8 | 2 | Major version, currently 2 |
| 10 | 2 | Minor version, currently 0 |
| 12 | 4 | Flags, currently zero |
| 16 | 16 | Root type ID, nonzero UUID bytes in RFC 4122/network order |
| 32 | 4 | Root schema version |
| 36 | 8 | Root payload byte length |
| 44 | 4 | CRC-32C of the root payload |

The document contains exactly the header and the declared payload. Unknown header flags,
unsupported major versions, a minor version newer than the reader, trailing bytes, a truncated
payload, or a CRC mismatch are errors. CRC-32C uses the Castagnoli polynomial (`0x82F63B78`,
reflected), initial value `0xFFFFFFFF`, and final XOR `0xFFFFFFFF`.

The root payload is a record body. It starts with a canonical unsigned varint field count,
followed by that many entries:

```text
field_id: canonical u32 varint, nonzero
field_wire_length: canonical u64 varint
field_wire: exactly one complete Value node of field_wire_length bytes
```

Field IDs are unique and strictly ascending. A field's explicit byte length lets a reader retain
or skip it without understanding its Value kind. The root type ID and schema version come from
the envelope. All-zero type IDs are reserved and invalid for root records, nested records, and
extensions.

## Value node

Every value is self-delimiting:

```text
kind: u8
payload_length: canonical u64 varint
payload: payload_length bytes
```

Kinds are:

| Kind | Value | Payload |
| ---: | --- | --- |
| 0 | null | Empty |
| 1 | false | Empty |
| 2 | true | Empty |
| 3 | signed integer | Canonical u64 varint containing ZigZag-encoded s64 |
| 4 | unsigned integer | Canonical u64 varint |
| 5 | f32 | Four IEEE-754 binary32 bytes, little-endian |
| 6 | f64 | Eight IEEE-754 binary64 bytes, little-endian |
| 7 | UTF-8 string | Strict UTF-8 bytes, without a terminator |
| 8 | byte string | Opaque bytes |
| 9 | array | Canonical item count, then complete Value nodes in order |
| 10 | map | Canonical entry count, then key and value nodes per entry |
| 11 | nested record | Nonzero 16-byte type ID, schema version varint, then record body |
| 12 | extension | Nonzero 16-byte extension type ID, schema version varint, then opaque codec bytes |
| 13–255 | Unassigned value kind | Preserve the complete node as an opaque value |

The nested record body uses the root record field-entry layout. Record field IDs and schema
versions are unsigned integers with the limits stated above. A map is a sequence of key/value
pairs; keys may be any Value. Encoders sort entries by the lexicographic bytes of each complete
encoded key. Encoders reject duplicate encoded keys, and decoders reject duplicate or unsorted
keys. Arrays retain their order. Future assignments may define any currently unassigned kind;
older readers retain it as opaque bytes. Extensions are length-delimited opaque values; a reader
without the extension codec preserves their complete node.

Unsigned varints use seven payload bits per byte, least-significant group first, with bit 7 set
when another byte follows. Encodings must be shortest-form and fit u64 in at most ten bytes. Field
IDs must additionally fit u32 and be nonzero. ZigZag maps `0 -> 0`, `-1 -> 1`, `1 -> 2`, and so on.

## Unknown data and editing

A generic reader retains every record field as a generic Value. Unknown field IDs and unassigned
Value kinds therefore survive a read/edit/write cycle. A reader must retain opaque payload bytes
and any floating-point bit patterns that its runtime could normalize. Because all other encodings
are canonical and validated, reconstructing an untouched Value produces the same field bytes.
Unknown extension payloads are retained byte-for-byte. A typed application may discard unknown
fields only through an explicit policy; the reference implementation's default is to preserve them.

## Resource limits

The reader checks the document and announced lengths before slicing or allocating. The reference
defaults are 256 MiB per document, 64 MiB per Value/field, 16 MiB per string, one million items
per array/map/record, four million decoded Values, and a nesting depth of 128. Applications may
lower these limits. A production profile must state its own limits and allocation policy.

## Deliberately unresolved before standardization

- Whether CRC-32C belongs in the mandatory envelope, should be optional, or should be delegated
  to the containing file format.
- Whether map keys need to support every Value kind or should be limited to strings and integers.
- Whether deterministic byte ordering should be mandatory for maps and whether duplicate keys
  should ever be representable.
- Compression framing and codec registry. This draft leaves compression to SCC's independently
  compressed chunks until block-size and streaming tradeoffs are measured.
- Numeric profile: NaN canonicalization, signed zero, decimal values, and larger integer types.
- Stable type-ID registration, field-ID assignment, rename aliases, defaults, required fields,
  enum evolution, and migration functions.
- Whether unknown fields are preserved automatically for every typed decode or via an explicit
  `UnknownFields` value on types that opt into editing.
- A graph/reference policy. Cycles, object identity, pointers, OS handles, and other resources
  need explicit application semantics or codecs; they are not made portable by this value model.
- A native Swag API and the typed/raw fast paths. This Python code is only a wire reference.
