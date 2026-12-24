# TagBin wire format (major 2)

The codec of Swag is `Core.Serialization.TagBin`. An independent Python codec,
[tagbin.py](../../bench/serialization-benchmark/tagbin.py), writes the fixture that the
[serialization benchmark](../../bench/serialization-benchmark/README.md) decodes.

TagBin defines a versioned, self-delimiting binary document format. It is independent of the
existing v1 format; v1 readers and writers remain unchanged.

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

The document contains exactly the header and the declared payload. Major version 2 minor
versions are additive-only: they MUST preserve the header and core framing grammar and MUST NOT
change the meaning of assigned kinds, subtypes, or existing fields. A major-2 reader MUST accept
any higher minor version, process the core grammar it understands, and skip or retain
length-delimited fields and values it does not understand. It MUST reject an unsupported major
version, trailing bytes, a truncated payload, or a CRC mismatch. Flags are permanently reserved
as zero for major version 2; any nonzero flags are invalid. A future format that needs flags or
incompatible framing MUST use a new major version. CRC-32C uses the Castagnoli polynomial
(`0x82F63B78`, reflected), initial value `0xFFFFFFFF`, and final XOR `0xFFFFFFFF`.

CRC-32C detects accidental corruption only; it provides no authentication or protection against
intentional modification. A decoder MUST validate the complete root-payload CRC before exposing
decoded values to its caller or triggering application-visible side effects. A streaming decoder
therefore needs to buffer the document or perform a validation pass before exposing values.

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
extensions. Type IDs and extension IDs MUST never be reassigned to a different semantic entity.
A field ID MUST never be reused within its containing type, including after that field is removed;
removed IDs are permanently reserved. Renames retain the same ID.

For a given type, increasing `schema_version` denotes additive, backward-compatible evolution:
existing field IDs retain their meaning and wire interpretation, and new fields use new IDs.
Readers MUST accept a higher `schema_version` and process fields they understand. Generic readers
MUST retain unknown fields. Typed readers MUST retain unknown fields when configured for
lossless relay (for example, with an unknown-field sidecar); otherwise they MAY skip them.
Incompatible changes require a new type ID or an explicitly defined application migration and
MUST NOT be represented as an additive schema-version increment.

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
| 13 | Unassigned value kind | Preserve the complete node as an opaque value |
| 14 | Packed homogeneous array | Packed subtype, canonical item count, then packed items |
| 15–255 | Unassigned value kind | Preserve the complete node as an opaque value |

The nested record body uses the root record field-entry layout. Record field IDs and schema
versions are unsigned integers with the limits stated above. A map is a sequence of key/value
pairs; keys may be any Value. Map-key identity is the bytewise identity of the complete encoded
key node; it is wire identity, not semantic `Value` equality. Encoders sort entries by those
bytes and reject duplicate byte encodings; decoders reject duplicate or unsorted keys by the same
rule. Consequently, a retained legacy kind-9 array key and its kind-14 canonical encoding MAY be
distinct map keys even when they decode to semantically equal Values. Freshly constructed keys
use the canonical encoding rules in this specification. Applications that require semantic key
equality MUST normalize keys or restrict key types accordingly. Arrays retain their order. Fresh
canonical encoders use kind 14 for nonempty homogeneous
arrays of supported values; empty and mixed arrays use kind 9. Readers accept kind 9 homogeneous
arrays for compatibility and retain their original node bytes for unchanged relay. Constructed or
edited arrays are emitted canonically as kind 14 when eligible. Packed kind 14 starts with a subtype
byte and a canonical item count. Subtypes
are: 0 boolean (LSB-first bits, zero padding), 1 signed ZigZag varints, 2 unsigned varints, 3
little-endian binary32, 4 little-endian binary64, and 5 repeated UTF-8 byte length plus strict
UTF-8 bytes. The item count is nonzero and each logical item counts toward node/depth limits.
Unknown packed subtypes remain opaque kind-14 values. Future assignments may define any currently
unassigned kind; older readers retain it as opaque bytes. Extensions are length-delimited opaque
values; a reader without the extension codec preserves their complete node.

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

