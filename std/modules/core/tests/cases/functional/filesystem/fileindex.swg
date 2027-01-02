#global #[Swag.StrictSafety]

// Verifies indexing, path reconstruction, and bounded name search.
#global private

using Swag

#static if WINDOWS
{
    #test
    {
        // A V2 packet containing a rename followed by a deletion of a different reference.
        var buffer: [136] u8
        let recordLength = 64_u32
        let majorVersion = 2_u16
        let renamed      = 21_u64
        let deleted      = 22_u64
        let parent       = 20_u64
        let renameNew    = 0x00002000_u32
        let fileDelete   = 0x00000200_u32
        let nameLength   = 2_u16
        let nameOffset   = 60_u16
        let name         = cast(u16, 'x')
        Slice.storeAt(buffer, 8, recordLength)
        Slice.storeAt(buffer, 12, majorVersion)
        Slice.storeAt(buffer, 16, renamed)
        Slice.storeAt(buffer, 24, parent)
        Slice.storeAt(buffer, 48, renameNew)
        Slice.storeAt(buffer, 64, nameLength)
        Slice.storeAt(buffer, 66, nameOffset)
        Slice.storeAt(buffer, 68, name)
        Slice.storeAt(buffer, 72, recordLength)
        Slice.storeAt(buffer, 76, majorVersion)
        Slice.storeAt(buffer, 80, deleted)
        Slice.storeAt(buffer, 112, fileDelete)
        Slice.storeAt(buffer, 128, nameLength)
        Slice.storeAt(buffer, 130, nameOffset)
        Slice.storeAt(buffer, 132, name)

        var changes: FileIndex.VolumeChanges
        Swag.require(FileIndex.appendNameChanges(buffer, ref changes))
        let update = changes.updated.tryFind(renamed)
        Swag.require(update and update.value.parent == parent and update.value.name == "x")
        Swag.require(changes.deleted.contains(deleted))
        Swag.require(not FileIndex.appendNameChanges(buffer[until 135], ref changes))

        var journal: Array!{FileIndex.JournalChange}
        Swag.require(FileIndex.appendJournalChanges(buffer, ref journal))
        Swag.require(journal.count == 2 and journal[0].namespaceChanged and journal[1].namespaceChanged)
        Swag.require(journal[0].parentIdentity == parent and journal[0].name == "x")
        Swag.require(journal[1].identity == deleted and not journal[1].linksChanged)
        let content = 0x00000001_u32
        Slice.storeAt(buffer, 48, content)
        journal.clear()
        Swag.require(FileIndex.appendJournalChanges(buffer, ref journal))
        Swag.require(not journal[0].namespaceChanged and journal[0].identity == renamed)
        Swag.require(not FileIndex.appendJournalChanges(buffer[until 135], ref journal))

        Slice.storeAt(buffer, 64, 0_u32)
        Slice.storeAt(buffer, 128, 0_u32)
        journal.clear()
        Swag.require(not FileIndex.appendJournalChanges(buffer, ref journal))
        Swag.require(FileIndex.appendJournalChanges(buffer, ref journal, allowUnnamed: true))
        Swag.require(journal.count == 2 and journal[0].name.isEmpty() and journal[0].parentIdentity == parent)
        Swag.require(journal[1].identity == deleted and journal[1].previousName)
    }
}

#test
{
    let root = CoreTests.makeFilesystemTestPath("core_fileindex_partial")
    defer discard catch Directory.delete(root, recurse: true)
    let nested = Path.combine(root, "nested")
    expect Directory.create(nested, recurse: true)
    expect File.writeAllText(Path.combine(root, "before.txt"), "already read")
    expect File.writeAllText(Path.combine(nested, "after.txt"), "still pending")
    let checkpoint = Path.combine(Env.sandboxRoot(), "fileindex-partial.checkpoint")
    defer discard catch File.delete(checkpoint)

    var started: FileIndex.Index
    expect started.begin(root, allocations: true)
    Swag.require(started.advanceBatch() and started.scanning() and started.count() == 3)
    expect started.saveProgress(checkpoint)

    var restored: FileIndex.Index
    expect restored.load(checkpoint)
    Swag.require(restored.scanning() and restored.count() == 3 and restored.includesAllocations())
    let skipPreviouslyRead = func|original = root.toString()|(directory: string)->bool
    {
        Swag.require(not Path.equals(directory, original))
        return true
    }

    while restored.advanceBatch(skipPreviouslyRead) {}
    var found: Array!{u32}
    Swag.require(restored.count() == 4 and restored.search("after.txt", ref found) == 1)
}

