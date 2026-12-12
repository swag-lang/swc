#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

// A wide folder and a tag shared by all items exercise both large index buckets.
#[Swag.TestTag("stress")]
#test
{
    const ItemCount = 200_000
    let root = CoreTests.makeFilesystemTestPath("core_file_store_scale")
    defer discard catch Directory.delete(root, recurse: true)
    var catalog = expect FileStore.Catalog.open(root)
    let folder = expect catalog.createFolder("Assets", {})
    var first, last: Guid128

    var clock: Time.Stopwatch
    clock.start()
    for index in ItemCount
    {
        var info: FileStore.UserInfo
        info.name = Format.toString("asset-%", index)
        info.parentId = folder
        info.tags.add(String.from("asset"))
        var writer: FileStore.Writer
        writer.initialize(#move info)
        last = expect writer.save(root)
        if not index
        {
            first = last
        }
    }
    let createMilliseconds = clock.elapsedMilliseconds()

    clock.restart()
    expect catalog.rebuild()
    let rebuildMilliseconds = clock.elapsedMilliseconds()
    Swag.require(catalog.count == ItemCount + 1)
    Swag.require(expect catalog.listFolder(folder).count == ItemCount)
    Swag.require(catalog.searchTag("ASSET").count == ItemCount)
    catalog.close()

    clock.restart()
    expect catalog.initialize(root)
    let openMilliseconds = clock.elapsedMilliseconds()
    Swag.require(catalog.count == ItemCount + 1)
    clock.restart()
    for 10_000
    {
        let matches = catalog.searchName("ASSET-0")
        Swag.require(matches.count == 1 and matches[0] == first)
    }
    let lookupMicroseconds = clock.elapsedMicroseconds()

    let lastPath = expect FileStore.itemPath(root, last)
    expect FileStore.rename(lastPath, "Changed", folder)
    clock.restart()
    expect catalog.refreshPath(lastPath)
    let refreshMicroseconds = clock.elapsedMicroseconds()
    Swag.require(catalog.searchName("changed").contains(last))
    Swag.require(catalog.searchName(Format.toString("asset-%", ItemCount - 1)).isEmpty())
    Swag.require(catalog.searchTag("asset").count == ItemCount)

    expect catalog.delete(first)
    Swag.require(catalog.searchTag("asset").count == ItemCount - 1)
    catalog.close()
    expect catalog.initialize(root)
    Swag.require(catalog.count == ItemCount and not catalog.contains(first))
    Swag.require(catalog.searchName("changed").contains(last))
    Swag.print("File Store (", ItemCount, ") create ", createMilliseconds, " ms, rebuild ",
               rebuildMilliseconds, " ms, open ", openMilliseconds, " ms, 10000 lookups ",
               lookupMicroseconds, " us, refresh ", refreshMicroseconds, " us\n")
}
