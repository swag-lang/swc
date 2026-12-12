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
    var catalog = expect FileStore.Catalog.open(root)
    let firstTarget = expect catalog.createFile("first-target", Guid128{})
    let secondTarget = expect catalog.createFile("second-target", Guid128{})
    let leaf = expect catalog.createFile("leaf", Guid128{})
    let branch = expect createFileStoreReference(root, "branch", leaf)
    let source = expect createFileStoreReference(root, "source", firstTarget)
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

    var tornSlotByte: [1] u8 = [0xff]
    expect Scc.patchMutableChunk(sourcePath.toString(), referenceChunkId, 36, tornSlotByte)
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
    var catalog = expect FileStore.Catalog.open(root)
    let end = expect catalog.createFile("end", Guid128{})
    let middle = expect createFileStoreReference(root, "middle", end)
    let start = expect createFileStoreReference(root, "start", middle)
    let selfReference = expect createSelfReferencingFile(root, "self")
    expect catalog.refreshItem(middle)
    expect catalog.refreshItem(start)
    expect catalog.refreshItem(selfReference)

    let dependencies = expect catalog.dependencies(start)
    Swag.require(dependencies.count == 2)
    Swag.require(dependencies.contains(middle) and dependencies.contains(end))
    let dependents = expect catalog.dependents(end)
    Swag.require(dependents.count == 2)
    Swag.require(dependents.contains(middle) and dependents.contains(start))
    Swag.require(expect catalog.dependencies(selfReference).isEmpty())
    Swag.require(expect catalog.dependents(selfReference).isEmpty())
}
