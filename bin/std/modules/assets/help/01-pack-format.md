# Pack format

A pack is one versioned file of cooked resources, read in byte ranges by a streaming loader.

It holds a header (magic, format version, the identity of its producer and the key of its
content), a table of sections, each a kind of resource chosen by the producer, a table of
resources, each a named run of parts (the levels of a texture, the ranges of a buffer) with a
small descriptor its producer reads before any part (the format and size of a texture), and a
payload cut in chunks. A chunk holds at most [[Assets.Streaming.Pack.ChunkSize]] bytes of a resource
once decompressed, starts on a [[Assets.Streaming.Pack.Alignment]] boundary of the file, and is
decompressed alone, so that any range of a resource is read and decompressed chunk by chunk, on
the CPU or by a storage stack that decompresses in hardware. The table of chunks gives each one's
file offset, stored and output sizes, codec and hash.

[[Assets.Streaming.Pack.Writer]] writes a pack, [[Assets.Streaming.Pack.Index]] parses its
header and tables, and [[Assets.Streaming.Pack.Source]] serves its resources to a
[[Assets.Streaming.Loader]] as an [[Assets.Streaming.ISource]]: the resource of a read is the
name of a resource of the pack, and its range counts the bytes of that resource once
decompressed. The pack lives in [[Assets.Streaming]] because it is the storage counterpart of a
source: its chunks are aligned for direct reads, their codecs are those of
[[Assets.Streaming.Codec]], and its source plugs into the loader like any other. A
[[Assets.Cook.Cache]] stores every cooked result as a pack.

```swag
var writer = Streaming.Pack.Writer.create(producer: 1, key: 42)
let levels: [2] [..] const u8 = ["small", "larger level"]
writer.add(kind: 1, name: "texture", parts: levels)
let bytes = writer.finish()

var memory: Streaming.MemorySource
memory.add("pack", bytes.toSlice())
var source: Streaming.Pack.Source
source.open(expect Streaming.Pack.Index.parse(bytes.toSlice()), "pack", ref memory)
let level = expect source.readResource("texture")
Swag.assert(cast(string, level.toSlice()) == "smalllarger level")
```

The format is little-endian. A reader treats a pack of another format version, producer or key
as absent; the producer folds the version of its own layout into its identity.