#test
{
    var names: Array!{FileIndex.VolumeName}
    names.add({id: 20, parent: 5, name: "before"})
    names.add({id: 21, parent: 20, name: "child"})
    names.add({id: 22, parent: 5, name: "deleted"})
    var changes: FileIndex.VolumeChanges
    changes.set({id: 20, parent: 5, name: "between"})
    changes.set({id: 20, parent: 5, name: "after"})
    changes.remove(22)
    changes.set({id: 23, parent: 20, name: "new"})
    changes.set({id: 24, parent: 5, name: "temporary"})
    changes.remove(24)
    Swag.require(changes.apply(ref names, null))
    Swag.require(names.count == 3)
    Swag.require(names[0].id == 20 and names[0].name == "after")
    Swag.require(names[1].id == 21 and names[1].parent == 20 and names[1].name == "child")
    Swag.require(names[2].id == 23 and names[2].parent == 20 and names[2].name == "new")
}

#test
{
    let root = CoreTests.makeFilesystemTestPath("core_fileindex_orphan")
    defer discard catch Directory.delete(root, recurse: true)
    expect Directory.create(root, recurse: true)

    var records: Array!{FileIndex.VolumeName}
    records.add({id: 20, parent: 5, name: "indexed.txt"})
    records.add({id: 21, parent: 42, name: "orphan-a.txt"})
    records.add({id: 22, parent: 42, name: "orphan-b.txt"})

    var index: FileIndex.Index
    Swag.require(index.buildVolumeNames(root, ref records, {}))
    Swag.require(index.usesVolumeMetadata() and index.count() == 2 and index.failures() == 1)
    var hits: Array!{u32}
    Swag.require(index.search(".txt", ref hits) == 1)
    Swag.require(Path.equals(index.path(hits[0]), Path.combine(root, "indexed.txt")))
}

#test
{
    let root = CoreTests.makeFilesystemTestPath("core_fileindex")
    let sub  = Path.combine(root, "sub")
    defer discard catch Directory.delete(root, recurse: true)
    expect Directory.create(sub, recurse: true)
    let data: [3] u8 = [1, 2, 3]
    discard expect File.writeAllBytes(Path.combine(sub, "Example.txt"), data)
    discard expect File.writeAllBytes(Path.combine(root, "other.txt"), data)

    var index: FileIndex.Index
    expect index.begin(root)
    Swag.require(not index.tryVolumeNames(root))
    while index.advance() {}

    Swag.require(index.count() == 4)
    Swag.require(index.failures() == 0)
    Swag.require(not index.includesAllocations())
    Swag.require(index.readAllocations())
    Swag.require(index.includesAllocations())
    var results: Array!{u32}
    Swag.require(index.search("EXAMPLE", ref results, 1) == 1)
    Swag.require(results.count == 1)
    Swag.require(index.name(results[0]) == "Example.txt")
    Swag.require(Path.equals(index.path(results[0]), Path.combine(sub, "Example.txt")))
    Swag.require(index.entry(results[0]).size == 3)
    Swag.require(index.entry(results[0]).allocationKnown)
    Swag.require(index.search(".txt", ref results, 1) == 2)
    Swag.require(results.count == 1)
    Swag.require(index.search("absent", ref results) == 0)
    Swag.require(results.isEmpty())

    var parallelIndex: FileIndex.Index
    expect parallelIndex.begin(root, allocations: true)
    while parallelIndex.advanceBatch() {}
    Swag.require(parallelIndex.count() == index.count() and parallelIndex.failures() == 0)
    Swag.require(parallelIndex.search(".txt", ref results) == 2)
    Swag.require(parallelIndex.includesAllocations() and parallelIndex.entry(results[0]).allocationKnown)

    #static if WINDOWS
    {
        var metadata: FileIndex.Index
        Swag.require(metadata.hydrateVolumeNames(ref parallelIndex, {}))
        Swag.require(metadata.usesVolumeMetadata() and metadata.count() == 4 and metadata.failures() == 0)
        Swag.require(metadata.search("example", ref results) == 1)
        Swag.require(Path.equals(metadata.path(results[0]), Path.combine(sub, "Example.txt")))
        Swag.require(metadata.entry(results[0]).size == 3 and metadata.entry(results[0]).allocationKnown)
    }

    let snapshot = Path.combine(root, "index.snapshot")
    expect index.save(snapshot)
    var restored: FileIndex.Index
    expect restored.load(snapshot)
    Swag.require(restored.count() == index.count())
    Swag.require(restored.search("example", ref results) == 1)
    Swag.require(Path.equals(restored.path(results[0]), Path.combine(sub, "Example.txt")))
    Swag.require(not restored.scanning())

    var stops: u32
    let stopDuringSnapshot = func|ref stops|()->bool
    {
        stops += 1
        return stops < 4
    }

    var other: FileIndex.Index
    expect other.begin(sub)
    while other.advance() {}
    requireError(try other.save(snapshot, stopDuringSnapshot))
    Swag.require(stops == 4)
    expect restored.load(snapshot)
    Swag.require(restored.count() == index.count())

    stops = 0
    requireError(try other.load(snapshot, stopDuringSnapshot))
    Swag.require(stops == 4 and other.count() == 2)

    let volume = FileIndex.volumeLocation(root)
    if not volume.identity.isEmpty()
    {
        let nestedVolume = FileIndex.volumeLocation(sub)
        Swag.require(volume.identity == nestedVolume.identity and Path.equals(volume.root, nestedVolume.root))
    }

    let damaged = Path.combine(root, "damaged.snapshot")
    discard expect File.writeAllBytes(damaged, data)
    requireError(try restored.load(damaged))
    Swag.require(restored.count() == index.count())
}

