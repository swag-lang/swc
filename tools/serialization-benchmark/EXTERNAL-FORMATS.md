# External binary formats

TagBin has two distinct competitors: schema-based formats for stable application records, and
schema-free formats for arbitrary value trees. No single benchmark corpus answers both questions.

| Format | Schema and evolution | Unknown or arbitrary values | Access model |
| --- | --- | --- | --- |
| Protocol Buffers | Stable numeric field IDs; compatible additions; binary readers can retain unknown fields. `Any` carries a type URL and serialized message, but decoding needs its descriptor. | Typed by default; `Struct` and `Any` provide dynamic carriers. | Usually decodes into message objects. Serialization is not canonical. |
| FlatBuffers | Generated schema; append fields to tables and deprecate removed fields. | Typed schema; unknown table fields can be skipped. | Reads fields in place through offsets without building an object graph. |
| FlexBuffers | No schema required. | Dynamic typed values and maps, designed as a schema-free companion to FlatBuffers. | Reads values directly from the buffer. |
| Cap’n Proto | Numeric schema fields and explicit compatibility rules; `AnyPointer` supports dynamic access. | Generic pointers and dynamic APIs exist, with schema and union rules. | Little-endian representation designed for direct in-memory and wire access. |
| Apache Avro | Writer and reader schemas resolve defaults, aliases, and compatible changes. | Dynamic datum APIs exist, but binary decoding needs the writer schema. | Compact schema-driven records; container files add schema and block framing. |
| CBOR | No schema; standardized tags provide extensibility. | Native integers, floats, byte strings, arrays, maps, and tags. | Generic tree/value APIs; deterministic encoding is a selected profile. |
| MessagePack | No schema; extensions carry application-defined types. | Native byte strings, arrays, maps, and extension records. | Generic value APIs; evolution policy belongs to the application. |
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

## Authoritative references

- [Protocol Buffers field presence and evolution](https://protobuf.dev/programming-guides/editions/)
- [Protocol Buffers `Any`](https://protobuf.dev/programming-guides/proto3/)
- [Protocol Buffers serialization is not canonical](https://protobuf.dev/programming-guides/serialization-not-canonical/)
- [FlatBuffers evolution](https://flatbuffers.dev/evolution/)
- [FlatBuffers binary internals](https://flatbuffers.dev/internals/)
- [FlexBuffers](https://flatbuffers.dev/flexbuffers/)
- [Cap’n Proto encoding](https://capnproto.org/encoding.html)
- [Cap’n Proto schema and evolution](https://capnproto.org/language.html)
- [Apache Avro 1.12 specification](https://avro.apache.org/docs/1.12.0/specification/)
- [CBOR, RFC 8949](https://www.rfc-editor.org/rfc/rfc8949.html)
- [MessagePack specification](https://github.com/msgpack/msgpack/blob/master/spec.md)
- [Simple Binary Encoding message versioning](https://github.com/aeron-io/simple-binary-encoding/wiki/Message-Versioning)
