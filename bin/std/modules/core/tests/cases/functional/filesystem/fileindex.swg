// Verifies indexing, path reconstruction, and bounded name search.
#global private

using Swag

#test
{
    let root = CoreTests.makeFilesystemTestPath("core_fileindex")
    let sub = Path.combine(root, "sub")
    defer discard catch Directory.delete(root, recurse: true)
    expect Directory.create(sub, recurse: true)
    let data: [3] u8 = [1, 2, 3]
    discard expect File.writeAllBytes(Path.combine(sub, "Example.txt"), data)
    discard expect File.writeAllBytes(Path.combine(root, "other.txt"), data)

    var index: FileIndex.Index
    expect index.begin(root)
    Swag.require(not index.tryVolumeNames(root))
    while index.advance()
    {
    }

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
    while parallelIndex.advanceBatch()
    {
    }
    Swag.require(parallelIndex.count() == index.count() and parallelIndex.failures() == 0)
    Swag.require(parallelIndex.search(".txt", ref results) == 2)
    Swag.require(parallelIndex.includesAllocations() and parallelIndex.entry(results[0]).allocationKnown)

    let snapshot = Path.combine(root, "index.snapshot")
    expect index.save(snapshot)
    var restored: FileIndex.Index
    expect restored.load(snapshot)
    Swag.require(restored.count() == index.count())
    Swag.require(restored.search("example", ref results) == 1)
    Swag.require(Path.equals(restored.path(results[0]), Path.combine(sub, "Example.txt")))
    Swag.require(not restored.scanning())
    let damaged = Path.combine(root, "damaged.snapshot")
    discard expect File.writeAllBytes(damaged, data)
    var error: Swag.Error
    catch restored.load(damaged) into error
    Swag.require(not error.isEmpty() and restored.count() == index.count())
}
