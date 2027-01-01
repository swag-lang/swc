#global internal
#global namespace Viewers.Archive

using Core, Viewers.Binary

// The most resources listed from one program.
private const ContentsResourceLimit = 20_000_u64

// Maps a whole file for the structure readers. Resources of a large program sit near its end, past
// the prefix the binary viewer reports on.
private func openContentsImage(path: string, image: *BinaryImage) fail
{
    var file = try File.MappedFile.open(path)
    image.fileSize = try file.size()
    if image.fileSize
    {
        image.region = #move try file.mapAll()
        image.bytes  = image.region.bytes()
    }
}

// Puts the file header back in front of a bitmap that was stored without it.
private func bitmapFile(data: [..] const u8)->Array!{u8}
{
    var result: #returntype
    let header = readContentsNumber(data, 0, 4)
    if header < 12 or header > data.count
    {
        return result
    }

    let core   = header == 12
    let bits   = readContentsNumber(data, core ? 10_u64 : 14, 2)
    var colors = bits <= 8 ? 1_u64 << bits : 0
    var masks  = 0_u64
    if not core
    {
        let used        = readContentsNumber(data, 32, 4)
        let compression = readContentsNumber(data, 16, 4)
        colors = used ? Math.min(used, 256) : colors
        masks  = header != 40 ? 0_u64 : (compression == 3 ? 12_u64 : (compression == 6 ? 16_u64 : 0))
    }

    let offset = 14 + header + masks + colors * (core ? 3_u64 : 4)
    result.reserve(14 + data.count)
    result.add(cast([..] const u8, "BM"))
    addNumber(ref result, 14 + data.count, 4)
    addNumber(ref result, 0, 4)
    addNumber(ref result, offset, 4)
    result.add(data)
    return result
}

private func addNumber(result: *Array!{u8}, value, count: u64)
{
    for index in count
    {
        result.add(cast(u8, (value >> (index * 8)) & 0xFF))
    }
}

// Rebuilds the icon or cursor file whose pictures a program keeps as separate resources.
private func iconFile(image: *BinaryImage, resources: *const Array!{PeResource}, group: *const PeResource, cursor: bool)->Array!{u8}
{
    let head  = image.bytes[group.offset until group.offset + group.size]
    let count = Math.min(readContentsNumber(head, 4, 2), group.size >= 6 ? (group.size - 6) / 14 : 0)
    var pictures: Array!{*const PeResource}
    var records:  Array!{u64}
    for index in count
    {
        let record = 6 + index * 14
        let id     = readContentsNumber(head, record + 12, 2)

        // Pictures are shared between groups, and each language can have its own.
        var chosen: maybe *const PeResource
        for ref one in deref resources where one.kind == (cursor ? 1_u32 : 3) and one.id == id
        {
            if not chosen or one.language == group.language
            {
                chosen = one
            }
        }

        if let one = chosen where not cursor or one.size > 4
        {
            pictures.add(one)
            records.add(record)
        }
    }

    var result: #returntype
    if pictures.isEmpty()
    {
        return result
    }

    addNumber(ref result, 0, 2)
    addNumber(ref result, cursor ? 2_u64 : 1, 2)
    addNumber(ref result, pictures.count, 2)
    var offset = 6 + pictures.count * 16
    for one, index in pictures
    {
        let record = records[index]
        if cursor
        {
            // A cursor states its size in words, counting its mask, and keeps its hot spot first.
            let height = readContentsNumber(head, record + 2, 2) / 2
            addNumber(ref result, readContentsNumber(head, record, 2), 1)
            addNumber(ref result, height, 1)
            addNumber(ref result, 0, 2)
            result.add(image.bytes[one.offset until one.offset + 4])
            addNumber(ref result, one.size - 4, 4)
        }
        else
        {
            result.add(head[record until record + 8])
            addNumber(ref result, one.size, 4)
        }

        addNumber(ref result, offset, 4)
        offset += one.size - (cursor ? 4_u64 : 0)
    }

    for one in pictures
    {
        result.add(image.bytes[one.offset + (cursor ? 4_u64 : 0) until one.offset + one.size])
    }

    return result
}

