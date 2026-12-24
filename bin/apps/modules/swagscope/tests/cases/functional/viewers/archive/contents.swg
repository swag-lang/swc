#global private

using Core, Gui, Viewers

const NoBytes: Array!{u8} = {}

func number(result: *Array!{u8}, value, size: u64, bigEndian = false)
{
    for index in size
    {
        let place = bigEndian ? size - 1 - index : index
        result.add(place < 8 ? cast(u8, (value >> (8 * place)) & 0xFF) : 0)
    }
}

func text(result: *Array!{u8}, value: string)
{
    result.add(cast([..] const u8, value))
}

func set(bytes: *Array!{u8}, offset, size, value: u64)
{
    for index in size
    {
        bytes[offset + index] = cast(u8, (value >> (8 * index)) & 0xFF)
    }
}

func pngFixture()->Array!{u8} => expect File.readAllBytes(scopeTestFixturePath("png/archive-icons.png"))

func writeFixture(extension: string, bytes: *const Array!{u8})->String
{
    let path = Testing.tempFilePath("scope-contents-", extension)
    discard expect File.writeAllBytes(path, bytes.toSlice())
    return path
}

// Lists `path` and reads every member back: the bytes must have the listed size, unless the
// document only declares a stored size, and each name comes once.
func requireContents(path: string, names: [..] const string)->Array!{Array!{u8}}
{
    let archive = expect Archive.loadContents(path)
    Swag.require(archive.entries.count == names.count, "unexpected number of members")
    Swag.require(Archive.hasContents(path))
    var result: #returntype
    for ref entry, index in archive.entries
    {
        if entry.path != names[index]
        {
            Console.print("found ", entry.path, ", wanted ", names[index], "\n")
        }

        Swag.require(entry.path == names[index])
        var bytes = expect Archive.Zip.loadEntry(path, entry, expectedVersion: archive.sourceVersion)
        Swag.require(bytes.count == entry.uncompressedSize)
        result.add(#move bytes)
    }

    return result
}

// A program whose resources are one icon in two sizes, a manifest and a picture of its own type.
func programFixture(png: *const Array!{u8})->Array!{u8}
{
    const Rva = 0x1000_u64
    var tree: Array!{u8}

    // Directory layout: the root, then for each resource a name level and a language level.
    let kinds = [3_u64, 14, 24]
    let ids   = [[1_u64, 2], [7, 0], [1, 0]]
    let shown = [2_u64, 1, 1]
    var group: Array!{u8}
    number(ref group, 0, 2)
    number(ref group, 1, 2)
    number(ref group, 2, 2)
    for index in 2
    {
        text(ref group, "\x30\x10\0\0")
        number(ref group, 1, 2)
        number(ref group, 32, 2)
        number(ref group, png.count, 4)
        number(ref group, index + 1, 2)
    }

    var leaves: Array!{Array!{u8}}
    leaves.add(png)
    leaves.add(png)
    leaves.add(group)
    var manifest: Array!{u8}
    text(ref manifest, "<?xml version='1.0'?><assembly/>")
    leaves.add(manifest)

    let rootSize  = 16 + 8 * 3_u64
    let namesSize = 16 * 3 + 8 * 4_u64
    let langSize  = 24_u64
    let leafAt    = rootSize + namesSize + 4 * langSize
    var dataAt    = leafAt + 4 * 16
    number(ref tree, 0, 12)
    number(ref tree, 0, 2)
    number(ref tree, 3, 2)
    var at = rootSize
    for index in 3
    {
        number(ref tree, kinds[index], 4)
        number(ref tree, 0x80000000 | at, 4)
        at += 16 + 8 * shown[index]
    }

    var leaf = 0_u64
    for index in 3
    {
        number(ref tree, 0, 14)
        number(ref tree, shown[index], 2)
        for one in shown[index]
        {
            number(ref tree, ids[index][one], 4)
            number(ref tree, 0x80000000 | (rootSize + namesSize + leaf * langSize), 4)
            leaf += 1
        }
    }

    for index in 4
    {
        number(ref tree, 0, 14)
        number(ref tree, 1, 2)
        number(ref tree, 1033, 4)
        number(ref tree, leafAt + index * 16, 4)
    }

    for ref one in leaves
    {
        number(ref tree, Rva + dataAt, 4)
        number(ref tree, one.count, 4)
        number(ref tree, 0, 8)
        dataAt += one.count
    }

    for ref one in leaves
    {
        tree.add(one.toSlice())
    }

    var result: #returntype
    text(ref result, "MZ")
    number(ref result, 0, 58)
    number(ref result, 64, 4)
    text(ref result, "PE\0\0")
    number(ref result, 0x8664, 2)
    number(ref result, 1, 2)
    number(ref result, 0, 12)
    number(ref result, 240, 2)
    number(ref result, 0x22, 2)
    let optional = result.count
    number(ref result, 0x20B, 2)
    number(ref result, 0, 238)
    set(ref result, optional + 60, 4, 512)
    set(ref result, optional + 108, 4, 16)
    set(ref result, optional + 128, 4, Rva)
    set(ref result, optional + 132, 4, tree.count)
    text(ref result, ".rsrc\0\0\0")
    number(ref result, tree.count, 4)
    number(ref result, Rva, 4)
    number(ref result, tree.count, 4)
    number(ref result, 512, 4)
    number(ref result, 0, 16)
    number(ref result, 0, 512 - result.count)
    result.add(tree.toSlice())
    return result
}

// The icons of a program are whole icon files, with every size of their group.
#test
{
    let png  = pngFixture()
    let path = writeFixture(".exe", programFixture(ref png))
    defer discard catch File.delete(path)
    let members = requireContents(path, ["icon-7.ico", "manifest-1.xml"])
    let icon    = ref members[0]
    Swag.require(icon.count == 6 + 2 * 16 + 2 * png.count and
                 icon[2] == 1 and
                 icon[4] == 2 and
                 icon[6] == 48 and
                 icon[23] == 16)
    Swag.require(Slice.equals(icon.toSlice()[6 + 32 until 6 + 32 + png.count], png.toSlice()))
    Swag.require(cast(string, members[1].toSlice()) == "<?xml version='1.0'?><assembly/>")
}

// Attachments, pages and notebooks give back the files they carry.
#test
{
    let mail   = scopeTestFixturePath("eml/sample.eml")
    let listed = expect Archive.loadContents(mail)
    Swag.require(listed.contents == .Message and listed.entries.count > 0)

    let pdf   = expect Archive.loadContents(scopeTestFixturePath("pdf/jpeg.pdf"))
    let image = expect Archive.Zip.loadEntry(scopeTestFixturePath("pdf/jpeg.pdf"), ref pdf.entries[0])
    Swag.require(Path.hasExtension(pdf.entries[0].path, ".jpg") and image[0] == 0xFF and image[1] == 0xD8)

    let inventory = expect Archive.loadContents(scopeTestFixturePath("pdf/inventory.pdf"))
    Swag.require(not inventory.entries.isEmpty())
    for ref entry in inventory.entries
    {
        discard expect Archive.Zip.loadEntry(scopeTestFixturePath("pdf/inventory.pdf"), entry)
    }

    for name in ["rtf/pictures.rtf", "glb/transparency-mask.glb"]
    {
        let path   = scopeTestFixturePath(name)
        let holder = expect Archive.loadContents(path)
        Swag.require(not holder.entries.isEmpty() and Archive.hasContents(path))
        for ref entry in holder.entries where not entry.converted
        {
            let bytes = expect Archive.Zip.loadEntry(path, entry)
            Swag.require(Utf8.startsWith(entry.path, "Textures/") == (name == "glb/transparency-mask.glb"))
            Swag.require(bytes.count == entry.uncompressedSize and Archive.contentsExtension(bytes.toSlice()) == (Path.extension(entry.path) orelse ""))
        }
    }

    // A file without contents says so instead of failing.
    let plain = scopeTestFixturePath("html/sample.html")
    Swag.require((expect Archive.loadContents(plain)).entries.isEmpty() and not Archive.hasContents(plain))
}

// A notebook can split a picture over the lines of an array.
#test
{
    let png     = pngFixture()
    let encoded = Base64.encode(png.toSlice())
    let half    = encoded.length / 2
    var notebook: Array!{u8}
    text(ref notebook, Format.toString("{\"data\": {\"image/png\": [\"%\\n\", \"%\"]}}", encoded.toString()[0 until half], encoded.toString()[half to]))
    let path = writeFixture(".ipynb", notebook)
    defer discard catch File.delete(path)
    let members = requireContents(path, ["image-1.png"])
    Swag.require(Slice.equals(members[0].toSlice(), png.toSlice()))
}

// A picture written twice in a page is listed twice, under two names.
#test
{
    let png = pngFixture()
    let uri = Format.toString("data:image/png;base64,%", Base64.encode(png.toSlice()))
    var page: Array!{u8}
    text(ref page, Format.toString("<img src=\"%\"><i style=\"background:url(%)\">", uri, uri))
    let path = writeFixture(".html", page)
    defer discard catch File.delete(path)
    let members = requireContents(path, ["image-1.png", "image-2.png"])
    Swag.require(Slice.equals(members[1].toSlice(), png.toSlice()))
}

func box(name: string, payload: *const Array!{u8})->Array!{u8}
{
    var result: #returntype
    number(ref result, payload.count + 8, 4, bigEndian: true)
    text(ref result, name)
    result.add(payload.toSlice())
    return result
}

// Covers are found in ID3 tags and in MP4 metadata.
#test
{
    let png = pngFixture()
    var frame: Array!{u8}
    text(ref frame, "\0image/png\0\x03\0")
    frame.add(png.toSlice())
    var tagged: Array!{u8}
    text(ref tagged, "ID3\x03\0\0")
    let size = frame.count + 10
    for shift in [21_u64, 14, 7, 0]
    {
        tagged.add(cast(u8, (size >> shift) & 0x7F))
    }

    text(ref tagged, "APIC")
    number(ref tagged, frame.count, 4, bigEndian: true)
    number(ref tagged, 0, 2)
    tagged.add(frame.toSlice())
    let song = writeFixture(".mp3", tagged)
    defer discard catch File.delete(song)
    let cover = requireContents(song, ["cover.png"])
    Swag.require(Slice.equals(cover[0].toSlice(), png.toSlice()))

    var data: Array!{u8}
    number(ref data, 14, 4, bigEndian: true)
    number(ref data, 0, 4)
    data.add(png.toSlice())
    var meta: Array!{u8}
    number(ref meta, 0, 4)
    meta.add(box("ilst", box("covr", box("data", data))).toSlice())
    var film: Array!{u8} = box("ftyp", NoBytes)
    film.add(box("moov", box("udta", box("meta", meta))).toSlice())
    let clip = writeFixture(".m4a", film)
    defer discard catch File.delete(clip)
    let second = requireContents(clip, ["cover.png"])
    Swag.require(Slice.equals(second[0].toSlice(), png.toSlice()))
}

func element(id, idSize: u64, payload: *const Array!{u8})->Array!{u8}
{
    var result: #returntype
    number(ref result, id, idSize, bigEndian: true)
    number(ref result, (1_u64 << 56) | payload.count, 8, bigEndian: true)
    result.add(payload.toSlice())
    return result
}

// The attachments of a film are reached through its seek table when they follow the recording.
#test
{
    let png = pngFixture()
    var name: Array!{u8}
    text(ref name, "poster.png")
    var file = element(0x466E, 2, name)
    file.add(element(0x465C, 2, png).toSlice())
    let attachments = element(0x1941A469, 4, element(0x61A7, 2, file))
    var frames: Array!{u8}
    number(ref frames, 0, 64)
    let cluster = element(0x1F43B675, 4, frames)

    var target: Array!{u8}
    number(ref target, 0x1941A469, 4, bigEndian: true)
    var position: Array!{u8}
    let entrySize = 10 + 4 + 10 + 8 + 10 + 12_u64
    number(ref position, entrySize + cluster.count, 8, bigEndian: true)
    var seek = element(0x53AB, 2, target)
    seek.add(element(0x53AC, 2, position).toSlice())
    var segment = element(0x114D9B74, 4, element(0x4DBB, 2, seek))
    Swag.require(segment.count == entrySize)
    segment.add(cluster.toSlice())
    segment.add(attachments.toSlice())
    let path = writeFixture(".mkv", element(0x18538067, 4, segment))
    defer discard catch File.delete(path)
    let members = requireContents(path, ["poster.png"])
    Swag.require(Slice.equals(members[0].toSlice(), png.toSlice()))
}

// One record of a binary FBX file, whose first property is text or raw data.
func fbxRecord(at: u64, name: string, kind: string, property, children: *const Array!{u8})->Array!{u8}
{
    let size = kind.count ? property.count + 5 : 0
    var result: #returntype
    number(ref result, at + 13 + name.count + size + children.count, 4)
    number(ref result, kind.count ? 1_u64 : 0, 4)
    number(ref result, size, 4)
    number(ref result, name.count, 1)
    text(ref result, name)
    if kind.count
    {
        text(ref result, kind)
        number(ref result, property.count, 4)
        result.add(property.toSlice())
    }

    result.add(children.toSlice())
    return result
}

#test
{
    let png = pngFixture()
    var name: Array!{u8}
    text(ref name, "textures\\wood.png")
    let start  = 27 + 13 + 7 + 13 + 5_u64
    var fields = fbxRecord(start, "RelativeFilename", "S", name, NoBytes)
    fields.add(fbxRecord(start + fields.count, "Content", "R", png, NoBytes).toSlice())
    let video = fbxRecord(27 + 13 + 7, "Video", "", NoBytes, fields)
    var model: Array!{u8}
    text(ref model, "Kaydara FBX Binary  \0\x1A\0")
    number(ref model, 7400, 4)
    model.add(fbxRecord(27, "Objects", "", NoBytes, video).toSlice())
    let path = writeFixture(".fbx", model)
    defer discard catch File.delete(path)
    let members = requireContents(path, ["wood.png"])
    Swag.require(Slice.equals(members[0].toSlice(), png.toSlice()))
}

// An older Office document keeps its pictures in the drawing records of its data stream.
#test
{
    const End = 0xFFFF_FFFE_u64
    let png = pngFixture()
    var stream: Array!{u8}
    number(ref stream, 0, 9)
    number(ref stream, 0x6E00, 2)
    number(ref stream, 0xF01E, 2)
    number(ref stream, png.count + 17, 4)
    number(ref stream, 0, 17)
    stream.add(png.toSlice())
    number(ref stream, 0, 4096)
    let sectors = (stream.count + 511) / 512

    var bytes: Array!{u8}
    bytes.resize(512 * (3 + sectors))
    bytes.fill(0)
    set(ref bytes, 0, 8, 0xE11A_B1A1_E011_CFD0)
    set(ref bytes, 26, 2, 3)
    set(ref bytes, 28, 2, 0xFFFE)
    set(ref bytes, 30, 2, 9)
    set(ref bytes, 32, 2, 6)
    set(ref bytes, 44, 4, 1)
    set(ref bytes, 48, 4, 1)
    set(ref bytes, 56, 4, 4096)
    set(ref bytes, 60, 4, End)
    set(ref bytes, 68, 4, End)
    set(ref bytes, 512, 4, 0xFFFF_FFFD)
    set(ref bytes, 516, 4, End)
    for index in sectors
    {
        set(ref bytes, 520 + index * 4, 4, index + 1 == sectors ? End : index + 3)
    }

    for name, index in ["Root Entry", "Data"]
    {
        let at = 1024 + cast(u64, index) * 128
        for letter, position in name
        {
            bytes[at + position * 2] = letter
        }

        set(ref bytes, at + 64, 2, (name.count + 1) * 2)
        set(ref bytes, at + 66, 1, index ? 2_u64 : 5)
        set(ref bytes, at + 68, 8, Swag.U64.Max)
        set(ref bytes, at + 76, 4, index ? 0xFFFF_FFFF_u64 : 1)
        set(ref bytes, at + 116, 4, index ? 2_u64 : End)
        set(ref bytes, at + 120, 4, index ? stream.count : 0)
    }

    for value, index in stream
    {
        bytes[1536 + index] = value
    }

    let path = writeFixture(".doc", bytes)
    defer discard catch File.delete(path)
    let members = requireContents(path, ["image-1.png"])
    Swag.require(Slice.equals(members[0].toSlice(), png.toSlice()))
}

func offersContents(menu: *MenuCtrl)->bool
{
    for item in menu.items where item and item.id == ViewerCommands.ExploreContents
    {
        return true
    }

    return false
}

// One action goes into a document and comes back out of it, from the caption, the keyboard and the
// menu of the file.
#test
{
    let png  = pngFixture()
    let path = writeFixture(".exe", programFixture(ref png))
    defer discard catch File.delete(path)
    var host: Testing.HeadlessHost
    host.setup(920, 680)
    defer host.shutdown()
    let workspace = ViewerWorkspace.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let window    = workspace.primary
    window.queueFile(path)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentView is Binary.Panel and window.holdsContents())
    Swag.require(window.contentsCaptionButton.isLocallyVisible() and not window.contentsCaptionButton.button.isChecked)
    Swag.require(window.sendComputeCommandStateEvent(ViewerCommands.ExploreContents).name == appStrings().cmd_ExploreContents)

    window.sendCommandEvent(ViewerCommands.ExploreContents)
    host.pump()
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    Swag.require(window.isExploring() and explorer.listing.showsContents() and explorer.entries.count == 2)
    Swag.require(window.contentsCaptionButton.isLocallyVisible() and window.contentsCaptionButton.button.isChecked)
    Swag.require(window.sendComputeCommandStateEvent(ViewerCommands.ExploreContents).name == appStrings().cmd_ReadDocument)

    // The icon opens in the image viewer, then the document comes back from its contents.
    openArchiveMember(ref host, explorer, 0)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentView is Picture.Panel)
    window.sendCommandEvent(ViewerCommands.ReturnToExplorer)
    host.pump()
    Swag.require(window.isExploring())
    window.sendCommandEvent(ViewerCommands.ExploreContents)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentView is Binary.Panel and window.currentFile == path)

    // The menu offers the action by name, and leaves it out of files that hold nothing.
    let menu = window.createFileActionsMenu(path)
    Swag.require(offersContents(menu))
    menu.destroy()
    let other = window.createFileActionsMenu("notes.txt")
    Swag.require(not offersContents(other))
    other.destroy()
}

