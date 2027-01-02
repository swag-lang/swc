#global #[Swag.StrictSafety]
#global private

using Core, Gui

const MediaStoreFixture = "sfs/media-demo.sfs"

// The catalogue can reconcile file versions, so give each test a writable copy.
func copyMediaStore(source, destination: string)
{
    expect Directory.create(destination)
    let children = expect Directory.enumerate(source, {})
    for ref child in children
    {
        let name = unwrap Path.fileName(child.fullName)
        let path = Path.combine(destination, name)
        if child.isDirectory()
        {
            copyMediaStore(child.fullName, path)
        }
        else
        {
            let bytes = expect File.readAllBytes(child.fullName)
            discard expect File.writeAllBytes(path, bytes.toSlice())
        }
    }
}

func mediaStoreEntry(explorer: *Explorer, name: string)->u64
{
    for ref entry, index in explorer.entries where entry.name == name
    {
        return index
    }

    return Swag.U64.Max
}

// Entering a physical shard shows the virtual library. Navigate and search without exposing shards.
#test
{
    let source = scopeTestFixturePath(MediaStoreFixture)
    let store  = Testing.tempFilePath("scope-media-store-", ".sfs")
    defer discard catch Directory.delete(store, recurse: true)
    copyMediaStore(source, store)

    var host: Testing.HeadlessHost
    host.setup(960, 640)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let shard  = Path.combine(store, "objects", "c", "b")
    window.openExplorer(shard)
    let explorer = unwrap window.explorer
    explorer.setMode(.Details)
    completeExplorer(ref host, explorer)

    Swag.require(explorer.listing.isFileStore and Path.equals(explorer.listing.path, store))
    let indicator = unwrap window.privacy.fileStoreMark()
    Swag.require(indicator.isLocallyVisible())
    Swag.require(explorer.entries.count == 5 and explorer.listing.fileStorePath.isEmpty())
    Swag.require(explorer.navigateTyped(Format.toString("%/iMages", appStrings().explore_FileStore)))
    completeExplorer(ref host, explorer)
    Swag.require(explorer.listing.fileStorePath.count == 1 and explorer.listing.fileStorePath[0].name == "Images")
    explorer.goUp()
    completeExplorer(ref host, explorer)
    let images = mediaStoreEntry(explorer, "Images")
    Swag.require(images < explorer.entries.count and explorer.entries[images].directory)
    Swag.require(mediaStoreEntry(explorer, "objects") == Swag.U64.Max)
    explorer.activate(images)
    completeExplorer(ref host, explorer)

    Swag.require(explorer.entries.count == 6 and explorer.listing.fileStorePath.count == 1)
    Swag.require(explorer.listing.fileStorePath[0].name == "Images")
    explorer.filter.setText("ANIMATED")
    Swag.require(explorer.shown.count == 2)
    explorer.filter.setText("jpeg")
    Swag.require(explorer.shown.count == 1)
    let match = explorer.entries.opIndexPtr(explorer.shown[0])
    Swag.require(match.name == "progressive.jpg" and Path.hasExtension(match.path, ".scc"))
    explorer.filter.setText("")
    Swag.require(explorer.shown.count == 6)
    explorer.goUp()
    completeExplorer(ref host, explorer)

    let videos = mediaStoreEntry(explorer, "Videos")
    Swag.require(videos < explorer.entries.count)
    explorer.activate(videos)
    completeExplorer(ref host, explorer)
    Swag.require(explorer.previewAspect == ExplorerFilmPreviewAspect)
    Swag.require(mediaStoreEntry(explorer, "survey-flight.mp4") < explorer.entries.count)
    let containers = mediaStoreEntry(explorer, "Containers")
    Swag.require(containers < explorer.entries.count)
    explorer.activate(containers)
    completeExplorer(ref host, explorer)
    Swag.require(explorer.entries.count == 2 and explorer.listing.fileStorePath.count == 2)
    Swag.require(explorer.listing.fileStorePath[0].name == "Containers")
    Swag.require(explorer.listing.fileStorePath[1].name == "Videos")
    Swag.require(mediaStoreEntry(explorer, "tracks.mkv") < explorer.entries.count)
    explorer.setKindFilter(.Videos)
    Swag.require(explorer.shown.count == 2)
    explorer.setKindFilter(.Images)
    Swag.require(explorer.isKindFilterEnabled(.Videos) and explorer.isKindFilterEnabled(.Images))
    Swag.require(explorer.shown.count == 2)
    explorer.setKindFilter(.Videos)
    Swag.require(explorer.shown.isEmpty())
    explorer.setKindFilter(.All)
    Swag.require(explorer.shown.count == 2)
    explorer.goUp()
    completeExplorer(ref host, explorer)
    explorer.goUp()
    completeExplorer(ref host, explorer)

    let empty = mediaStoreEntry(explorer, "Empty")
    Swag.require(empty < explorer.entries.count)
    explorer.activate(empty)
    completeExplorer(ref host, explorer)
    Swag.require(explorer.listing.isFileStore and explorer.entries.isEmpty())
    Swag.require(not explorer.failure.isLocallyVisible())

    explorer.navigate(unwrap Path.directoryName(store))
    completeExplorer(ref host, explorer)
    Swag.require(not explorer.listing.isFileStore and not indicator.isLocallyVisible())
}

// The catalogue points to complete original media and resolves cross-folder links.
#test
{
    let source = scopeTestFixturePath(MediaStoreFixture)
    let store  = Testing.tempFilePath("scope-media-store-payloads-", ".sfs")
    defer discard catch Directory.delete(store, recurse: true)
    copyMediaStore(source, store)
    var catalog = expect FileStore.Catalog.open(store)
    Swag.require(catalog.count == 21 and catalog.missingTargets().isEmpty())
    Swag.require(catalog.searchTag("image").count == 6)
    Swag.require(catalog.searchTag("video").count == 4)
    Swag.require(catalog.searchTag("text").count == 6)

    let payloadId = expect Guid128.parse("b0ca2009-2bb8-40a4-9467-813eea3d973f")
    for item in [{name: "basin.png", fixture: "png/sample.png"},
                 {name: "survey-flight.mp4", fixture: "mp4/synthetic-field.mp4"},
                 {name: "field-notes.txt", fixture: "txt/field-notes.txt"}]
    {
        let matches = catalog.searchName(item.name)
        Swag.require(matches.count == 1)
        let path = expect FileStore.itemPath(store, matches[0])
        var reader: FileStore.Reader
        expect reader.initialize(path)
        let payload      = expect reader.readChunk(payloadId)
        let originalPath = scopeTestFixturePath(item.fixture)
        let original     = expect File.readAllBytes(originalPath)
        Swag.require(Slice.equals(payload.toSlice(), original.toSlice()))
    }

    let readme = catalog.searchName("readme.md")
    let image  = catalog.searchName("basin.png")
    let video  = catalog.searchName("survey-flight.mp4")
    Swag.require(readme.count == 1 and image.count == 1 and video.count == 1)
    let links = catalog.outgoingReferences(readme[0])
    Swag.require(links.count == 2 and links.contains(image[0]) and links.contains(video[0]))
}