// Lists the resources of a program that are files of their own. Menus, dialogs, strings and
// versions have a meaning only inside it, and stay in the report of the binary viewer.
func collectExecutable(path: string, collector: *ContentsCollector) fail
    where ends collector.entries
{
    var image: BinaryImage
    try openContentsImage(path, ref image)
    if not isPeImage(ref image)
    {
        return
    }

    let resources = peResources(ref image, ContentsResourceLimit)
    for ref one in resources
    {
        let data = image.bytes[one.offset until one.offset + one.size]
        if one.kindName == "MUI"
        {
            // The language table of the program, of no use outside it.
            continue
        }

        let own = one.name.isEmpty() ? Format.toString("%", one.id) : one.name
        switch one.kind
        {
        // Pictures belong to the groups below; the others are parts of the program's interface.
        case 1, 3, 4, 5, 6, 7, 9, 11, 16, 17, 19, 20:
            break

        case 12, 14:
            let cursor = one.kind == 12
            let file   = iconFile(ref image, ref resources, one, cursor)
            collector.offer(cursor ? Format.toString("cursor-%.cur", own) : Format.toString("icon-%.ico", own), file.toSlice())

        case 2:
            let file = bitmapFile(data)
            collector.offer(Format.toString("bitmap-%.bmp", own), file.toSlice())

        case 24:
            collector.offer(Format.toString("manifest-%.xml", own), data)

        case 21, 22:
            collector.offer(Format.toString("cursor-%.ani", own), data)

        case 8:
            collector.offer(contentsName(Format.toString("font-%", own), contentsExtension(data, ".fnt")), data)

        default:
            let page  = one.kind == 23
            let title = Path.extension(own) ? own :
                        contentsName(Format.toString("%-%", page ? "page" : (one.kindName.isEmpty() ? "data" : one.kindName.toLower().toString()), own),
                                     contentsExtension(data, page ? ".html" : ".bin"))
            collector.offer(title, data)
        }

        if collector.done()
        {
            return
        }
    }
}

// Lists the pictures of an Office drawing store. Each is a record: its type and length, one or two
// identifiers, a marker, then the image file.
private func collectOfficePictures(bytes: [..] const u8, collector: *ContentsCollector)
{
    var at = 0_u64
    while at + 25 < bytes.count
    {
        let kind = readContentsNumber(bytes, at + 2, 2)
        let size = readContentsNumber(bytes, at + 4, 4)
        let head = readContentsNumber(bytes, at, 1) & 0x10 ? 33_u64 : 17
        if bytes[at + 3] != 0xF0 or
           (kind != 0xF01D and
            kind != 0xF01E and
            kind != 0xF01F and
            kind != 0xF029 and
            kind != 0xF02A) or
           size <= head or
           size > bytes.count - at - 8
        {
            at += 1
            continue
        }

        let data = bytes[at + 8 + head until at + 8 + size]
        if kind == 0xF01F
        {
            let file = bitmapFile(data)
            collector.offer(Format.toString("image-%.bmp", collector.count + 1), file.toSlice())
        }
        else
        {
            let extension = contentsExtension(data, "")
            if not extension.count
            {
                at += 1
                continue
            }

            collector.offer(contentsName(Format.toString("image-%", collector.count + 1), extension), data)
        }

        if collector.done()
        {
            return
        }

        at += 8 + size
    }
}

// Joins the drawing records of a workbook, which splits them every eight kilobytes.
private func workbookDrawings(bytes: [..] const u8)->Array!{u8}
{
    const Drawing  = 0x00EB_u64
    const Continue = 0x003C_u64
    var result: #returntype
    var drawing = false
    var at      = 0_u64
    while at + 4 <= bytes.count
    {
        let kind = readContentsNumber(bytes, at, 2)
        let size = readContentsNumber(bytes, at + 2, 2)
        if size > bytes.count - at - 4
        {
            break
        }

        drawing = kind == Drawing or (drawing and kind == Continue)
        if drawing
        {
            result.add(bytes[at + 4 until at + 4 + size])
        }

        at += 4 + size
    }

    return result
}

// Lists the pictures of an older Office document, or every stream of an installer.
func collectCompound(path: string, collector: *ContentsCollector) fail
    where ends collector.entries
{
    var image: BinaryImage
    try openContentsImage(path, ref image)
    var directory = try openCompoundFile(ref image)
    let root      = try directory.entryOffset(0)
    let installer = image.guidTextAt(root + 80) == CfbMsiClass
    let slots     = directory.directory.count * (directory.sectorSize / CfbEntrySize)
    for slot in slots
    {
        try Zip.checkArchiveCancellation()
        let id     = cast(u32, slot)
        let offset = try directory.entryOffset(id)
        if image.u8At(offset + 66) != 2
        {
            continue
        }

        let name = try directory.entryName(offset)
        if installer
        {
            let decoded = msiDirectoryAlias(name)
            if decoded.table or Utf8.startsWith(name, "\\u")
            {
                continue
            }

            let size = try directory.streamSize(id)
            if not size
            {
                continue
            }

            // The first bytes name the format, because an installer can hold gigabytes. A dot in a
            // stream name separates a table from its key and says nothing of the format.
            let head  = try directory.readStreamHead(id, 1024)
            let known = contentsExtension(head.toSlice(), Path.extension(decoded.name) ? "" : ".bin")
            let title = Path.hasExtension(decoded.name, known) ? decoded.name : contentsName(decoded.name, known)
            if collector.wants(title, size)
            {
                var bytes = try directory.readStream(id, Zip.previewLimit())
                collector.take(#move bytes)
            }
        }
        else
        {
            switch name.toString()
            {
            case "Pictures", "Data", "WordDocument":
                let data = try directory.readStream(id, Zip.previewLimit())
                collectOfficePictures(data.toSlice(), collector)

            case "Workbook", "Book":
                let data     = try directory.readStream(id, Zip.previewLimit())
                let drawings = workbookDrawings(data.toSlice())
                collectOfficePictures(drawings.toSlice(), collector)
            }
        }

        if collector.done()
        {
            return
        }
    }
}
