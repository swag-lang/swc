#global if #command == Swag.CompilerCommand.Test
#global private

struct ReverseSccCodec
{
    codecId: Guid128
}

impl Scc.ICodec for ReverseSccCodec
{
    mtd impl id()->Guid128 => .codecId

    mtd impl encode(source: [..] const u8)->Array!{u8} fail
    {
        var result: #returntype
        result.resize(source.count)
        for value, index in source
        {
            result[source.count - index - 1] = value
        }

        return result
    }

    mtd impl decode(source: [..] const u8, decodedSize: u64)->Array!{u8} fail
    {
        if source.count != decodedSize
        {
            fail Errors.InvalidFormatError{"reverse test codec received a different size"}
        }

        return try .encode(source)
    }
}

func sccTestId(text: string)->Guid128 => expect Guid128.parse(text)

func readSccHeaderSize(bytes: [..] const u8)->u64 fail
{
    var source = ByteSource.openMemory(bytes)
    try source.seek(16)
    return try source.readLittleEndian!{u64}()
}

func alignSccFileSize(value: u64)->u64 fail
{
    if value > Swag.U64.Max - 7
    {
        fail Errors.OverflowError{"test SCC size overflow"}
    }

    return (value + 7) & ~7_u64
}

func sccTestPrepareEmptyValue(value: *Serialization.Value)
{
    if value.valueKind() == .Text
    {
        let text = value.textBuffer()
        if text.count == 0
        {
            text.reserve(1)
        }
    }
    else if value.valueKind() == .Bytes
    {
        let bytes = value.bytesBuffer()
        if bytes.count == 0
        {
            bytes.reserve(1)
        }
    }
    else if value.valueKind() == .Array
    {
        let items = value.arrayBuffer()
        if items.count == 0
        {
            items.reserve(1)
        }

        for index in items.count
        {
            sccTestPrepareEmptyValue(items.opIndexPtr(index))
        }
    }
    else if value.valueKind() == .Record
    {
        let fields = value.recordFieldsBuffer()
        if fields.count == 0
        {
            fields.reserve(1)
        }

        for index in fields.count
        {
            let field = fields.opIndexPtr(index)
            sccTestPrepareEmptyValue(ref (deref field).value)
        }
    }
}

