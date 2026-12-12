#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

// Catalogue queries follow metadata edits and survive reopening the compact index.
#test
{
    let root = CoreTests.makeFilesystemTestPath("core_file_store_catalog")
    defer discard catch Directory.delete(root, recurse: true)
    var catalog = expect FileStore.Catalog.open(root)
    let first = expect catalog.createFile("Report", Guid128{})
    var archiveInfo: FileStore.UserInfo
    archiveInfo.name = "Archive"
    archiveInfo.tags.add(String.from("archive"))
    let second = expect catalog.createFile(#move archiveInfo)
    Swag.require(catalog.searchName("report").contains(first))
    Swag.require(catalog.searchTag("archive").contains(second))
    Swag.require(catalog.searchTag("urgent").isEmpty())

    let firstCatalogEntry = unwrap catalog.find(first)
    var firstEntry = deref firstCatalogEntry
    var rating: FileStore.IndexedProperty
    rating.name = "rating"
    rating.kind = FileStore.PropertySigned
    rating.signedValue = 7
    firstEntry.info.properties.add(rating)
    let firstPath = expect FileStore.itemPath(root, first)
    expect FileStore.updateIndexData(firstPath.toString(), firstEntry.info.tags.toSlice(),
                                     firstEntry.info.properties.toSlice(), [9_u8])
    expect catalog.refreshItem(first)

    expect catalog.addTag(first, "Urgent")
    expect catalog.addTag(first, "design")
    expect catalog.addTag(first, "URGENT")
    Swag.require(catalog.searchTag("urgent").count == 1)
    Swag.require(catalog.searchTag("urgent").contains(first))
    expect catalog.removeTag(first, "urgent")
    expect catalog.removeTag(first, "absent")
    Swag.require(catalog.searchTag("urgent").isEmpty())
    Swag.require(catalog.searchTag("design").contains(first))
    Swag.require(catalog.searchProperty(rating).contains(first))
    let updatedFirst = unwrap catalog.find(first)
    Swag.require(updatedFirst.info.indexData[0] == 9)

    var info = deref unwrap catalog.find(second)
    var property: FileStore.IndexedProperty
    property.name = "width"
    property.kind = FileStore.PropertyUnsigned
    property.unsignedValue = 1920
    info.info.properties.add(property)
    let itemPath = expect FileStore.itemPath(root, second)
    expect FileStore.updateIndexData(itemPath.toString(), info.info.tags.toSlice(),
                                     info.info.properties.toSlice(), [1_u8, 2, 3])
    expect catalog.refreshItem(second)
    Swag.require(catalog.searchProperty(property).contains(second))

    expect catalog.rename(first, "Overview", Guid128{})
    Swag.require(catalog.searchName("report").isEmpty())
    Swag.require(catalog.searchName("overview").contains(first))
    catalog.close()

    var reopened = expect FileStore.Catalog.open(root)
    Swag.require(reopened.searchName("overview").contains(first))
    Swag.require(reopened.searchTag("design").contains(first))
    Swag.require(reopened.searchProperty(rating).contains(first))
    Swag.require(reopened.searchProperty(property).contains(second))
    Swag.require(reopened.count == 2)
}

// A damaged catalogue is reconstructed from GUID-named SCC items on disk.
#test
{
    let root = CoreTests.makeFilesystemTestPath("core_file_store_rebuild")
    defer discard catch Directory.delete(root, recurse: true)
    var catalog = expect FileStore.Catalog.open(root)
    let folder = expect catalog.createFolder("Media", Guid128{})
    let image = expect catalog.createFile("cover", folder)
    expect catalog.addTag(image, "cover-art")
    catalog.close()

    let database = Path.combine(root, FileStore.DatabaseFileName)
    discard expect File.writeAllBytes(database.toString(), [0_u8, 1, 2, 3])
    var rebuilt = expect FileStore.Catalog.open(root)
    Swag.require(rebuilt.contains(folder) and rebuilt.contains(image))
    Swag.require(rebuilt.searchTag("cover-art").contains(image))
    Swag.require(expect rebuilt.displayPath(image) == "Media/cover")
}