Readers MUST use overflow-safe arithmetic and validate announced lengths and counts before
slicing, reserving, or allocating. They MUST reject inputs exceeding the stated document, Value,
string, item-count, node-count, and depth caps before allocating for the oversized input or
container. This profile's limits are 256 MiB per document,
64 MiB per Value/field, 16 MiB per string, one million items per array/map/record, four million
decoded Values, and a nesting depth of 128. Implementations MUST account for cumulative decoded
allocation, including node/container storage, retained unknown data, strings/bytes, and temporary
decode buffers. The exact runtime memory bound is implementation-specific because object and
allocator overhead cannot be computed portably; implementations MUST document and enforce a
conservative memory bound or allocation policy. The Swag profile's charged decoded-allocation
budget is 512 MiB per document; its conservative charge is twice each requested allocation plus
64 bytes per allocation request. This accounting is an enforceable cap rather than a promise about
exact allocator overhead. Applications may lower the profile limits.

## Resolved TagBin profile

These are normative choices for TagBin. They supersede the earlier open questions above.
They still require independent review before the format is declared stable.

- CRC-32C is mandatory and covers the complete root payload. Containers may add their own checks,
  but they do not replace this check.
- Maps may use any Value as a key. Key identity is complete encoded node bytes (wire identity),
  not semantic Value equality. Encoders sort by those bytes and duplicate byte encodings are
  invalid; decoders reject duplicate keys and noncanonical order. Legacy kind-9 and kind-14
  encodings may therefore be distinct keys even when they decode to equal Values.
- Integers use the defined 64-bit signed and unsigned kinds. Floats are IEEE-754 binary32/binary64;
  encoders and readers preserve all NaN payload bits and signed zero. Decimal and wider integers
  use registered extensions until a new core kind is standardized.
- Core TagBin has no compression. SCC or another block/container transport may compress its
  own independently framed blocks and must identify the codec there.
- Root and nested records require explicit nonzero UUID type IDs. Every serialized field requires
  an explicit nonzero u32 field ID, unique within its containing struct. Type IDs must be unique
  within a schema set and MUST never be reassigned; field IDs MUST never be reused within a type,
  including after removal. Renames retain their IDs; adding or changing aliases is application
  policy. Extension IDs likewise MUST never be reassigned to a different semantic entity.
- Major-2 minor versions are additive-only and MUST retain the core wire grammar. Readers MUST
  accept higher minor versions under that grammar; major-2 flags remain permanently zero.
- Higher schema versions for a type MUST be additive and backward-compatible. Readers process
  known fields and generic readers retain unknown fields; typed readers preserve unknown fields
  when configured for lossless relay, or may skip them otherwise. Incompatible changes require a
  new type ID or an explicit application migration.
- CRC-32C is corruption detection, not authentication. Decoders MUST verify the complete root
  payload CRC before exposing values or triggering application-visible side effects.
- Readers MUST use overflow-safe bounds checks before allocation, honor all stated size/count/
  depth limits, account cumulative decoded allocation, and enforce a documented implementation-
  specific memory bound where exact runtime allocation cannot be computed portably.
- Missing fields leave the destination's caller-initialized defaults intact. Required-field
  validation, migrations, aliases, and enum fallback behavior belong to the typed application
  layer and must be explicit there. Numeric enum values are accepted only when declared, unless
  the enum is marked open or flags-based.
- Generic `Value` decoding retains every field, including unrecognized field kinds. Typed structs
  that need to survive an edit must declare one `TagBinUnknownFields` sidecar; otherwise a typed
  decode skips fields it does not know. Sidecar fields are re-emitted only if they do not collide
  with known field IDs.
- Pointers, cycles, object identity, handles, and process-local resources have no implicit graph
  semantics. They require a registered extension with its own portable payload and lifecycle
  policy.

Swag exposes two distinct typed paths. `Serialization.TagBin.encodeTyped/decodeTyped` selects a
direct reflected path for supported schema shapes and falls back to a temporary `Value` tree for
tuples and other shapes outside that path. The typed API supports scalar numbers, booleans, numeric
enums, `Core.String`, static and dynamic arrays, byte arrays, tuples, and nested records. Its
generic `Value` API also supports maps, extensions, and arbitrary nested values. Borrowed strings
in typed structs require a `TagBinUnknownFields` ownership sidecar; borrowed-string arrays are
rejected.

`Serialization.Encoder!{Write.TagBin}` and `Serialization.Decoder!{Read.TagBin}` stream directly
between reflected structs and the wire buffer without constructing a `Value` tree. They support
scalar fields, owned and sidecar-backed borrowed strings, numeric enums, nested records, arrays,
and byte arrays. Maps and tuples currently require the generic/typed `Value` path. Compression,
custom sections, runtime type values, interfaces, and custom `ISerialize` implementations are not
defined by this profile and must fail explicitly. Migration functions and registered
pointer/resource extensions remain application-level work. Implementations must document which
API surface they provide and must never silently omit unsupported fields.
