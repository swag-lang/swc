# Files, paths, and serialization

[[Core.Path]] manipulates path text without accessing the filesystem.
[[Core.File]] and [[Core.Directory]] perform filesystem operations.
[[Core.File.FileStream]], [[Core.ByteStream]], [[Core.ByteSource]], [[Core.ByteSink]], and
[[Core.File.TextReader]] support incremental I/O.

```swag
using Core

let configPath = Path.combine("config", "application.json")
if File.exists(configPath)
{
    let source = try File.readAllText(configPath)

    // Decode the source at the application boundary.
}
```

Use whole-file helpers for small resources and configuration. Prefer streams for
large files, bounded memory use, or processing that can start before the complete
file is available.

`File.readAllText` and `File.writeAllText` use UTF-8 by default. Their encoding
overloads accept [[Core.Text.Encoding]]; reading skips a matching byte-order
mark, while writing can add one. Explicit decoding replaces malformed sequences
with the Unicode replacement character. Writing encodes the complete text
before opening the destination, so unrepresentable text does not truncate an
existing file.

## Decoding a file of any size

[[Core.ByteSource]] and [[Core.ByteSink]] are what a codec reads and writes through. Each has a
file backing and a memory backing behind the same operations, so a decoder written once reads a
ten-hour recording and a byte slice alike, and a file source holds one read window whatever the
length of the file. A read larger than the window goes straight to its destination;
[[Core.ByteSource.peek]] lends the bytes ahead of the read position without copying them, which
is how a walker over frame headers scans a file at the cost of its index.

```swag
using Core

var source = try ByteSource.openFile("recording.mp3")
while not source.isAtEnd()
{
    let header = try source.peek(4)
    let length = frameLength(header)
    try source.skip(length)
}
```

A container writer reserves the totals of its header and fills them in once the last frame has
landed: [[Core.ByteSink.patch]] rewrites bytes the sink already accepted, so writing a long
stream costs the memory of one frame rather than the memory of the result.

```swag
using Core

var sink      = try ByteSink.createFile("clip.avi")
let sizeField = sink.position()
try sink.writeLittleEndian(0_u32)

// ... frames ...
try sink.patch(sizeField, sizeBytes)
try sink.close()
```

`ByteSink.position()` is the logical offset accepted by the sink. If file I/O fails, the file may
contain only part of that stream; the sink closes itself, later writes, patches, and flushes fail,
and `close()` only releases the failed sink without retrying pending bytes. Treat the destination as
incomplete after such an error.

## Memory-mapped files

[[Core.File.MappedFile]] creates independently owned [[Core.File.MappedRegion]]
views for random access to large files. A region may start at any byte offset;
the platform alignment is handled internally.

```swag
using Core

var file   = try File.MappedFile.open("archive.bin", .ReadWrite)
var header = try file.map(0, 4096)
header.writableBytes()[0] = 1
try header.flush()
```

Close all regions before resizing. A region remains usable if its source
[[Core.File.MappedFile]] is closed, but its byte slices become invalid as soon
as the region itself closes. `CopyOnWrite` regions are writable private copies;
their changes are intentionally never persisted.

## Watching a directory

[[Core.Directory.Watcher]] provides a cancellable stream for tools that react
to file edits. Each read has an explicit [[Core.Directory.WatchStatus]]:
changes, timeout, overflow, or cancellation.

```swag
using Core

var options: Directory.WatchOptions
options.recurse = true
var watcher = try Directory.watch("sources", options)

for
{
    let batch = try watcher.next(1000)
    if batch.status == .Overflow
    {
        // Rescan the complete tree because native records were lost.
        continue
    }

    if batch.status == .Cancelled
    {
        break
    }

    for change in batch.changes
    {
        Console.println(change.path)
    }
}
```

Rename records are paired even when a host buffer boundary splits them. A
timeout leaves the native request pending, so repeated timed reads do not create
a notification gap. Call `cancel` from another thread to wake an unbounded
`next`; call `close` only after the reading thread has returned.

## Structured data

[[Core.Serialization]] provides a shared traversal model with JSON, XML, and
tagged-binary readers and writers. JSON is declaration-driven and accepts reordered,
missing, and unknown properties for forward-compatible interchange. The read side
reports malformed input through `fail`; the write side serializes values according
to their reflected fields and serialization attributes. XML writes a `<root>` document
with fields in declaration order and source field names. It writes Boolean and numeric
sequences as space-separated text and escapes XML entities in [[Core.String]] values.
Shapes the XML reader cannot delimit fail with `UnsupportedFormatError` instead of
returning partial output. Carriage returns use a numeric character reference so a
write/read round trip preserves them despite XML line-ending normalization.