// A document kept inside another one can be explored in turn.
#test
{
    let png     = pngFixture()
    let program = programFixture(ref png)
    var entries: [1] ZipFixtureEntry
    entries[0].name   = "tool.exe"
    entries[0].plain  = program
    entries[0].packed = program
    let path = writeFixture(".zip", buildZipEntries(entries))
    defer discard catch File.delete(path)
    var host: Testing.HeadlessHost
    host.setup(920, 680)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(path)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    explorer.runArchiveEntryAction(ViewerCommands.ExploreContents, 0)
    completeArchiveMemberOpen(ref host, explorer)
    completeExplorer(ref host, explorer)
    Swag.require(explorer.listing.archive.contents == .Executable and explorer.entries.count == 2)
    explorer.goUp()
    completeExplorer(ref host, explorer)
    Swag.require(explorer.listing.path == path)
}

// Lists `path` and reads every object back as a model that holds nothing else.
func requireObjects(path: string, names: [..] const string)
{
    let archive = expect Archive.loadContents(path)
    var found: Array!{String}
    for ref entry in archive.entries where entry.converted
    {
        found.add(entry.path)
        let bytes = expect Archive.Zip.loadEntry(path, entry, expectedVersion: archive.sourceVersion)
        let scene = expect Prism.Scene.decode(bytes.toSlice(), entry.path)
        Swag.require(scene.triangleCount() != 0 and scene.lights.isEmpty() and scene.cameras.isEmpty())
        var placed = 0
        for node in scene.nodes where node.mesh != Prism.NoMesh
        {
            placed += 1
        }

        Swag.require(placed == 1)
    }

    Swag.require(found.count == names.count, "unexpected number of objects")
    for name, index in names
    {
        Swag.require(found[index] == name, found[index])
    }

    Archive.releaseModelScene()
}

