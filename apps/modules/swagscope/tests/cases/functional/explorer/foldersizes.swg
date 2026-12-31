#global #[Swag.StrictSafety]
#global private

using Core, Gui, Swag

#test
{
    let root  = Testing.tempFilePath("scope-folder-sizes-", "")
    let first = Path.combine(root, "first")
    let child = Path.combine(first, "nested")
    let empty = Path.combine(root, "empty")
    expect Directory.create(child, recurse: true)
    expect Directory.create(empty)
    defer discard catch Directory.delete(root, recurse: true)
    expect File.writeAllText(Path.combine(first, "one.txt"), "hello")
    expect File.writeAllText(Path.combine(child, "two.txt"), "world")

    var index: FileIndex.Index
    expect index.begin(root)
    Swag.require(index.advance())
    let cache = expect FileIndexCache.folderSearchPath(root)
    if cache.count
    {
        defer discard catch File.delete(cache)
        expect FileIndexCache.saveFolderSearch(ref index, cache, func()->bool => true)
        var saved: FileIndex.Index
        Swag.require(FileIndexCache.loadForSearch(ref saved, root, preferNames: true))
        Swag.require(saved.scanning() and saved.count() == index.count())
    }

    var entries: Array!{ExplorerEntry}
    entries.add({directory: true, name: "first"})
    entries.add({directory: true, name: "empty"})
    let incomplete = ExplorerFolderSizes.build(ref index, func()->bool => true)
    Swag.require(not incomplete.apply(root, entries.toSlice()))

    while index.advance() {}
    let complete = ExplorerFolderSizes.build(ref index, func()->bool => true)
    Swag.require(complete.apply(root, entries.toSlice()))
    Swag.require(entries[0].folderSize.complete and entries[0].folderSize.bytes == 10)
    Swag.require(entries[1].folderSize.complete and entries[1].folderSize.bytes == 0)
    Swag.require(entries[0].sizeText() == displaySize(10))

    entries.clear()
    entries.add({directory: true, name: "nested"})
    Swag.require(complete.apply(first, entries.toSlice()))
    Swag.require(entries[0].folderSize.complete and entries[0].folderSize.bytes == 5)
}
