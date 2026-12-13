#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

// Folder GUIDs keep descendants attached when a virtual path changes.
#test
{
    let root = CoreTests.makeFilesystemTestPath("core_file_store_folders")
    defer discard catch Directory.delete(root, recurse: true)
    var catalog    = expect FileStore.Catalog.open(root)
    let userTypeId = expect Serialization.tagBinTypeId(#typeof(FileStore.UserInfo))
    Swag.require(not userTypeId.isNull())

    let empty = expect catalog.createFolder("Empty", Guid128{})
    Swag.require(catalog.count == 1)
    Swag.require(expect catalog.listFolder(empty).isEmpty())
    Swag.require(expect catalog.displayPath(empty) == "Empty")

    let parent      = expect catalog.createFolder("Projects", Guid128{})
    let childFolder = expect catalog.createFolder("Drafts", parent)
    let file        = expect catalog.createFile("scene.scc", childFolder)
    Swag.require(catalog.count == 4)
    Swag.require(expect catalog.displayPath(file) == "Projects/Drafts/scene.scc")
    Swag.require(expect catalog.listFolder(Guid128{}).count == 2)
    Swag.require(expect catalog.listFolder(parent).count == 1)

    let filePath = expect FileStore.itemPath(root, file)
    expect catalog.rename(parent, "Work", Guid128{})
    Swag.require(expect catalog.displayPath(file) == "Work/Drafts/scene.scc")
    let fileEntry = unwrap catalog.find(file)
    Swag.require(fileEntry.info.parentId == childFolder)
    Swag.require(expect FileStore.itemPath(root, file) == filePath)

    expect catalog.rename(file, "final.scc", Guid128{})
    Swag.require(expect catalog.displayPath(file) == "final.scc")
    Swag.require(expect catalog.listFolder(childFolder).isEmpty())

    var failure: Swag.Error
    discard catch catalog.delete(parent) into failure
    Swag.require(failure.value() is Errors.BadParameterError)
    discard catch catalog.rename(parent, "Invalid", childFolder) into failure
    Swag.require(failure.value() is Errors.BadParameterError)

    expect catalog.delete(file)
    expect catalog.delete(childFolder)
    expect catalog.delete(parent)
    expect catalog.delete(empty)
    Swag.require(catalog.count == 0)
}

// Sibling names are unique and folder operations validate parent item kinds.
#test
{
    let root = CoreTests.makeFilesystemTestPath("core_file_store_folder_validation")
    defer discard catch Directory.delete(root, recurse: true)
    var catalog    = expect FileStore.Catalog.open(root)
    let folder     = expect catalog.createFolder("Assets", Guid128{})
    let file       = expect catalog.createFile("notes.txt", Guid128{})
    let child      = expect catalog.createFile("inside", folder)
    let childEntry = unwrap catalog.find(child)
    Swag.require(childEntry.info.parentId == folder)

    var failure:       Swag.Error
    var duplicateInfo: FileStore.UserInfo
    duplicateInfo.id   = folder
    duplicateInfo.name = "Replacement"
    discard catch catalog.createFile(#move duplicateInfo) into failure
    Swag.require(failure.value() is Errors.BadParameterError)
    Swag.require(catalog.contains(folder))
    discard catch catalog.createFolder("Assets", Guid128{}) into failure
    Swag.require(failure.value() is Errors.BadParameterError)
    discard catch catalog.createFile("invalid", file) into failure
    Swag.require(failure.value() is Errors.BadParameterError)
    discard catch catalog.rename(file, "Assets", Guid128{}) into failure
    Swag.require(failure.value() is Errors.BadParameterError)
}
