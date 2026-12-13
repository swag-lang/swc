#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

// A partial final journal record is discarded without losing committed queries.
#test
{
    let root = CoreTests.makeFilesystemTestPath("core_file_store_journal_tail")
    defer discard catch Directory.delete(root, recurse: true)
    var catalog = expect FileStore.Catalog.open(root)
    let id      = expect catalog.createFile("Committed", {})
    expect catalog.addTag(id, "published")
    catalog.close()

    let database      = Path.combine(root, FileStore.DatabaseFileName)
    var stream        = expect File.open(database, .Append, .Write, .Zero)
    let committedSize = expect stream.size()
    expect stream.writeAll([32_u8, 0, 0, 0, 1, 2])
    expect stream.closeChecked()

    expect catalog.initialize(root)
    Swag.require(catalog.count == 1 and catalog.searchTag("published").contains(id))
    Swag.require((expect File.version(database)).size() == committedSize)
    expect catalog.rename(id, "Renamed", {})
    var reopened = expect FileStore.Catalog.open(root)
    Swag.require(reopened.searchName("renamed").contains(id))
    Swag.require(reopened.searchName("committed").isEmpty())
}

// A reused catalog owns only the indexes of the root it just opened.
#test
{
    let firstRoot  = CoreTests.makeFilesystemTestPath("core_file_store_first")
    let secondRoot = CoreTests.makeFilesystemTestPath("core_file_store_second")
    defer discard catch Directory.delete(firstRoot, recurse: true)
    defer discard catch Directory.delete(secondRoot, recurse: true)

    var catalog = expect FileStore.Catalog.open(firstRoot)
    let old     = expect catalog.createFile("Old name", {})
    var second  = expect FileStore.Catalog.open(secondRoot)
    let current = expect second.createFile("Shared name", {})
    second.close()

    catalog.close()
    expect catalog.initialize(secondRoot)
    Swag.require(catalog.count == 1)
    Swag.require(catalog.contains(current) and not catalog.contains(old))
    Swag.require(catalog.searchName("shared name").count == 1)
}

// A failed rebuild leaves the open snapshot usable even when the previous log is unreadable.
#test
{
    let root = CoreTests.makeFilesystemTestPath("core_file_store_failed_rebuild")
    defer discard catch Directory.delete(root, recurse: true)
    var catalog  = expect FileStore.Catalog.open(root)
    let id       = expect catalog.createFile("Intact", {})
    let database = Path.combine(root, FileStore.DatabaseFileName)
    let invalid  = expect FileStore.itemPath(root, Guid128.random())
    expect Directory.create(Path.directoryName(invalid) orelse "", recurse: true)
    discard expect File.writeAllBytes(invalid, [0_u8])
    discard expect File.writeAllBytes(database, [0_u8])

    var failure: Swag.Error
    catch catalog.rebuild() into failure
    Swag.require(failure.value() is Errors.InvalidFormatError)
    Swag.require(catalog.count == 1 and catalog.searchName("intact").contains(id))
    expect File.delete(invalid)
    expect catalog.rebuild()
    var reopened = expect FileStore.Catalog.open(root)
    Swag.require(reopened.count == 1 and reopened.contains(id))
}

// An external replacement can reuse the display name of an SCC that disappeared.
#test
{
    let root = CoreTests.makeFilesystemTestPath("core_file_store_external_replacement")
    defer discard catch Directory.delete(root, recurse: true)
    var catalog = expect FileStore.Catalog.open(root)
    let old     = expect catalog.createFile("Asset", {})
    let oldPath = expect FileStore.itemPath(root, old)
    expect File.delete(oldPath)

    var writer: FileStore.Writer
    writer.initialize(FileStore.UserInfo{name: "Asset"})
    let replacement = expect writer.save(root)

    expect catalog.refresh()
    Swag.require(catalog.count == 1 and not catalog.contains(old))
    let matched = catalog.searchName("asset")
    Swag.require(matched.count == 1 and matched[0] == replacement)

    let database = Path.combine(root, FileStore.DatabaseFileName)
    let version  = expect File.version(database)
    expect catalog.refresh()
    Swag.require(version.sameVersion(expect File.version(database)))
}
