#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

func createFileStoreReference(root: string, name: string, target: Guid128)->Guid128 fail
{
    var info: FileStore.UserInfo
    info.name = name
    var writer: FileStore.Writer
    writer.initialize(#move info)

    var payload: Array!{u8}
    payload.add(cast([..] const u8, target.bytes))
    var options: Scc.ChunkOptions
    options.flags = .Mutable
    let chunkId = try writer.addChunk(payload.toSlice(), options)
    try writer.addReference(FileStore.Reference{targetId: target, chunkId: chunkId, byteOffset: 0},
                            payload.toSlice())
    return try writer.save(root)
}

func createSelfReferencingFile(root: string, name: string)->Guid128 fail
{
    var info: FileStore.UserInfo
    info.name = name
    var writer: FileStore.Writer
    writer.initialize(#move info)
    let id = writer.id()
    var payload: Array!{u8}
    payload.add(cast([..] const u8, id.bytes))
    var options: Scc.ChunkOptions
    options.flags = .Mutable
    let chunkId = try writer.addChunk(payload.toSlice(), options)
    try writer.addReference(FileStore.Reference{targetId: id, chunkId: chunkId, byteOffset: 0},
                            payload.toSlice())
    return try writer.save(root)
}

// Reference patches update both payload bytes and the catalogue's forward and reverse indexes.
#test
{
    let root = CoreTests.makeFilesystemTestPath("core_file_store_references")
    defer discard catch Directory.delete(root, recurse: true)
    var catalog      = expect FileStore.Catalog.open(root)
    let firstTarget  = expect catalog.createFile("first-target", Guid128{})
    let secondTarget = expect catalog.createFile("second-target", Guid128{})
    let leaf         = expect catalog.createFile("leaf", Guid128{})
    let branch       = expect createFileStoreReference(root, "branch", leaf)
    let source       = expect createFileStoreReference(root, "source", firstTarget)
    expect catalog.refreshItem(branch)
    expect catalog.refreshItem(source)

    Swag.require(catalog.outgoingReferences(source).contains(firstTarget))
    Swag.require(catalog.incomingReferences(firstTarget).contains(source))
    Swag.require(expect catalog.dependencies(source).contains(firstTarget))
    Swag.require(expect catalog.dependencies(source).count == 1)
    Swag.require(expect catalog.dependents(leaf).contains(branch))

    let sourcePath = expect FileStore.itemPath(root, source)
    expect FileStore.patchReference(sourcePath.toString(), 0, secondTarget)
    expect catalog.refreshItem(source)
    Swag.require(catalog.incomingReferences(firstTarget).isEmpty())
    Swag.require(catalog.incomingReferences(secondTarget).contains(source))

    var reader: FileStore.Reader
    expect reader.initialize(sourcePath.toString())
    Swag.require(reader.references().count == 1)
    var referenceChunkId: Guid128
    for chunk in reader.chunks()
    {
        if chunk.flags.has(.Mutable) and chunk.decodedSize > 16
        {
            referenceChunkId = chunk.id
        }
    }

    var patchedBytes: [16] u8
    Swag.require(expect reader.readChunkRange(reader.references()[0].chunkId,
                                              reader.references()[0].byteOffset,
                                              patchedBytes) == patchedBytes.count)
    Swag.require(patchedBytes == secondTarget.bytes)
    let payloadChunkId = reader.references()[0].chunkId
    reader.close()

    let tornSlotByte: [1] u8 = [secondTarget.bytes[0] ^ 0xFF]
    const NewSlotTargetOffset = 20 + 64 + 16
    expect Scc.patchMutableChunk(sourcePath.toString(), referenceChunkId, NewSlotTargetOffset, tornSlotByte)
    expect catalog.refreshItem(source)
    expect reader.initialize(sourcePath.toString())
    Swag.require(reader.references()[0].targetId == secondTarget)
    reader.close()

    var failure: Swag.Error
    discard catch catalog.delete(secondTarget) into failure
    Swag.require(failure.value() is Errors.BadParameterError)
    expect catalog.delete(secondTarget, force: true)
    Swag.require(catalog.missingTargets().contains(secondTarget))
    expect FileStore.removeReference(sourcePath.toString(), 0)
    expect catalog.refreshItem(source)
    Swag.require(catalog.incomingReferences(secondTarget).isEmpty())
    Swag.require(catalog.missingTargets().isEmpty())
    expect reader.initialize(sourcePath.toString())
    Swag.require(reader.references().count == 0)
    var clearedBytes: [16] u8
    Swag.require(expect reader.readChunkRange(payloadChunkId, 0, clearedBytes) == clearedBytes.count)
    for byte in clearedBytes
    {
        Swag.require(byte == 0)
    }
}

// Graph walks are cycle-safe, unique, and work in both directions across a chain.
#test
{
    let root = CoreTests.makeFilesystemTestPath("core_file_store_graph")
    defer discard catch Directory.delete(root, recurse: true)
    var catalog       = expect FileStore.Catalog.open(root)
    let end           = expect catalog.createFile("end", Guid128{})
    let middle        = expect createFileStoreReference(root, "middle", end)
    let start         = expect createFileStoreReference(root, "start", middle)
    let other         = expect createFileStoreReference(root, "other", end)
    let selfReference = expect createSelfReferencingFile(root, "self")
    expect catalog.refreshItem(other)
    expect catalog.refreshItem(middle)
    expect catalog.refreshItem(start)
    expect catalog.refreshItem(selfReference)

    let dependencies = expect catalog.dependencies(start)
    Swag.require(dependencies.count == 2)
    Swag.require(dependencies.contains(middle) and dependencies.contains(end))
    let dependents = expect catalog.dependents(end)
    Swag.require(dependents.count == 3)
    Swag.require(dependents.contains(middle) and dependents.contains(start) and dependents.contains(other))
    expect catalog.delete(other)
    let remaining = catalog.incomingReferences(end)
    Swag.require(remaining.count == 1 and remaining[0] == middle)
    Swag.require(expect catalog.dependencies(selfReference).isEmpty())
    Swag.require(expect catalog.dependents(selfReference).isEmpty())
}

// An interrupted first write to an unused slot leaves it available for retry.
#test
{
    const ReferenceHeaderSize   = 20_u64
    const ReferenceSlotPairSize = 128_u64
    let root = CoreTests.makeFilesystemTestPath("core_file_store_reference_first_write")
    defer discard catch Directory.delete(root, recurse: true)

    let first  = Guid128.random()
    let second = Guid128.random()
    var payload: Array!{u8}
    payload.add(cast([..] const u8, first.bytes))
    payload.add(cast([..] const u8, second.bytes))
    var writer: FileStore.Writer
    writer.initialize(FileStore.UserInfo{name: "Two references"})
    let payloadId = expect writer.addChunk(payload.toSlice(), {flags: .Mutable})
    expect writer.addReference({targetId: first, chunkId: payloadId}, payload.toSlice())
    let id   = expect writer.save(root)
    let path = expect FileStore.itemPath(root, id)

    var reader: FileStore.Reader
    expect reader.initialize(path)
    var slotChunk: Guid128
    for chunk in reader.chunks() where chunk.flags.has(.Mutable) and chunk.id != payloadId
    {
        slotChunk = chunk.id
    }

    reader.close()

    expect Scc.patchMutableChunk(path, slotChunk, ReferenceHeaderSize + ReferenceSlotPairSize, [1_u8])
    expect reader.initialize(path)
    Swag.require(reader.references().count == 1 and reader.references()[0].targetId == first)
    reader.close()

    expect FileStore.addReference(path, {targetId: second, chunkId: payloadId, byteOffset: 16})
    expect reader.initialize(path)
    Swag.require(reader.references().count == 2 and reader.references()[1].targetId == second)
}
