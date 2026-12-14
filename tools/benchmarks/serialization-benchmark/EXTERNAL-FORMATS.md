# External binary formats

TagBin has two distinct competitors: schema-based formats for stable application records, and
schema-free formats for arbitrary value trees. No single benchmark corpus answers both questions.

| Format | Schema and evolution | Unknown or arbitrary values | Access model |
| --- | --- | --- | --- |
| TagBin | Custom major/minor envelope, stable type IDs and field IDs, explicit schema versions, length-delimited values, canonical varints/map ordering, and CRC-32C. Ordinary typed enums still encode their declaration rank; see [`std.core.038`](../../../backlog/std.core.md). | Generic values include arbitrary map keys, byte strings, extensions, and opaque relay of unknown kinds; typed records can relay unknown fields. | Typed fast path decodes into caller-owned values; generic `Value` builds an owned tree. It does not expose a zero-copy generic view. |
| Protocol Buffers | Stable numeric field IDs and enum values ([enum behavior](https://protobuf.dev/programming-guides/enum/)); compatible additions; binary readers can retain unknown fields. `Any` carries a type URL and serialized message, but decoding needs its descriptor. | Typed by default; `Struct` and `Any` provide dynamic carriers. | Usually decodes into message objects. Serialization is not canonical. |
| FlatBuffers | Generated schema; append fields to tables and deprecate removed fields. | Typed schema; unknown table fields can be skipped. | Reads fields in place through offsets without building an object graph. |
| FlexBuffers | No schema required. | Dynamic typed values and maps with flexible string keys, designed as a schema-free companion to FlatBuffers. | Reads values directly from the buffer. |
| Cap’n Proto | Numeric schema fields and explicit compatibility rules; `AnyPointer` supports dynamic access. | Generic pointers and dynamic APIs exist, with schema and union rules. | Little-endian representation designed for direct in-memory and wire access. |
| Apache Avro | Writer and reader schemas resolve defaults, aliases, and compatible changes. | Dynamic datum APIs exist, but binary decoding needs the writer schema. | Compact schema-driven records; container files add schema and block framing. |
| CBOR | No schema; standardized tags provide extensibility. | Any data item can be a map key. Core deterministic encoding orders keys by the bytewise lexical order of deterministic encodings; length-first ordering is an alternate profile. | Generic tree/value APIs; duplicate-key semantics depend on the selected data model. |
| MessagePack | No schema; extensions carry application-defined types. | Maps contain arbitrary objects as keys and values; extension records carry application-defined types. | Generic value APIs; implementations may restrict keys, and the spec does not define canonical map ordering. |
| SBE | Generated schema and versioned message layouts. | A typed low-latency profile, not a generic object format. | Fixed layouts aimed at direct, low-allocation message access. |

## Benchmark profiles

- **Typed records:** compare TagBin with Protocol Buffers, FlatBuffers, Cap’n Proto, Avro, and
  SBE using the same schema and values. Report schema/envelope overhead separately and test old/new
  reader matrices, including read-edit-write preservation of unknown fields.
- **Free-form values:** compare TagBin with CBOR, MessagePack, and FlexBuffers on the same nested
  arrays, maps, byte strings, and extension IDs. Include Protobuf `Struct` or `Any` only as an
  explicit dynamic-carrier profile.
- **Access paths:** distinguish encode/decode into objects from direct in-place traversal, which
  is the design goal of FlatBuffers, FlexBuffers, and Cap’n Proto. Verify that every participant
  produces the same logical data and applies the same compression policy.
- **Performance claims:** compare native implementations under the same runtime and machine when
  available. Python bindings are useful for reproducible size references; their timings include
  language/runtime and binding costs and must not be presented as protocol rankings against native
  Swag TagBin.

## Map-key interoperability profile

TagBin accepts every serializable `Value` kind as a map key and rejects duplicate canonical wire
encodings. Its bytewise ordering rule matches CBOR's core deterministic key-order rule at the encoded
byte level; each format still has different type tags and float policies, so cross-format canonical
bytes require an adapter. TagBin retains the exact binary32/binary64 width and IEEE bits, including
signed zero and NaN payloads, while CBOR's deterministic profile requires the shortest float that
preserves the value and leaves application rules for NaNs and numeric equivalence to the protocol.
MessagePack leaves ordering and key restrictions to implementations. FlexBuffers keeps zero-copy
access but uses string keys for maps. These differences should stay visible in dynamic-value
benchmarks instead of normalizing all formats to string-key JSON objects.

## Authoritative references

- [Protocol Buffers field presence and evolution](https://protobuf.dev/programming-guides/editions/)
- [Protocol Buffers enum behavior](https://protobuf.dev/programming-guides/enum/)
- [Protocol Buffers `Any`](https://protobuf.dev/programming-guides/proto3/)
- [Protocol Buffers serialization is not canonical](https://protobuf.dev/programming-guides/serialization-not-canonical/)
- [FlatBuffers evolution](https://flatbuffers.dev/evolution/)
- [FlatBuffers binary internals](https://flatbuffers.dev/internals/)
- [FlexBuffers](https://flatbuffers.dev/flexbuffers/)
- [Cap’n Proto encoding](https://capnproto.org/encoding.html)
- [Cap’n Proto schema and evolution](https://capnproto.org/language.html)
- [Apache Avro 1.12 specification](https://avro.apache.org/docs/1.12.0/specification/)
- [CBOR data model and core deterministic encoding, RFC 8949](https://www.rfc-editor.org/rfc/rfc8949.html#section-4.2.1)
- [MessagePack specification](https://github.com/msgpack/msgpack/blob/master/spec.md)
- [Simple Binary Encoding message versioning](https://github.com/aeron-io/simple-binary-encoding/wiki/Message-Versioning)