func sccTestRecordAtVersion(source: *const Serialization.Value, typeId: Guid128, version: u32)->Serialization.Value fail
{
    var result = try Serialization.Value.record(typeId, version)
    let fields = try source.recordFields()
    for ref field in fields
    {
        var value = field.value
        sccTestPrepareEmptyValue(ref value)
        try result.reserveRecordFields(result.count() + 1)
        try result.addFieldMove(field.id, #move value)
    }

    return result
}

func sccTestWriteV2Header(path: string, header: *Serialization.Value) fail
{
    var declaredSize = 0_u64
    var encoded: Array!{u8}
    var stable       = false
    for 32
    {
        encoded = try Serialization.TagBin.encode(header)
        let nextSize = try alignSccFileSize(Scc.PrefixSize + encoded.count)
        if nextSize == declaredSize
        {
            stable = true
            break
        }

        declaredSize = nextSize
        try header.setField(4, Serialization.Value.fromU64(declaredSize))
    }

    Swag.require(stable)

    var file: Array!{u8}
    file.add("SWAGSCC\0")
    var prefix = ByteStream.openWrite(ref file)
    prefix.setPosition(file.count)
    prefix.writeLittleEndian(Scc.FormatMajor)
    prefix.writeLittleEndian(Scc.FormatMinor)
    prefix.writeLittleEndian(0_u32)
    prefix.writeLittleEndian(encoded.count)
    prefix.writeLittleEndian(Hash.Crc32.compute(encoded.toSlice()))
    prefix.writeLittleEndian(0_u32)
    prefix.writeBytes(encoded.toSlice())
    file.resize(declaredSize)
    try File.writeAllBytes(path, file.toSlice())
}

namespace Scc
{
    impl ChunkInfo
    {
        func withMismatchedChecksum(id, kind: Guid128, size: u64, checksum: u32)->ChunkInfo
        {
            return ChunkInfo{id: id, typeId: kind, storedSize: size, decodedSize: size,
                             storedChecksum: checksum, decodedChecksum: checksum ^ 1}
        }

        func withDeflatePayload(id, kind: Guid128, stored: [..] const u8, decodedSize: u64)->ChunkInfo
        {
            return ChunkInfo{id: id, typeId: kind, codecId: deflateCodecId(), storedSize: stored.count,
                             decodedSize: decodedSize, storedChecksum: Hash.Crc32.compute(stored)}
        }
    }
}

// Isolates Value record field construction used by SCC's TagBin header encoder.
#test
{
    let typeId    = sccTestId("ea9ac8ef-92ce-4a80-b1a0-43ebc1ff7f1a")
    var record    = expect Serialization.Value.record(typeId, 1)
    var textValue = expect Serialization.Value.fromText("direct value field")
    expect record.addFieldMove(1, #move textValue)
    var secondText = expect Serialization.Value.fromText("second direct value field")
    expect record.addFieldMove(2, #move secondText)
    var bytesValue = Serialization.Value.fromBytes([1_u8, 2, 3, 4])
    expect record.addFieldMove(3, #move bytesValue)

    var child     = expect Serialization.Value.record(sccTestId("3a9a0a61-bc67-4283-9eb3-44ecea2fd5fe"), 1)
    var childText = expect Serialization.Value.fromText("nested text")
    expect child.addFieldMove(1, #move childText)
    var childArray     = Serialization.Value.array()
    var childArrayText = expect Serialization.Value.fromText("array text")
    expect childArray.appendMove(#move childArrayText)
    expect child.addFieldMove(2, #move childArray)
    expect record.addFieldMove(4, #move child)
    var emptyText = expect Serialization.Value.fromText("")
    emptyText.textBuffer().reserve(1)
    expect record.addFieldMove(5, #move emptyText)
    var emptyBytes = Serialization.Value.fromBytes([])
    emptyBytes.bytesBuffer().reserve(1)
    expect record.addFieldMove(6, #move emptyBytes)
    var emptyArray = Serialization.Value.array()
    emptyArray.arrayBuffer().reserve(1)
    expect record.addFieldMove(7, #move emptyArray)

    var container = Serialization.Value.array()
    expect container.appendMove(#move record)
    Swag.require(container.count() == 1)
    let decodedRecord = expect container.item(0)
    let field         = unwrap decodedRecord.findField(1)
    Swag.require((expect field.asText()) == "direct value field")
}

// Isolates an empty SCC v2 header from chunk metadata and payload handling.
#test
{
    let path = CoreTests.makeFilesystemTestPath("core_scc_v2_empty_safe.tmp")
    defer discard catch File.delete(path)
    var writer: Scc.Writer
    writer.initialize(sccTestId("5516fea9-14c3-462b-b0c0-6cc9152b2939"))
    expect writer.setFormatVersion(Scc.FormatMajor)
    writer.setIdentity(sccTestId("5e4d77d1-b3df-42c8-8841-f94204adfb57"), 1)
    expect writer.saveAtomic(path)
    var reader: Scc.Reader
    expect reader.initialize(path)
    Swag.require((reader.chunks()).count == 0)
}

// The header and one selected chunk are sufficient; unrelated payload corruption is lazy.
#test
{
    let path = CoreTests.makeFilesystemTestPath("core_scc_random_access.tmp")
    defer discard catch File.delete(path)

    let kind        = sccTestId("fc9456cf-5ec9-4710-bd12-b6bdd64a77a5")
    let previewRole = sccTestId("582e4036-ee6f-45b5-86d9-7972bb7e0a19")
    let imageRole   = sccTestId("b390ebc7-2563-4898-82ff-67cc398d7cd3")
    let bytesType   = sccTestId("679e4f35-8ef2-40b1-9af5-a0ddc03276df")
    let deflate     = Scc.deflateCodecId()

    var manifest: Scc.Manifest
    manifest.name = "Indexed document"
    manifest.tags.add("library")

    var writer: Scc.Writer
    writer.initialize(kind)
    deref writer.manifest() = #move manifest
    let previewId = expect writer.addChunk("small preview", {typeId: bytesType, roleId: previewRole, flags: .Required})

    var large: Array!{u8}
    large.resize(256 * 1024)
    for ref value, index in large
    {
        deref value = cast(u8, (index & 0xFF))
    }

    let imageId = expect writer.addChunk(large.toSlice(), {typeId: bytesType, roleId: imageRole, codecId: deflate})
    expect writer.saveAtomic(path)

    var imageOffset: u64
    scope
    {
        var index: Scc.Reader
        expect index.initialize(path)
        Swag.require(index.kind() == kind)
        Swag.require(index.manifest().name == "Indexed document")
        Swag.require((index.chunks()).count == 2)
        Swag.require(index.findRole(previewRole)!.id == previewId)
        imageOffset = index.findChunk(imageId)!.offset
    }

    var stream  = expect File.open(path, .Open, .ReadWrite, .Read)
    var damaged = 0xA5_u8
    expect stream.writeAllAt(imageOffset, Swag.makeSlice(ref damaged, 1))
    stream.close()

    // Opening and reading the preview do not touch the damaged image payload.
    var reader: Scc.Reader
    expect reader.initialize(path)
    var preview = expect reader.readChunk(previewId)
    Swag.require(Slice.equals(preview.toSlice(), "small preview"))
    var damagedErrorOutcome: Swag.Error
    discard catch reader.readChunk(imageId) into damagedErrorOutcome
    let damagedError = damagedErrorOutcome.value()
    Swag.require(damagedError != null)
}

// Stored bytes can pass their own checksum while the decoded checksum is inconsistent.
#test
{
    let path = CoreTests.makeFilesystemTestPath("core_scc_stored_checksums.tmp")
    defer discard catch File.delete(path)

    const Payload = "stored content"
    let kind     = sccTestId("c80a0567-314c-44dd-9370-20047131490e")
    let id       = sccTestId("022eaea7-dbac-40c8-8100-399dd41bb0a2")
    let checksum = Hash.Crc32.compute(Payload)
    let info     = Scc.ChunkInfo.withMismatchedChecksum(id, kind, Payload.count, checksum)

    var writer: Scc.Writer
    writer.initialize(kind)
    expect writer.addStoredChunk(Payload, ref info)
    expect writer.saveAtomic(path)

    var reader: Scc.Reader
    expect reader.initialize(path)
    let stored = expect reader.readStoredChunk(id)
    Swag.require(Slice.equals(stored.toSlice(), Payload))

    var outcome: Swag.Error
    discard catch reader.readChunk(id) into outcome
    Swag.require(outcome.value() is Errors.InvalidFormatError)
}

// Predefined Deflate and a caller-provided codec both round-trip independently.
#test
{
    let path = CoreTests.makeFilesystemTestPath("core_scc_codecs.tmp")
    defer discard catch File.delete(path)

    let kind = sccTestId("c80a0567-314c-44dd-9370-20047131490e")
    let role = sccTestId("d31f4fd8-a007-4ed0-8561-e41dfe7e010d")
    let type = sccTestId("022eaea7-dbac-40c8-8100-399dd41bb0a2")

    let deflate = Scc.deflateCodecId()
    var custom  = ReverseSccCodec{codecId: sccTestId("9319fcf9-c8de-42aa-993a-06cb37a77e85")}
    var writer: Scc.Writer
    writer.initialize(kind)
    writer.registerCodec(ref custom)
    let customId  = expect writer.addChunk("custom codec", {typeId: type, roleId: role, codecId: custom.codecId})
    let deflateId = expect writer.addChunk("deflate deflate deflate deflate", {typeId: type, roleId: role, codecId: deflate})
    expect writer.saveAtomic(path)

    var reader: Scc.Reader
    expect reader.initialize(path)
    var missingCodecOutcome: Swag.Error
    discard catch reader.readChunk(customId) into missingCodecOutcome
    let missingCodec = missingCodecOutcome.value()
    Swag.require(missingCodec != null)
    reader.registerCodec(ref custom)

    let customBytes  = expect reader.readChunk(customId)
    let deflateBytes = expect reader.readChunk(deflateId)
    Swag.require(Slice.equals(customBytes.toSlice(), "custom codec"))
    Swag.require(Slice.equals(deflateBytes.toSlice(), "deflate deflate deflate deflate"))
}

// The built-in decoder enforces the declared size as it produces output.
#test
{
    let path = CoreTests.makeFilesystemTestPath("core_scc_deflate_output_limit.tmp")
    defer discard catch File.delete(path)

    const DeclaredSize = 16_u64
    let kind   = sccTestId("c80a0567-314c-44dd-9370-20047131490e")
    let id     = sccTestId("022eaea7-dbac-40c8-8100-399dd41bb0a2")
    var codec: Compress.ZLib
    let packed = expect codec.compress("this payload needs more than sixteen decoded bytes")
    let info   = Scc.ChunkInfo.withDeflatePayload(id, kind, packed.toSlice(), DeclaredSize)

    var writer: Scc.Writer
    writer.initialize(kind)
    expect writer.addStoredChunk(packed.toSlice(), ref info)
    expect writer.saveAtomic(path)

    var reader: Scc.Reader
    expect reader.initialize(path, {maxDecodedChunk: DeclaredSize})
    var outcome: Swag.Error
    discard catch reader.readChunk(id) into outcome
    Swag.require(outcome.value() is Errors.UnsupportedFormatError)
}

// Stored chunks can be copied without knowing their codec; corruption is rejected before the
// destination writer accepts the chunk.
#test
{
    let sourcePath = CoreTests.makeFilesystemTestPath("core_scc_stored_source.tmp")
    let copyPath   = CoreTests.makeFilesystemTestPath("core_scc_stored_copy.tmp")
    defer
    {
        discard catch File.delete(sourcePath)
        discard catch File.delete(copyPath)
    }

    let kind  = sccTestId("e6f71e08-c56a-4d70-a546-17b4b58b03c2")
    let role  = sccTestId("d8993350-f65a-4992-ac77-600284eaaad6")
    let type  = sccTestId("ecbc60fa-28d7-49e4-86b1-f6c1616fa26e")
    var codec = ReverseSccCodec{codecId: sccTestId("b9623a96-6cb1-4a35-9ec3-5a99a9c006a1")}

    var original: Scc.Writer
    original.initialize(kind)
    original.registerCodec(ref codec)
    original.manifest().name = "Original metadata"
    let id = expect original.addChunk("payload for an unknown codec", {typeId: type, roleId: role, codecId: codec.codecId})
    expect original.saveAtomic(sourcePath)

    var source: Scc.Reader
    expect source.initialize(sourcePath)
    let info   = unwrap source.findChunk(id)
    let stored = expect source.readStoredChunk(id)

    var copy: Scc.Writer
    copy.initialize(kind)
    copy.setIdentity(source.id(), source.generation() + 1)
    deref copy.manifest() = deref source.manifest()
    copy.manifest().name  = "Updated metadata"

    var damaged = stored
    damaged[0] = damaged[0] ^ 1
    var badChecksum: Swag.Error
    discard catch copy.addStoredChunk(damaged.toSlice(), info) into badChecksum
    Swag.require(badChecksum.value() != null)
    expect copy.addStoredChunk(stored.toSlice(), info)
    source.close()
    expect copy.saveAtomic(copyPath)

    var reopened: Scc.Reader
    expect reopened.initialize(copyPath)
    Swag.require(reopened.id() == source.id())
    Swag.require(reopened.generation() == source.generation() + 1)
    Swag.require(reopened.manifest().name == "Updated metadata")
    Swag.require(reopened.findChunk(id)!.codecId == codec.codecId)
    let copiedStored = expect reopened.readStoredChunk(id)
    Swag.require(Slice.equals(copiedStored.toSlice(), stored.toSlice()))
    reopened.registerCodec(ref codec)
    let decoded = expect reopened.readChunk(id)
    Swag.require(Slice.equals(decoded.toSlice(), "payload for an unknown codec"))
}

// Header limits are enforced before the decoder allocates attacker-controlled sizes.
#test
{
    let path = CoreTests.makeFilesystemTestPath("core_scc_limits.tmp")
    defer discard catch File.delete(path)

    var writer: Scc.Writer
    writer.initialize(sccTestId("a2866312-8a4d-49dd-97b0-17c91c8dfb65"))
    discard expect writer.addChunk("data", {})
    expect writer.saveAtomic(path)

    var limits: Scc.ReadLimits
    limits.maxHeaderSize = 1
    var reader: Scc.Reader
    var limitErrorOutcome: Swag.Error
    discard catch reader.initialize(path, limits) into limitErrorOutcome
    let limitError = limitErrorOutcome.value()
    Swag.require(limitError != null)
    expect File.delete(path)
}

// Every bucket of a large header contributes to its size, checksum, and metadata.
#test
{
    func propertyByte(index, offset: u64)->u8
    {
        return cast(u8, (index + (index >> 8) * 3 + offset * 7 + (offset >> 8) * 11) & 0xFF)
    }

    func addProperty(manifest: *Scc.Manifest, index, length: u64)
    {
        var property: Scc.Property
        property.name       = Format.toString("test.property.%", index)
        property.value.kind = .Bytes
        property.value.bytesValue.resize(length)
        for ref byte, offset in property.value.bytesValue
        {
            deref byte = propertyByte(index, offset)
        }

        manifest.properties.add(#move property)
    }

    const PropertyCount    = 257_u64
    const PropertyBytes    = 256_u64
    const GrowthBytes      = 16 * 1024 + 17_u64
    const ChunkAlignment   = 4096_u32
    const HeaderSizeOffset = 16_u64
    const Payloads         = ["preview", "notes", "", "revision payload"]
    let path = CoreTests.makeFilesystemTestPath("core_scc_header_buckets.tmp")
    defer discard catch File.delete(path)

    var writer: Scc.Writer
    writer.initialize(sccTestId("1468fea9-14c3-462b-b0c0-6cc9152b2939"))
    let identity = sccTestId("8133da51-3efc-42ad-a851-c89a61588f79")
    let manifest = writer.manifest()
    for index in PropertyCount
    {
        addProperty(manifest, index, PropertyBytes)
    }

    var chunkIds: Array!{Guid128}
    for payload, index in Payloads[until 3]
    {
        let alignment = index ? ChunkAlignment : 8_u32
        chunkIds.add(expect writer.addChunk(payload, {alignment: alignment}))
    }

    var previousSize, previousFirst, previousEmpty: u64
    for generation in [1_u64, 2]
    {
        let name = generation == 1 ? "Large header" : "Large header with one more chunk"
        manifest.name = name
        writer.setIdentity(identity, generation)
        if generation == 2
        {
            addProperty(manifest, PropertyCount, GrowthBytes)
            chunkIds.add(expect writer.addChunk(Payloads[3], {}))
        }

        expect writer.saveAtomic(path)
        let bytes = expect File.readAllBytes(path)
        let wire  = bytes.toSlice()
        Swag.require(wire.count >= Scc.PrefixSize)
        var prefix = ByteSource.openMemory(wire)
        expect prefix.seek(HeaderSizeOffset)
        let headerSize = expect prefix.readLittleEndian!{u64}()
        let headerCrc  = expect prefix.readLittleEndian!{u32}()
        Swag.require(headerSize > 64 * 1024 and headerSize <= wire.count - Scc.PrefixSize)
        Swag.require(headerSize > previousSize + 16 * 1024)
        previousSize = headerSize
        let headerEnd = Scc.PrefixSize + headerSize
        Swag.require(headerCrc == Hash.Crc32.compute(wire[Scc.PrefixSize until headerEnd]))

        var reader: Scc.Reader
        expect reader.initialize(path)
        defer reader.close()
        Swag.require(reader.id() == identity and reader.generation() == generation)
        let propertyCount = PropertyCount + generation - 1
        Swag.require(reader.manifest().name == name and reader.manifest().properties.count == propertyCount)
        for index in [0_u64, PropertyCount / 2, propertyCount - 1]
        {
            let property = ref reader.manifest().properties[index]
            let length   = index < PropertyCount ? PropertyBytes : GrowthBytes
            Swag.require(property.name == Format.toString("test.property.%", index))
            Swag.require(property.value.kind == .Bytes and property.value.bytesValue.count == length)
            for byte, offset in property.value.bytesValue
            {
                Swag.require(byte == propertyByte(index, offset))
            }
        }

        Swag.require(reader.chunks().count == chunkIds.count)
        let first = reader.findChunk(chunkIds[0])!.offset
        let empty = reader.findChunk(chunkIds[2])!.offset
        Swag.require(first > previousFirst and empty > previousEmpty)
        previousFirst = first
        previousEmpty = empty

        var offset = headerEnd
        for id, index in chunkIds
        {
            let alignment = (index == 1 or index == 2) ? cast(u64, ChunkAlignment) : 8_u64
            offset = (offset + alignment - 1) & ~(alignment - 1)
            let info = unwrap reader.findChunk(id)
            Swag.require(info.offset == offset and info.storedSize == Payloads[index].count)
            let payload = expect reader.readChunk(id)
            Swag.require(Slice.equals(payload.toSlice(), Payloads[index]))
            offset += info.storedSize
        }

        Swag.require(wire.count == offset)
    }
}

// Empty containers remain valid and closing a reader releases the Windows file lock.
#test
{
    let path = CoreTests.makeFilesystemTestPath("core_scc_empty.tmp")
    defer discard catch File.delete(path)

    var manifest: Scc.Manifest
    manifest.name = "Metadata only"
    var writer: Scc.Writer
    writer.initialize(sccTestId("0293583e-3019-4a79-9ba6-0678436dcf67"))
    deref writer.manifest() = #move manifest
    expect writer.saveAtomic(path)

    var reader: Scc.Reader
    expect reader.initialize(path)
    Swag.require(reader.manifest().name == "Metadata only")
    Swag.require((reader.chunks()).count == 0)
    reader.close()

    expect File.delete(path)
    Swag.require(not File.exists(path))
}

// Reinitializing a writer starts with an empty manifest and no old chunks.
#test
{
    let path = CoreTests.makeFilesystemTestPath("core_scc_reinitialize.tmp")
    defer discard catch File.delete(path)

    var writer: Scc.Writer
    writer.initialize(sccTestId("ac28b1b8-f5af-4a37-9c84-00b0889b5611"))
    writer.manifest().name = "old metadata"
    let reusedId = expect writer.addChunk("old payload", {})

    let nextKind = sccTestId("5c8f45c9-7389-44e1-a3d3-7fa56bce2684")
    writer.initialize(nextKind)
    Swag.require(writer.manifest().name.isEmpty())
    expect writer.saveAtomic(path)

    var reader: Scc.Reader
    expect reader.initialize(path)
    Swag.require(reader.kind() == nextKind)
    Swag.require(reader.manifest().name.isEmpty())
    Swag.require(reader.chunks().count == 0)
    reader.close()

    discard expect writer.addChunk("new payload", {id: reusedId})
    var duplicate: Swag.Error
    discard catch writer.addChunk("extra", {id: reusedId}) into duplicate
    Swag.require(duplicate.value() is Errors.BadParameterError)
    expect writer.saveAtomic(path)
    expect reader.initialize(path)
    let data = expect reader.readChunk(reusedId)
    Swag.require(reader.chunks().count == 1 and Slice.equals(data.toSlice(), "new payload"))
}

// The virtual hierarchy can group one logical file and its alternate representations.
#test
{
    let path = CoreTests.makeFilesystemTestPath("core_scc_hierarchy.tmp")
    defer discard catch File.delete(path)

    var writer: Scc.Writer
    writer.initialize(sccTestId("ad14e4cc-b1eb-4b73-b655-77b246771976"))
    let png = expect writer.addChunk("png", {typeId: sccTestId("1b0c8d6a-e6b8-412f-8bd2-da8167f625d6")})
    let jpg = expect writer.addChunk("jpg", {typeId: sccTestId("e4c7db2f-a433-40bf-a0c2-3eac0ea981ff")})

    var folder: Scc.Entry
    folder.id   = sccTestId("e642cf23-a0d7-4c3c-a364-4285b3e69f95")
    folder.kind = .Directory
    folder.name = "images"
    writer.manifest().entries.add(folder)

    var image: Scc.Entry
    image.id           = sccTestId("90ba499a-c9e1-45fb-bbd2-65931544c0c3")
    image.parentId     = folder.id
    image.kind         = .File
    image.name         = "capture"
    image.primaryChunk = png
    image.variantChunks.add(jpg)
    writer.manifest().entries.add(image)
    expect writer.saveAtomic(path)

    var reader: Scc.Reader
    expect reader.initialize(path)
    Swag.require(reader.manifest().entries.count == 2)
    Swag.require(reader.manifest().entries[1].parentId == folder.id)
    Swag.require(reader.manifest().entries[1].variantChunks[0] == jpg)
}

// Invalid virtual references fail before an existing destination can be replaced.
#test
{
    let path = CoreTests.makeFilesystemTestPath("core_scc_invalid_manifest.tmp")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, "keep me")

    var writer: Scc.Writer
    writer.initialize(sccTestId("84fef8e9-d020-465b-8f4e-81ef18400ce9"))
    var entry: Scc.Entry
    entry.id           = sccTestId("0171e40a-07fa-4da9-b0b0-47cb7a95f676")
    entry.kind         = .File
    entry.primaryChunk = sccTestId("05438e64-524b-4ba7-ac81-794e80bf4733")
    writer.manifest().entries.add(entry)

    var invalidOutcome: Swag.Error
    discard catch writer.saveAtomic(path) into invalidOutcome
    let invalid = invalidOutcome.value()
    Swag.require(invalid != null)
    let bytes = expect File.readAllBytes(path)
    Swag.require(Slice.equals(bytes.toSlice(), "keep me"))
}

// Cyclic virtual-directory parents are rejected before the destination is replaced.
#test
{
    let path = CoreTests.makeFilesystemTestPath("core_scc_parent_cycle.tmp")
    defer discard catch File.delete(path)
    expect File.writeAllText(path, "keep me")

    var first: Scc.Entry
    first.id       = sccTestId("31f70d3c-9bca-45da-8778-31cb33af6342")
    first.kind     = .Directory
    first.parentId = sccTestId("a6e29ee0-9f62-4e9b-bb0c-63972f34bb33")

    var second: Scc.Entry
    second.id       = first.parentId
    second.kind     = .Directory
    second.parentId = first.id

    var writer: Scc.Writer
    writer.initialize(sccTestId("9bc2db82-bfb6-4b85-98b2-6090f870e3cf"))
    writer.manifest().entries.add(first)
    writer.manifest().entries.add(second)

    var errorOutcome: Swag.Error
    discard catch writer.saveAtomic(path) into errorOutcome
    Swag.require(errorOutcome.value() is Errors.InvalidFormatError)
    Swag.require((expect File.readAllText(path)) == "keep me")
}

// Gaps before aligned chunks read as zeros, including a final empty chunk at EOF.
#test
{
    let path = CoreTests.makeFilesystemTestPath("core_scc_aligned_empty_chunk.tmp")
    defer discard catch File.delete(path)

    const Payload          = "aligned payload"
    const PayloadAlignment = 64 * 1024_u32
    const EmptyAlignment   = 2 * PayloadAlignment
    const HeaderSizeOffset = 16_u64

    let kind      = sccTestId("1468fea9-14c3-462b-b0c0-6cc9152b2939")
    let container = sccTestId("84b377c1-ad23-45f2-8d55-94c9bef0e79a")
    let payload   = sccTestId("87362ad4-ffb2-4685-9d26-1148742532df")
    let empty     = sccTestId("013ade3d-9201-4f47-bc87-5f11dc36f17b")
    var writer: Scc.Writer
    writer.initialize(kind)
    writer.setIdentity(container, 1)
    discard expect writer.addChunk(Payload, {id: payload, alignment: PayloadAlignment})
    discard expect writer.addChunk("", {id: empty, alignment: EmptyAlignment})
    expect writer.saveAtomic(path)

    let bytes  = expect File.readAllBytes(path)
    let wire   = bytes.toSlice()
    var source = ByteSource.openMemory(wire)
    expect source.seek(HeaderSizeOffset)
    let headerSize    = expect source.readLittleEndian!{u64}()
    let headerEnd     = Scc.PrefixSize + headerSize
    let payloadOffset = cast(u64, PayloadAlignment)
    let payloadEnd    = payloadOffset + Payload.count
    let emptyOffset   = cast(u64, EmptyAlignment)
    Swag.require(headerEnd < payloadOffset and wire.count == emptyOffset)
    Swag.require(Slice.equals(wire[payloadOffset until payloadEnd], Payload))
    for value in wire[headerEnd until payloadOffset]
    {
        Swag.require(value == 0)
    }

    for value in wire[payloadEnd until emptyOffset]
    {
        Swag.require(value == 0)
    }

    var reader: Scc.Reader
    expect reader.initialize(path)
    let payloadInfo = unwrap reader.findChunk(payload)
    let emptyInfo   = unwrap reader.findChunk(empty)
    Swag.require(payloadInfo.offset == payloadOffset and payloadInfo.storedSize == Payload.count)
    Swag.require(emptyInfo.offset == emptyOffset and emptyInfo.storedSize == 0 and emptyInfo.decodedSize == 0)
    let decoded      = expect reader.readChunk(payload)
    let decodedEmpty = expect reader.readChunk(empty)
    Swag.require(Slice.equals(decoded.toSlice(), Payload) and decodedEmpty.isEmpty())
}

// Payload batches keep their exact bytes when an aligned gap ends a partial batch.
#test
{
    func fillPayload(payload: *Array!{u8}, index: u64)
    {
        payload.resize(1 + (index * 13 + index / 4) % 193)
        for ref value, offset in deref payload
        {
            deref value = cast(u8, (index * 29 + offset * 17 + (offset >> 3)) & 0xFF)
        }
    }

    const GapIndex       = 2 * 64 + 5_u64
    const EmptyIndex     = GapIndex + 3
    const GapAlignment   = 64 * 1024_u32
    const EmptyAlignment = 2 * GapAlignment
    let path = CoreTests.makeFilesystemTestPath("core_scc_payload_batches.tmp")
    defer discard catch File.delete(path)

    let identity = sccTestId("50d1c5e1-46a9-4d55-a143-3db7ef48cda8")
    var writer: Scc.Writer
    writer.initialize(sccTestId("f388c90e-c044-4a63-a5fc-bbe68b760c5d"))
    var ids:     Array!{Guid128}
    var payload: Array!{u8}
    for index in EmptyIndex
    {
        fillPayload(ref payload, index)
        let alignment = index == GapIndex ? GapAlignment : 1_u32
        ids.add(expect writer.addChunk(payload.toSlice(), {alignment: alignment}))
    }

    ids.add(expect writer.addChunk("", {alignment: EmptyAlignment}))
    for generation in [1_u64, 2]
    {
        if generation == 2
        {
            // The previous final hole now has another payload beyond it.
            fillPayload(ref payload, ids.count)
            ids.add(expect writer.addChunk(payload.toSlice(), {alignment: 1}))
        }

        writer.setIdentity(identity, generation)
        expect writer.saveAtomic(path)
        let bytes = expect File.readAllBytes(path)
        let wire  = bytes.toSlice()
        var reader: Scc.Reader
        expect reader.initialize(path)
        defer reader.close()
        Swag.require(reader.id() == identity and reader.generation() == generation)
        Swag.require(reader.chunks().count == ids.count)

        let first = unwrap reader.findChunk(ids[0])
        var end   = first.offset
        for id, index in ids
        {
            if index == GapIndex or index == EmptyIndex
            {
                let alignment = cast(u64, index == GapIndex ? GapAlignment : EmptyAlignment)
                let aligned   = (end + alignment - 1) & ~(alignment - 1)
                Swag.require(aligned > end and aligned <= wire.count)
                for byte in wire[end until aligned]
                {
                    Swag.require(byte == 0)
                }

                end = aligned
            }

            if index == EmptyIndex
            {
                payload.clear()
            }
            else
            {
                fillPayload(ref payload, index)
            }

            let info = unwrap reader.findChunk(id)
            let crc  = Hash.Crc32.compute(payload.toSlice())
            Swag.require(info.offset == end and
                         info.storedSize == payload.count and
                         info.decodedSize == payload.count)
            Swag.require(info.storedChecksum == crc and info.decodedChecksum == crc)
            let decoded = expect reader.readChunk(id)
            Swag.require(Slice.equals(decoded.toSlice(), payload.toSlice()))
            end += payload.count
        }

        Swag.require(wire.count == end)
    }
}

// A writer cannot replace an existing file with a header that its Reader rejects.
#test
{
    let path = CoreTests.makeFilesystemTestPath("core_scc_invalid_identity.tmp")
    defer discard catch File.delete(path)
    expect File.writeAllText(path, "keep me")

    var writer: Scc.Writer
    writer.initialize(sccTestId("6cfd74c7-00cb-428c-a6e6-bc817d8fdf8f"))
    discard expect writer.addChunk("payload", {})

    writer.setIdentity(Guid128{}, 1)
    var nullIdOutcome: Swag.Error
    discard catch writer.saveAtomic(path) into nullIdOutcome
    Swag.require(nullIdOutcome.value() is Errors.BadParameterError)
    Swag.require((expect File.readAllText(path)) == "keep me")

    writer.setIdentity(sccTestId("a4fe2ad0-71e9-4df8-aa9f-367c76d08d92"), 0)
    var zeroGenerationOutcome: Swag.Error
    discard catch writer.saveAtomic(path) into zeroGenerationOutcome
    Swag.require(zeroGenerationOutcome.value() is Errors.BadParameterError)
    Swag.require((expect File.readAllText(path)) == "keep me")
}

// A failed reopen preserves the original metadata and its readable payload.
#test
{
    let firstPath  = CoreTests.makeFilesystemTestPath("core_scc_reopen_first.tmp")
    let secondPath = CoreTests.makeFilesystemTestPath("core_scc_reopen_second.tmp")
    defer
    {
        discard catch File.delete(firstPath)
        discard catch File.delete(secondPath)
    }

    const FirstPayload  = "original bytes"
    const SecondPayload = "replacement bytes"
    let kind        = sccTestId("bd8a12ad-6a03-40dd-a7f5-e7d4be610a5b")
    let firstId     = sccTestId("bdeaf852-3cb6-4ea6-9aa4-d41cb81d5644")
    let secondId    = sccTestId("c750e40c-a10b-435b-a005-0b77ccdfe9f3")
    let firstChunk  = sccTestId("812044e1-491c-4c9f-b736-e8067f6d2199")
    let secondChunk = sccTestId("eae427f2-4c0c-4847-a44b-18b0cbe132d7")

    var writer: Scc.Writer
    writer.initialize(kind)
    writer.setIdentity(firstId, 3)
    writer.manifest().name = "Original document"
    discard expect writer.addChunk(FirstPayload, {id: firstChunk})
    expect writer.saveAtomic(firstPath)

    writer.initialize(kind)
    writer.setIdentity(secondId, 4)
    writer.manifest().name = "Replacement document"
    discard expect writer.addChunk(SecondPayload, {id: secondChunk})
    expect writer.saveAtomic(secondPath)

    var reader: Scc.Reader
    expect reader.initialize(firstPath)
    var outcome: Swag.Error
    catch reader.initialize(secondPath, {maxDecodedChunk: 1}) into outcome
    Swag.require(outcome.value() is Errors.OverflowError)
    Swag.require(reader.id() == firstId and reader.generation() == 3)
    Swag.require(reader.manifest().name == "Original document")
    Swag.require(reader.findChunk(firstChunk) != null and reader.findChunk(secondChunk) == null)
    let firstBytes = expect reader.readChunk(firstChunk)
    Swag.require(Slice.equals(firstBytes.toSlice(), FirstPayload))

    expect reader.initialize(secondPath)
    Swag.require(reader.id() == secondId and reader.generation() == 4)
    Swag.require(reader.manifest().name == "Replacement document" and reader.findChunk(firstChunk) == null)
    let secondBytes = expect reader.readChunk(secondChunk)
    Swag.require(Slice.equals(secondBytes.toSlice(), SecondPayload))
}

// Truncated prefixes/headers and a damaged header checksum fail without discarding the
// metadata and file handle from the reader's previous successful initialization.
#test
{
    let validPath = CoreTests.makeFilesystemTestPath("core_scc_failed_reopen_valid.tmp")
    let badPath   = CoreTests.makeFilesystemTestPath("core_scc_failed_reopen_bad.tmp")
    defer
    {
        discard catch File.delete(validPath)
        discard catch File.delete(badPath)
    }

    let identity = sccTestId("62c0d037-94bc-4f20-a953-6724385768ed")
    let chunkId  = sccTestId("c6a9dc2e-6cc3-4818-b817-901d9c6e8ac8")
    var writer: Scc.Writer
    writer.initialize(sccTestId("dcaaef11-612c-4537-8172-56d1fd96c772"))
    writer.setIdentity(identity, 7)
    writer.manifest().name = "Still available"
    discard expect writer.addChunk("reader remains usable", {id: chunkId})
    expect writer.saveAtomic(validPath)

    let original = expect File.readAllBytes(validPath)
    let wire     = original.toSlice()
    Swag.require(wire.count > Scc.PrefixSize)

    var prefix = ByteSource.openMemory(wire)
    expect prefix.seek(16)
    let headerSize = expect prefix.readLittleEndian!{u64}()
    Swag.require(headerSize > 0 and Scc.PrefixSize + headerSize <= wire.count)

    var reader: Scc.Reader
    expect reader.initialize(validPath)
    for damagedLength in [0_u64, Scc.PrefixSize - 1, Scc.PrefixSize + headerSize - 1]
    {
        expect File.writeAllBytes(badPath, wire[until damagedLength])
        var outcome: Swag.Error
        discard catch reader.initialize(badPath) into outcome
        Swag.require(outcome.value() is Errors.InvalidFormatError)
        Swag.require(reader.id() == identity and reader.generation() == 7)
        Swag.require(reader.manifest().name == "Still available")
        let payload = expect reader.readChunk(chunkId)
        Swag.require(Slice.equals(payload.toSlice(), "reader remains usable"))
    }

    var corrupt = original
    corrupt[24] = corrupt[24] ^ 1
    expect File.writeAllBytes(badPath, corrupt.toSlice())
    var checksumOutcome: Swag.Error
    discard catch reader.initialize(badPath) into checksumOutcome
    Swag.require(checksumOutcome.value() is Errors.InvalidFormatError)
    Swag.require(reader.id() == identity and reader.generation() == 7)
    let payload = expect reader.readChunk(chunkId)
    Swag.require(Slice.equals(payload.toSlice(), "reader remains usable"))
}

// Aligned chunks exercise the TagBin header's offset widths and the SCC version check.
#test
{
    func headerMajor(wire: [..] const u8)->u16
    {
        var source = ByteSource.openMemory(wire)
        expect source.seek(8)
        return expect source.readLittleEndian!{u16}()
    }

    const PayloadAlignment = 16_384_u32
    const Kind             = "1368fea9-14c3-462b-b0c0-6cc9152b2939"
    const ContainerId      = "84b377c1-ad23-45f2-8d55-94c9bef0e79a"

    let major = Scc.FormatMajor
    let path  = CoreTests.makeFilesystemTestPath(Format.toString("core_scc_major_%.tmp", major))
    defer discard catch File.delete(path)

    let kind      = sccTestId(Kind)
    let container = sccTestId(ContainerId)
    let chunkId   = sccTestId("87362ad4-ffb2-4685-9d26-1148742532df")
    var writer: Scc.Writer
    writer.initialize(kind)
    writer.setIdentity(container, 4)
    writer.manifest().name = Format.toString("SCC major %", major)

    var payload: Array!{u8}
    let size = 16_384_u64
    payload.resize(size)
    for ref byte, index in payload
    {
        deref byte = cast(u8, (index * 17 + (index >> 3)) & 0xFF)
    }

    discard expect writer.addChunk(payload.toSlice(), {id: chunkId, alignment: PayloadAlignment})
    expect writer.saveAtomic(path)

    var bytes = expect File.readAllBytes(path)
    let wire  = bytes.toSlice()
    Swag.require(headerMajor(wire) == major)
    var prefix = ByteSource.openMemory(wire)
    expect prefix.seek(16)
    let headerSize = expect prefix.readLittleEndian!{u64}()
    Swag.require(headerSize > 0 and Scc.PrefixSize + headerSize <= wire.count)
    Swag.require(Serialization.TagBin.hasSignature(wire[Scc.PrefixSize to]))

    var reader: Scc.Reader
    expect reader.initialize(path)
    Swag.require(reader.formatVersion() == major)
    Swag.require(reader.id() == container and reader.generation() == 4)
    Swag.require(reader.manifest().name == Format.toString("SCC major %", major))
    let info = unwrap reader.findChunk(chunkId)
    Swag.require(info.offset == PayloadAlignment and info.storedSize == size)
    let decoded = expect reader.readChunk(chunkId)
    Swag.require(Slice.equals(decoded.toSlice(), payload.toSlice()))

    reader.close()
    bytes[8] = 1
    discard expect File.writeAllBytes(path, bytes.toSlice())
    var obsolete: Swag.Error
    catch reader.initialize(path) into obsolete
    Swag.require(obsolete.value() is Errors.InvalidVersion)
}

// Payload and chunk-offset values crossing varint boundaries leave the fixed-point header layout
// stable and the encoded file readable.
#test
{
    const Alignment = 2_097_152_u32
    for size in [127_u64, 128, 16_383, 16_384]
    {
        let path = CoreTests.makeFilesystemTestPath(Format.toString("core_scc_v2_varint_%.tmp", size))
        defer discard catch File.delete(path)

        let chunkId = sccTestId("2decc54c-456e-4128-9d1c-88bc56682942")
        var writer: Scc.Writer
        writer.initialize(sccTestId("1468fea9-14c3-462b-b0c0-6cc9152b2939"))
        expect writer.setFormatVersion(Scc.FormatMajor)

        var payload: Array!{u8}
        payload.resize(size)
        for ref byte, index in payload
        {
            deref byte = cast(u8, (index * 31 + 5) & 0xFF)
        }

        discard expect writer.addChunk(payload.toSlice(), {id: chunkId, alignment: Alignment})
        expect writer.saveAtomic(path)

        var reader: Scc.Reader
        expect reader.initialize(path)
        let info = unwrap reader.findChunk(chunkId)
        Swag.require(info.offset == Alignment and info.storedSize == size)
        let decoded = expect reader.readChunk(chunkId)
        Swag.require(Slice.equals(decoded.toSlice(), payload.toSlice()))
    }
}

// Many offsets crowded around a u64-varint boundary force a cascade of header re-encodes.
#[Swag.TestTag("stress")]
#test
{
    const ChunkCount = 2_048_u64
    const Boundary   = 2_097_152_u64
    let path = CoreTests.makeFilesystemTestPath("core_scc_v2_offset_cascade.tmp")
    defer discard catch File.delete(path)

    var writer: Scc.Writer
    writer.initialize(sccTestId("5516fea9-14c3-462b-b0c0-6cc9152b2939"))
    writer.setIdentity(sccTestId("5e4d77d1-b3df-42c8-8841-f94204adfb57"), 1)
    writer.manifest().profileData.resize(1_795_800)
    for ChunkCount
    {
        discard expect writer.addChunk("x", {alignment: 1})
    }

    expect writer.saveAtomic(path)

    var reader: Scc.Reader
    expect reader.initialize(path)
    let chunks = reader.chunks()
    Swag.require(chunks.count == ChunkCount)
    Swag.require(chunks[0].offset >= Boundary)
    Swag.require(chunks[chunks.count - 1].offset > Boundary,
                 Format.toString("cascade last offset %", chunks[chunks.count - 1].offset))
    Swag.require(chunks[chunks.count - 1].offset >= Boundary)
    var previousEnd = 0_u64
    for ref chunk in chunks
    {
        Swag.require(chunk.offset >= previousEnd)
        previousEnd = chunk.offset + chunk.storedSize
    }

    let lastPayload = expect reader.readChunk(chunks[chunks.count - 1].id)
    Swag.require(Slice.equals(lastPayload.toSlice(), "x"))
}

// Writer limits mirror Reader defaults and can be tightened without large allocations.
#test
{
    const Kind        = "5516fea9-14c3-462b-b0c0-6cc9152b2939"
    const ContainerId = "5e4d77d1-b3df-42c8-8841-f94204adfb57"
    let baselinePath = CoreTests.makeFilesystemTestPath("core_scc_writer_limits_baseline.tmp")
    let exactPath    = CoreTests.makeFilesystemTestPath("core_scc_writer_limits_exact.tmp")
    let overPath     = CoreTests.makeFilesystemTestPath("core_scc_writer_limits_over.tmp")
    defer discard catch File.delete(baselinePath)
    defer discard catch File.delete(exactPath)
    defer discard catch File.delete(overPath)

    var baseline: Scc.Writer
    baseline.initialize(sccTestId(Kind))
    baseline.setIdentity(sccTestId(ContainerId), 1)
    expect baseline.saveAtomic(baselinePath)
    let baselineBytes = expect File.readAllBytes(baselinePath)
    let headerSize    = expect readSccHeaderSize(baselineBytes.toSlice())

    var exact: Scc.Writer
    exact.initialize(sccTestId(Kind), {maxHeaderSize: headerSize})
    exact.setIdentity(sccTestId(ContainerId), 1)
    expect exact.saveAtomic(exactPath)

    var over: Scc.Writer
    over.initialize(sccTestId(Kind), {maxHeaderSize: headerSize - 1})
    over.setIdentity(sccTestId(ContainerId), 1)
    var headerLimitError: Swag.Error
    discard catch over.saveAtomic(overPath) into headerLimitError
    Swag.require(headerLimitError.value() is Errors.OverflowError)

    let payloadId1 = sccTestId("10182736-4554-4f00-8a77-665544332211")
    let payloadId2 = sccTestId("20182736-4554-4f00-8a77-665544332211")
    var countLimited: Scc.Writer
    countLimited.initialize(sccTestId(Kind), {maxChunkCount: 1})
    discard expect countLimited.addChunk("one", {id: payloadId1})
    var countError: Swag.Error
    discard catch countLimited.addChunk("two", {id: payloadId2}) into countError
    Swag.require(countError.value() is Errors.OverflowError)

    var decodedLimited: Scc.Writer
    decodedLimited.initialize(sccTestId(Kind), {maxDecodedChunk: 4, maxStoredChunk: 8})
    discard expect decodedLimited.addChunk("1234", {id: payloadId1})
    var decodedError: Swag.Error
    discard catch decodedLimited.addChunk("12345", {id: payloadId2}) into decodedError
    Swag.require(decodedError.value() is Errors.OverflowError)

    var storedLimited: Scc.Writer
    storedLimited.initialize(sccTestId(Kind), {maxStoredChunk: 4, maxDecodedChunk: 8})
    discard expect storedLimited.addChunk("1234", {id: payloadId1})
    var storedError: Swag.Error
    discard catch storedLimited.addChunk("12345", {id: payloadId2}) into storedError
    Swag.require(storedError.value() is Errors.OverflowError)

    var compressed: Array!{u8}
    compressed.resize(256)
    var ratioLimited: Scc.Writer
    ratioLimited.initialize(sccTestId(Kind), {maxExpansionRatio: 1})
    var ratioError: Swag.Error
    discard catch ratioLimited.addChunk(compressed.toSlice(), {id: payloadId1, codecId: Scc.deflateCodecId()}) into ratioError
    Swag.require(ratioError.value() is Errors.OverflowError)
}

// Empty v2 containers roundtrip, and unknown root/nested fields survive read/edit/write.
#test
{
    let path = CoreTests.makeFilesystemTestPath("core_scc_v2_unknown_fields.tmp")
    defer discard catch File.delete(path)

    let kind        = sccTestId("5516fea9-14c3-462b-b0c0-6cc9152b2939")
    let containerId = sccTestId("5e4d77d1-b3df-42c8-8841-f94204adfb57")
    var writer: Scc.Writer
    writer.initialize(kind)
    expect writer.setFormatVersion(Scc.FormatMajor)
    writer.setIdentity(containerId, 9)
    writer.manifest().name = "Original"
    expect writer.saveAtomic(path)

    let original = expect File.readAllBytes(path)
    Swag.require(original.count == expect alignSccFileSize(Scc.PrefixSize + expect readSccHeaderSize(original.toSlice())))
    let originalHeaderSize = expect readSccHeaderSize(original.toSlice())
    var header = expect Serialization.TagBin.decode(original[Scc.PrefixSize until Scc.PrefixSize + originalHeaderSize])

    let manifestPointer = unwrap header.findField(5)
    var manifest        = deref manifestPointer
    expect manifest.addField(900, expect Serialization.Value.fromText("nested future field"))
    expect header.setField(5, #move manifest)
    expect header.addField(901, expect Serialization.Value.fromText("root future field"))

    // The declared size's varint may change the header length, so converge before emitting.
    var encoded: Array!{u8}
    var declaredSize = expect alignSccFileSize(Scc.PrefixSize + originalHeaderSize)
    var stable       = false
    for 16
    {
        encoded = expect Serialization.TagBin.encode(ref header)
        let nextSize = expect alignSccFileSize(Scc.PrefixSize + encoded.count)
        if nextSize == declaredSize
        {
            stable = true
            break
        }

        declaredSize = nextSize
        expect header.setField(4, Serialization.Value.fromU64(declaredSize))
    }

    Swag.require(stable)

    var fixture: Array!{u8}
    fixture.add("SWAGSCC\0")
    var prefix = ByteStream.openWrite(ref fixture)
    prefix.setPosition(fixture.count)
    prefix.writeLittleEndian(Scc.FormatMajor)
    prefix.writeLittleEndian(Scc.FormatMinor)
    prefix.writeLittleEndian(0_u32)
    prefix.writeLittleEndian(encoded.count)
    prefix.writeLittleEndian(Hash.Crc32.compute(encoded.toSlice()))
    prefix.writeLittleEndian(0_u32)
    prefix.writeBytes(encoded.toSlice())
    fixture.resize(declaredSize)
    expect File.writeAllBytes(path, fixture.toSlice())

    var reader: Scc.Reader
    expect reader.initialize(path)
    Swag.require((reader.chunks()).count == 0)
    Swag.require(reader.manifest().name == "Original")

    var edited: Scc.Writer
    edited.initialize(kind)
    edited.copyHeaderFrom(ref reader)
    edited.manifest().name = "Edited"
    reader.close()
    expect edited.saveAtomic(path)

    let rewritten            = expect File.readAllBytes(path)
    let rewrittenHeaderSize  = expect readSccHeaderSize(rewritten.toSlice())
    let rewrittenHeader      = expect Serialization.TagBin.decode(rewritten[Scc.PrefixSize until Scc.PrefixSize + rewrittenHeaderSize])
    let rewrittenRootUnknown = unwrap rewrittenHeader.findField(901)
    Swag.require((expect rewrittenRootUnknown.asText()) == "root future field")
    let rewrittenManifest      = unwrap rewrittenHeader.findField(5)
    let rewrittenNestedUnknown = unwrap rewrittenManifest.findField(900)
    Swag.require((expect rewrittenNestedUnknown.asText()) == "nested future field")
    var finalReader: Scc.Reader
    expect finalReader.initialize(path)
    Swag.require(finalReader.manifest().name == "Edited")
    Swag.require((finalReader.chunks()).count == 0)
}

// Every SCC TagBin record, including the root and manifest, rejects a future schema version.
#test
{
    let path = CoreTests.makeFilesystemTestPath("core_scc_v2_future_schema.tmp")
    defer discard catch File.delete(path)

    const HeaderTypeId   = "1f1b3f84-608d-4c64-94cf-8095b9df0001"
    const ManifestTypeId = "1f1b3f84-608d-4c64-94cf-8095b9df0002"
    var writer: Scc.Writer
    writer.initialize(sccTestId("5516fea9-14c3-462b-b0c0-6cc9152b2939"))
    writer.setIdentity(sccTestId("5e4d77d1-b3df-42c8-8841-f94204adfb57"), 1)
    expect writer.saveAtomic(path)
    let baseline           = expect File.readAllBytes(path)
    let baselineHeaderSize = expect readSccHeaderSize(baseline.toSlice())
    let baselineHeader     = expect Serialization.TagBin.decode(baseline[Scc.PrefixSize until Scc.PrefixSize + baselineHeaderSize])

    let rootId     = sccTestId(HeaderTypeId)
    var futureRoot = expect sccTestRecordAtVersion(ref baselineHeader, rootId, 2)
    expect sccTestWriteV2Header(path, ref futureRoot)
    var rootReader: Scc.Reader
    var rootError:  Swag.Error
    discard catch rootReader.initialize(path) into rootError
    Swag.require(rootError.value() is Errors.InvalidVersion)

    let manifestPointer = unwrap baselineHeader.findField(5)
    var futureManifest  = expect sccTestRecordAtVersion(manifestPointer, sccTestId(ManifestTypeId), 2)
    var currentRoot     = expect sccTestRecordAtVersion(ref baselineHeader, rootId, 1)
    Swag.require(expect currentRoot.removeField(5))
    sccTestPrepareEmptyValue(ref futureManifest)
    expect currentRoot.reserveRecordFields(currentRoot.count() + 1)
    expect currentRoot.addFieldMove(5, #move futureManifest)
    expect sccTestWriteV2Header(path, ref currentRoot)
    var manifestReader: Scc.Reader
    var manifestError:  Swag.Error
    discard catch manifestReader.initialize(path) into manifestError
    Swag.require(manifestError.value() is Errors.InvalidVersion)
}

// V2 rejects both a damaged SCC envelope checksum and malformed TagBin header bytes.
#test
{
    let path    = CoreTests.makeFilesystemTestPath("core_scc_v2_corruption.tmp")
    let crcPath = CoreTests.makeFilesystemTestPath("core_scc_v2_corruption_crc.tmp")
    defer discard catch File.delete(path)
    defer discard catch File.delete(crcPath)

    var writer: Scc.Writer
    writer.initialize(sccTestId("5516fea9-14c3-462b-b0c0-6cc9152b2939"))
    expect writer.setFormatVersion(Scc.FormatMajor)
    writer.setIdentity(sccTestId("5e4d77d1-b3df-42c8-8841-f94204adfb57"), 1)
    expect writer.saveAtomic(path)

    let original        = expect File.readAllBytes(path)
    let headerSize      = expect readSccHeaderSize(original.toSlice())
    var corruptChecksum = original
    corruptChecksum[24] = corruptChecksum[24] ^ 1
    expect File.writeAllBytes(crcPath, corruptChecksum.toSlice())
    var reader:        Scc.Reader
    var checksumError: Swag.Error
    discard catch reader.initialize(crcPath) into checksumError
    Swag.require(checksumError.value() is Errors.InvalidFormatError)

    var corruptHeader = original
    corruptHeader[Scc.PrefixSize] = corruptHeader[Scc.PrefixSize] ^ 1
    let updatedHeaderChecksum = Hash.Crc32.compute(corruptHeader[Scc.PrefixSize until Scc.PrefixSize + headerSize])
    var prefix = ByteStream.openWrite(ref corruptHeader)
    prefix.setPosition(24)
    prefix.writeLittleEndian(updatedHeaderChecksum)
    expect File.writeAllBytes(path, corruptHeader.toSlice())
    var tagBinError: Swag.Error
    discard catch reader.initialize(path) into tagBinError
    Swag.require(tagBinError.value() is Errors.SerializationError)
}