// The objects of a scene follow its hierarchy: a node that places a mesh and holds others gives a file
// and a folder of the same name.
#test
{
    let path = scopeTestFixturePath("gltf/nodes.gltf")
    Swag.require(Archive.hasContents(path))
    requireObjects(path, ["Objects/Root.usdz", "Objects/Root/Child.usdz", "Objects/Root/Child/Leaf.usdz"])

    var listing = ExplorerListing{archive: expect Archive.loadContents(path), isArchive: true}
    let top     = listing.children("Objects/")
    Swag.require(top.count == 2)
    for ref entry in top
    {
        // The size of an object is unknown until it is written, and the listing says none.
        Swag.require(entry.directory == not entry.converted and entry.size == 0 and entry.sizeText().isEmpty())
    }

    Archive.releaseModelScene()
}

// A model of one object has nothing to take apart, and keeps its pictures at the top.
#test
{
    let mesh = scopeTestFixturePath("stl/tetrahedron.stl")
    Swag.require((expect Archive.loadContents(mesh)).entries.isEmpty() and not Archive.hasContents(mesh))

    let cube = expect Archive.loadContents(scopeTestFixturePath("glb/cube.glb"))
    Swag.require(cube.entries.count == 1 and
                 not cube.entries[0].converted and
                 Path.directoryName(cube.entries[0].path) == null)

    for name in ["usdz/tetrahedron.usdz", "zae/tetrahedron.zae"]
    {
        let package = expect Archive.loadContents(scopeTestFixturePath(name))
        Swag.require(not package.entries.isEmpty())
        for ref entry in package.entries
        {
            Swag.require(not entry.converted)
        }
    }

    Archive.releaseModelScene()
}