Write a value with the declaration-driven XML writer:

```swag
using Core

struct Status
{
    ready: bool
    count: u32
}

var output:  ConcatBuffer
var encoder: Serialization.Encoder!{Serialization.Write.Xml}
try encoder.writeAll(ref output, Status{true, 3})
let xml = output.toString()
```

## TagBin documents

[[Core.Serialization.TagBin]] encodes a versioned binary document with a stable UUID for each
record type and a stable nonzero integer ID for each serialized field. Its fixed header includes
the wire version, schema version, payload size, and CRC-32C checksum. Values are length-delimited,
so readers can skip and retain fields whose kinds they do not understand. The current wire major
is 2.

Major-version 2 minor versions are additive: readers accept newer minor versions with the same
framing rules, while nonzero header flags remain invalid. CRC-32C detects accidental corruption,
not tampering; both TagBin decoders validate it before exposing values. Generic and direct
decoders enforce document, value, string, depth, node, and decoded-allocation limits; the current
decoded-allocation budget is 512 MiB per document.

Use the typed entry points for reflected structs. Give every persisted record a
[[Core.Serialization.TagBinTypeId]] and each serialized field a unique
[[Core.Serialization.TagBinFieldId]]. Add [[Core.Serialization.TagBinUnknownFields]] to an
`Array!{Serialization.UnknownField}` field when edits must preserve fields from newer schemas.

```swag
using Core

#[Serialization.TagBinTypeId("10213243-5465-7687-98a9-bacbdcedfe0f")]
struct Preferences
{
    #[Serialization.TagBinFieldId(1)]
    theme: String

    #[Serialization.TagBinUnknownFields]
    unknown: Array!{Serialization.UnknownField}
}

let original = Preferences{theme: String.from("paper")}
let bytes    = try Serialization.TagBin.encodeTyped(ref original, #typeof(Preferences))

var restored: Preferences
try Serialization.TagBin.decodeTyped(bytes.toSlice(), ref restored, #typeof(Preferences))
```

[[Core.Serialization.TagBin.encode]] and [[Core.Serialization.TagBin.decode]] work with generic
[[Core.Serialization.Value]] record graphs. Both APIs reject invalid checksums, malformed or
noncanonical lengths, invalid UTF-8, unsorted or duplicate field IDs, and documents beyond their
resource limits. Unknown values keep their original wire bytes while they remain unchanged.
Borrowed `string` fields need the unknown-field sidecar to own the backing text; [[Core.String]]
fields own their text directly.

For state with a named schema, [[Core.Serialization.TagBin.encodeNamed]] and
[[Core.Serialization.TagBin.decodeNamed]] use a caller-supplied UUID. Keep
[[Core.Serialization.Key]] unchanged when renaming a persisted field. Concrete structs stored
through an interface use [[Core.Serialization.TypeKey]] as their registered wire identity.

### Tagged unions

The typed and named TagBin entry points encode a tagged union as a sequence of
one or two values. The first is the unsigned storage bits of the discriminator,
including for signed tags. The second is present only for a tag that selects a
payload. Keep the numerical tag values stable across schema revisions. A typed
root union has a `TagBinTypeId` and uses field `1` of its document for the sequence.
A union field in a record uses the field's ID, and its individual payloads do not
need field IDs.

A tag must name a declared enum value, even for an incomplete or extensible enum.
TagBin writes only its active payload. Scalar, numeric enum and owned `String`
payloads are supported. An empty case is supported when reflection exposes every
payload field, as reported by `Swag.TypeInfoFlags.CompleteUnionCases`.
Use the typed or named entry points for unions. The streaming encoder and decoder,
sequences of unions, named interface objects containing a union as their concrete
type, and named substitution callbacks for union cases report
`UnsupportedFormatError`.

A failed decode of a case leaves that union's tag and payload unchanged. On
success TagBin releases the previous payload before installing the replacement.
A containing record can still have other fields updated before a later field
fails.

Treat external input as untrusted. Keep parsing errors at the boundary, add the
filename or protocol context there, and only pass validated values into the rest
of the program.