#test
{
    let root = CoreTests.makeFilesystemTestPath("core_fileindex_resume")
    defer discard catch Directory.delete(root, recurse: true)
    expect Directory.create(root, recurse: true)
    let path = Path.combine(root, "checkpoint")
    let first:    [8] u8 = [8, 7, 6, 5, 4, 3, 2, 1]
    let second:   [8] u8 = [1, 2, 3, 4, 5, 6, 7, 8]
    var progress: FileIndex.VolumeProgress
    expect progress.open(path, {123, 80}, 0)
    expect progress.append(first)
    expect progress.append(second)
    let completeSize    = expect progress.stream.size()
    let partial: [2] u8 = [8, 0]
    expect progress.stream.writeAll(partial)
    progress.stream.close()

    expect progress.open(path, {123, 100}, 70)
    Swag.require(progress.stamp.id == 123 and progress.stamp.next == 80)
    var buffer: [8] u8
    Swag.require((expect progress.read(buffer)) == 8 and buffer[0] == 8 and buffer[7] == 1)
    Swag.require((expect progress.read(buffer)) == 8 and buffer[0] == 1 and buffer[7] == 8)
    Swag.require((expect progress.read(buffer)) == 0)
    Swag.require((expect progress.stream.size()) == completeSize)
    expect progress.append(first)
    progress.stream.close()

    expect progress.open(path, {123, 100}, 70)
    Swag.require((expect progress.read(buffer)) == 8)
    Swag.require((expect progress.read(buffer)) == 8)
    Swag.require((expect progress.read(buffer)) == 8 and buffer[0] == 8)
    progress.stream.close()

    expect progress.open(path, {123, 110}, 90)
    Swag.require(progress.stamp.next == 110 and (expect progress.read(buffer)) == 0)
    expect progress.append(first)
    progress.stream.close()

    expect progress.open(path, {124, 120}, 90)
    Swag.require(progress.stamp.id == 124 and progress.stamp.next == 120)
    Swag.require((expect progress.read(buffer)) == 0)
}

// Names are found whatever their letter case, outside Latin letters too, before and after a reload.
#test
{
    let root = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("core_index_folding_%", Guid64.random()))
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    for file in ["Červen.txt", "МОСКВА.txt", "ΣΟΦΙΑ.txt", "Été.txt"]
    {
        expect File.writeAllText(Path.combine(root, file), "x")
    }

    func check(index: *const FileIndex.Index)
    {
        var ids: Array!{u32}
        for query in ["červen", "ČERVEN", "москва", "σοφια", "été", "ÉTÉ"]
        {
            let count = index.search(query, ref ids)
            Swag.require(count == 1, query)
        }
    }

    var index: FileIndex.Index
    expect index.begin(root)
    while index.advance() {}
    check(ref index)

    let snapshot = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("core_index_folding_%.index", Guid64.random()))
    expect index.save(snapshot)
    defer discard catch File.delete(snapshot)
    var reloaded: FileIndex.Index
    let bytes = expect File.readAllBytes(snapshot)
    expect reloaded.loadSnapshot(bytes.toSlice())
    check(ref reloaded)
}