const TwoTriangles = """
    v 0 0 0
    v 1 0 0
    v 0 1 0
    o ns:Left
    f 1 2 3
    o Right
    f 1 2 3
    o right
    f 1 2 3
    """

// Every scene format gives its objects. Names that a file system refuses or confuses are changed, and
// the objects of a package join its own files.
#test
{
    var source: Array!{u8}
    text(ref source, TwoTriangles)
    let path = writeFixture(".obj", source)
    defer discard catch File.delete(path)
    Swag.require(Archive.hasContents(path))
    requireObjects(path, ["Objects/ns_Left.usdz", "Objects/Right.usdz", "Objects/right (2).usdz"])

    let scene   = expect Prism.Scene.load(path)
    let package = writeFixture(".usdz", expect Prism.Usd.encode(scene, .Package))
    defer discard catch File.delete(package)
    let archive = expect Archive.loadContents(package)
    Swag.require(archive.entries.count == 4 and archive.contents == .None)
    Swag.require(archive.tryFindEntry("scene.usdc") != null)
    for ref entry in archive.entries where entry.converted
    {
        let bytes  = expect Archive.Zip.loadEntry(package, entry, expectedVersion: archive.sourceVersion)
        let single = expect Prism.Scene.decode(bytes.toSlice(), entry.path)
        Swag.require(single.triangleCount() == 1)
    }

    // The test of an archive checks what the file stores, so the objects are left out of it.
    let report = expect archive.verify(package)
    Swag.require(report.verified == 1 and report.other == 0)

    // A new revision of the file is read again.
    text(ref source, "\no Third\nf 1 2 3\n")
    discard expect File.writeAllBytes(path, source.toSlice())
    requireObjects(path, ["Objects/ns_Left.usdz", "Objects/Right.usdz", "Objects/right (2).usdz", "Objects/Third.usdz"])
}

