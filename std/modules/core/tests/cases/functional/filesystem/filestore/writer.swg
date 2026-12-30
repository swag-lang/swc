#global #[Swag.StrictSafety]
#global private

using Swag

// Saving again preserves payload IDs and writes only the current reference metadata.
#test
{
    let root = CoreTests.makeFilesystemTestPath("core_file_store_save_again")
    defer discard catch Directory.delete(root, recurse: true)
    var writer: FileStore.Writer
    writer.initialize(FileStore.UserInfo{name: "Repeat save"})

    let text = cast([..] const u8, "payload")
    let originalChunk = expect writer.addChunk(text, {})
    let id   = expect writer.save(root)

    let target      = Guid128.random()
    let targetBytes = cast([..] const u8, target.bytes)
    let addedChunk  = expect writer.addChunk(targetBytes, {flags: .Mutable})
    expect writer.addReference({targetId: target, chunkId: addedChunk}, targetBytes)
    Swag.require(expect writer.save(root) == id)

    var reader: FileStore.Reader
    expect reader.initialize(expect FileStore.itemPath(root, id))
    Swag.require(reader.generation() == 2 and reader.chunks().count == 4)
    Swag.require(reader.references().count == 1 and reader.references()[0].targetId == target)
    let saved = expect reader.readChunk(originalChunk)
    Swag.require(Slice.equals(saved.toSlice(), text))
}

// Saving and reopening a batch releases the temporary TagBin records and payloads.
#test
{
    let root = CoreTests.makeFilesystemTestPath("core_file_store_writer_allocations")
    defer discard catch Directory.delete(root, recurse: true)
    var allocator: Swag.Allocator
    allocator.setup()
    allocator.configure(false, false, false, false, false)
    defer allocator.releaseAll()
    var backing: Swag.IAllocator
    #[Swag.Trusted("The allocator is a local of this test: its release runs after what it gave is dropped")]
    {
        backing = ref allocator
    }

    Memory.withAllocator(backing)
    {
        for index in 12
        {
            var info: FileStore.UserInfo
            info.name = Format.toString("Asset %", index)
            info.tags.add(String.from("source"))
            var writer: FileStore.Writer
            writer.initialize(#move info)
            discard expect writer.addChunk([42_u8, 11], {})
            let id = expect writer.save(root)

            let path = expect FileStore.itemPath(root, id)
            var reader: FileStore.Reader
            expect reader.initialize(path)
            Swag.require(reader.userInfo().tags.count == 1)
        }
    }

    Swag.require(allocator.stats().countAlloc == 0)
}