// A damaged scene says why it lists nothing.
#test
{
    var error: Swag.Error
    discard catch Archive.loadContents(scopeTestFixturePath("gltf/badaccessor.gltf")) into error
    Swag.require(not error.isEmpty())
    Archive.releaseModelScene()
}

// An object opens alone in the model viewer, and the whole scene is extracted under its hierarchy.
#test
{
    var host: Testing.HeadlessHost
    host.setup(920, 680)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(scopeTestFixturePath("gltf/nodes.gltf"))
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    Swag.require(explorer.entries.count == 1 and
                 explorer.entries[0].directory and
                 explorer.entries[0].name == "Objects")

    let target = Gui.Testing.tempFilePath("scope-objects-", "")
    defer discard catch Directory.delete(target, recurse: true)
    explorer.extractTo(target, all: true)
    completeExtraction(ref host, explorer)
    Swag.require(explorer.extraction.error.isEmpty() and explorer.extraction.written == 3)
    let leaf = expect Prism.Scene.load(Path.combine(target, "Objects", "Root", "Child/Leaf.usdz"))
    Swag.require(leaf.triangleCount() != 0)

    explorer.activate(0)
    completeExplorer(ref host, explorer)
    var index = 0_u64
    while explorer.entries[index].directory
    {
        index += 1
    }

    openArchiveMember(ref host, explorer, index)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentFile.endsWith("Root.usdz") and window.choices[window.activeChoiceIndex].key == "model")
}
