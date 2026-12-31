#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

const NoEntry          = 0xFFFF_FFFF_u64
const EndOfChain       = 0xFFFF_FFFE_u64
const FatSector        = 0xFFFF_FFFD_u64
const SectorSize       = 512_u64
const MiniSize         = 64_u64
const MiniCutoff       = 4096_u64
const EntriesPerSector = 4_u64

func put(bytes: [..] u8, offset, size, value: u64)
{
    for index in size
    {
        bytes[offset + index] = cast(u8, (value >> (8 * index)) & 0xFF)
    }
}

func append(bytes: *Array!{u8}, size, value: u64)
{
    for index in size
    {
        bytes.add(cast(u8, (value >> (8 * index)) & 0xFF))
    }
}

func wide(text: string)->Array!{u8}
{
    var result: #returntype
    let units = Utf16.fromUtf8(cast([..] const u8, text))
    for unit in units
    {
        append(ref result, 2, cast(u64, unit))
    }

    return result
}

func ansi(text: string)->Array!{u8}
{
    var result: #returntype
    result.add(cast([..] const u8, text))
    return result
}

// One stream or storage of a generated compound file. `parent` is the directory ID that holds it.
struct Piece
{
    name:    String
    storage: bool
    parent:  u64
    data:    Array!{u8}
}

func sectorAt(index: u64)->u64 => SectorSize * (index + 1)

// Links `length` sectors from `first` in the allocation table held by sector `fat`.
func chain(bytes: [..] u8, fat, first, length: u64)
{
    for step in length
    {
        put(bytes, sectorAt(fat) + (first + step) * 4, 4, step + 1 == length ? EndOfChain : first + step + 1)
    }
}

// Writes the directory entry `id`, with no siblings and no children.
func entry(bytes: [..] u8, id: u64, name: string, kind: u8, start, size: u64)
{
    let at    = sectorAt(id / EntriesPerSector) + (id % EntriesPerSector) * 128
    let units = Utf16.fromUtf8(cast([..] const u8, name))
    for unit, position in units
    {
        put(bytes, at + position * 2, 2, cast(u64, unit))
    }

    put(bytes, at + 64, 2, (units.count + 1) * 2)
    bytes[at + 66] = kind
    bytes[at + 67] = 1
    put(bytes, at + 68, 4, NoEntry)
    put(bytes, at + 72, 4, NoEntry)
    put(bytes, at + 76, 4, NoEntry)
    put(bytes, at + 116, 4, start)
    put(bytes, at + 120, 8, size)
}

// Writes a version 3 compound file: small streams go into the mini stream, large ones into
// regular sectors, and every storage lists its children as one chain of right-hand siblings.
func compoundFile(pieces: [..] Piece)->Array!{u8}
{
    let count        = pieces.count + 1
    var miniStart: Array!{u64}
    var miniTotal    = 0_u64
    var largeSectors = 0_u64
    for piece in pieces
    {
        let size = piece.data.count
        if piece.storage or not size
        {
            miniStart.add(0)
        }
        else if size < MiniCutoff
        {
            miniStart.add(miniTotal)
            miniTotal += (size + MiniSize - 1) / MiniSize
        }
        else
        {
            miniStart.add(largeSectors)
            largeSectors += (size + SectorSize - 1) / SectorSize
        }
    }

    let directorySectors  = (cast(u64, count) + EntriesPerSector - 1) / EntriesPerSector
    let miniFatSectors    = miniTotal ? (miniTotal + 127) / 128 : 0
    let miniStreamSectors = (miniTotal * MiniSize + SectorSize - 1) / SectorSize
    let miniFatFirst      = directorySectors
    let miniStreamFirst   = miniFatFirst + miniFatSectors
    let largeFirst        = miniStreamFirst + miniStreamSectors
    let fatSector         = largeFirst + largeSectors
    let total             = fatSector + 1
    Swag.require(total <= 128)

    var image: Array!{u8}
    image.resize(SectorSize * (total + 1))
    image.fill(0)
    let bytes = image.toSlice()
    put(bytes, 0, 8, 0xE11A_B1A1_E011_CFD0)
    put(bytes, 26, 2, 3)
    put(bytes, 28, 2, 0xFFFE)
    put(bytes, 30, 2, 9)
    put(bytes, 32, 2, 6)
    put(bytes, 44, 4, 1)
    put(bytes, 48, 4, 0)
    put(bytes, 56, 4, MiniCutoff)
    put(bytes, 60, 4, miniFatSectors ? miniFatFirst : EndOfChain)
    put(bytes, 64, 4, miniFatSectors)
    put(bytes, 68, 4, EndOfChain)
    put(bytes, 72, 4, 0)
    for index in 109
    {
        put(bytes, 76 + index * 4, 4, NoEntry)
    }

    put(bytes, 76, 4, fatSector)

    // The allocation table: directory, mini allocation table, mini stream and large streams.
    for index in 128_u32
    {
        put(bytes, sectorAt(fatSector) + index * 4, 4, NoEntry)
    }

    chain(bytes, fatSector, 0, directorySectors)
    if miniFatSectors
    {
        chain(bytes, fatSector, miniFatFirst, miniFatSectors)
    }

    if miniStreamSectors
    {
        chain(bytes, fatSector, miniStreamFirst, miniStreamSectors)
    }

    put(bytes, sectorAt(fatSector) + fatSector * 4, 4, FatSector)

    // The mini allocation table and the mini stream.
    for piece, index in pieces where not piece.storage and piece.data.count and piece.data.count < MiniCutoff
    {
        let sectors = (piece.data.count + MiniSize - 1) / MiniSize
        for step in sectors
        {
            let next = step + 1 == sectors ? EndOfChain : miniStart[index] + step + 1
            put(bytes, sectorAt(miniFatFirst) + (miniStart[index] + step) * 4, 4, next)
        }

        let at = sectorAt(miniStreamFirst) + miniStart[index] * MiniSize
        for byte, position in piece.data
        {
            bytes[at + position] = byte
        }
    }

    // Directory entries: the root, then each piece in order.
    entry(bytes, 0, "Root Entry", 5, miniTotal ? miniStreamFirst : EndOfChain, miniTotal * MiniSize)
    var lastChild: Array!{u64}
    lastChild.resize(count)
    lastChild.fill(NoEntry)
    for piece, index in pieces
    {
        let id    = cast(u64, index) + 1
        let size  = piece.data.count
        let large = size >= MiniCutoff
        let start = piece.storage or not size ? EndOfChain : (large ? largeFirst + miniStart[index] : miniStart[index])
        entry(bytes, id, piece.name, piece.storage ? 1 : 2, start, size)
        if large
        {
            chain(bytes, fatSector, largeFirst + miniStart[index], (size + SectorSize - 1) / SectorSize)
            let at = sectorAt(largeFirst + miniStart[index])
            for byte, position in piece.data
            {
                bytes[at + position] = byte
            }
        }

        let previous = lastChild[piece.parent]
        let parentAt = sectorAt(piece.parent / EntriesPerSector) + (piece.parent % EntriesPerSector) * 128
        if previous == NoEntry
        {
            put(bytes, parentAt + 76, 4, id)
        }
        else
        {
            put(bytes, sectorAt(previous / EntriesPerSector) + (previous % EntriesPerSector) * 128 + 72, 4, id)
        }

        lastChild[piece.parent] = id
    }

    return image
}

// The fixed-size property table of an Outlook storage: a header, then 16 bytes per property.
func propertyTable(header: u64, tags: [..] const u64, values: [..] const u64)->Array!{u8}
{
    var result: Array!{u8}
    result.resize(header)
    result.fill(0)

    for tag, index in tags
    {
        append(ref result, 4, tag)
        append(ref result, 4, 0)
        append(ref result, 8, values[index])
    }

    return result
}

func piece(name: string, parent: u64, data: Array!{u8})->Piece
{
    var result: Piece
    result.name   = name
    result.parent = parent
    result.data   = data
    return result
}

func storage(name: string, parent: u64)->Piece
{
    var result: Piece
    result.name    = name
    result.parent  = parent
    result.storage = true
    return result
}

func filetime(year, month, day, hour, minute, second: u16)->u64
{
    let epoch = Time.Timestamp.fromDateTime({1601, 1, 1})
    let stamp = Time.Timestamp.fromDateTime({year, month, day, hour, minute, second})
    return stamp.ticks - epoch.ticks
}

func rowValue(report: *const Binary.Report, label: string)->String
{
    for ref row in report.rows where row.label == label
    {
        return row.value
    }

    return {}
}

// An Outlook message lists its envelope, plain text, recipients and attachments, and its catalog.
#test
{
    var body: String
    body += "Hello Outlook\r\n"
    for index in 400
    {
        body += Format.toString("Row %\r\n", index)
    }

    // The parent of an entry is its directory ID: the root is 0, then pieces in order from 1.
    var pieces: Array!{Piece}
    pieces.add(piece("__properties_version1.0", 0, propertyTable(32, [0x0039_0040_u64], [filetime(2020, 1, 2, 3, 4, 5)])))
    pieces.add(piece("__substg1.0_001A001E", 0, ansi("IPM.Note")))
    pieces.add(piece("__substg1.0_0037001F", 0, wide("Quarterly report")))
    pieces.add(piece("__substg1.0_0C1A001F", 0, wide("Ada Lovelace")))
    pieces.add(piece("__substg1.0_5D01001F", 0, wide("ada@example.com")))
    pieces.add(piece("__substg1.0_0E04001F", 0, wide("Charles Babbage")))
    pieces.add(piece("__substg1.0_1000001F", 0, wide(body)))
    pieces.add(piece("__substg1.0_10130102", 0, ansi("<p>Hello</p>")))
    pieces.add(storage("__recip_version1.0_#00000000", 0))
    pieces.add(piece("__properties_version1.0", 9, propertyTable(8, [0x0C15_0003_u64], [1])))
    pieces.add(piece("__substg1.0_3001001F", 9, wide("Charles Babbage")))
    pieces.add(piece("__substg1.0_39FE001F", 9, wide("charles@example.com")))
    pieces.add(storage("__attach_version1.0_#00000000", 0))
    pieces.add(piece("__properties_version1.0", 13, propertyTable(8, [0x3705_0003_u64], [1])))
    pieces.add(piece("__substg1.0_3707001F", 13, wide("notes.txt")))
    pieces.add(piece("__substg1.0_370E001F", 13, wide("text/plain")))
    pieces.add(piece("__substg1.0_37010102", 13, ansi("hello world")))
    let image = compoundFile(pieces.toSlice())

    let file = Testing.tempFilePath("scope-outlook-message-", ".msg")
    defer discard catch File.delete(file)
    discard expect File.writeAllBytes(file, image.toSlice())
    var doc: Binary.Document
    Swag.require(doc.open(file) and doc.kind == .Cfb and not doc.image.truncated)

    let texts = Binary.texts()
    Swag.require(doc.report.formatName == texts.msg_Name and doc.report.summary == "Quarterly report")
    Swag.require(rowValue(ref doc.report, texts.msg_Class) == "IPM.Note")
    Swag.require(rowValue(ref doc.report, "From") == "Ada Lovelace <ada@example.com>")
    Swag.require(rowValue(ref doc.report, "To") == "Charles Babbage")
    Swag.require(rowValue(ref doc.report, "Subject") == "Quarterly report")
    let sent = Time.Timestamp.fromDateTime({2020, 1, 2, 3, 4, 5}).toDateTime().toString(.DateTimeIso)
    Swag.require(rowValue(ref doc.report, texts.msg_Sent) == Format.toString("% UTC", sent))

    // The body is longer than the mini stream limit, so it comes from regular sectors.
    Swag.require(rowValue(ref doc.report, "1") == "Hello Outlook" and rowValue(ref doc.report, "2") == "Row 0")
    let report = doc.report.toText()
    Swag.require(Utf8.contains(report, texts.eml_TextClipped))
    Swag.require(Utf8.contains(report, texts.eml_HtmlOmitted))
    Swag.require(Utf8.contains(report, texts.msg_Recipients) and Utf8.contains(report, "charles@example.com"))
    Swag.require(Utf8.contains(report, "notes.txt") and Utf8.contains(report, "text/plain"))
    Swag.require(rowValue(ref doc.report, texts.eml_DecodedSize) == StrConv.toDisplaySize(11))
    Swag.require(doc.report.attachments.count == 1 and doc.report.attachments[0].data.count == 11)
    Swag.require(Utf8.contains(report, texts.cfb_Directory))
}

// A compound file without MAPI properties stays a plain catalog.
#test
{
    var pieces: Array!{Piece}
    pieces.add(piece("Workbook", 0, ansi("not a message")))
    let image = compoundFile(pieces.toSlice())
    let file  = Testing.tempFilePath("scope-outlook-none-", ".msg")
    defer discard catch File.delete(file)
    discard expect File.writeAllBytes(file, image.toSlice())
    var doc: Binary.Document
    Swag.require(doc.open(file) and doc.kind == .Cfb)
    Swag.require(doc.report.formatName != Binary.texts().msg_Name)
    Swag.require(rowValue(ref doc.report, "Workbook") == "13")
}

func tnefAttribute(bytes: *Array!{u8}, level: u8, id: u64, data: [..] const u8)
{
    bytes.add(level)
    append(bytes, 4, id)
    append(bytes, 4, data.count)
    bytes.add(data)
    append(bytes, 2, 0)
}

func tnefText(text: string)->Array!{u8}
{
    var result = ansi(text)
    result.add(0)
    return result
}

// A TNEF stream is read as a message with its envelope, body and attachments.
#test
{
    var props: Array!{u8}
    append(ref props, 4, 1)
    append(ref props, 4, 0x0C1A_001E)
    append(ref props, 4, 1)
    append(ref props, 4, 4)
    props.add(cast([..] const u8, "Ada"))
    props.add(0)

    var stream: Array!{u8}
    append(ref stream, 4, 0x223E_9F78)
    append(ref stream, 2, 0x1234)
    tnefAttribute(ref stream, 1, 0x0007_8008, tnefText("IPM.Note").toSlice())
    tnefAttribute(ref stream, 1, 0x0001_8004, tnefText("Project files").toSlice())
    var date: Array!{u8}
    for value in [2020_u64, 1, 2, 3, 4, 5, 4]
    {
        append(ref date, 2, value)
    }

    tnefAttribute(ref stream, 1, 0x0003_8005, date.toSlice())
    tnefAttribute(ref stream, 1, 0x0002_800C, tnefText("Hello TNEF\r\nSecond line\r\n").toSlice())
    tnefAttribute(ref stream, 1, 0x0006_9003, props.toSlice())
    tnefAttribute(ref stream, 2, 0x0006_9002, ansi("12345678").toSlice())
    tnefAttribute(ref stream, 2, 0x0001_8010, tnefText("report.txt").toSlice())
    tnefAttribute(ref stream, 2, 0x0006_800F, ansi("hello").toSlice())

    // A renamed file is found from its first bytes, and the stream is opened without a name.
    let file = Testing.tempFilePath("scope-tnef-", ".dat")
    defer discard catch File.delete(file)
    discard expect File.writeAllBytes(file, stream.toSlice())
    var doc: Binary.Document
    Swag.require(doc.open(file) and doc.kind == .Tnef and not doc.image.truncated)

    let texts = Binary.texts()
    Swag.require(doc.report.formatName == texts.tnef_Name and doc.report.summary == "Project files")
    Swag.require(rowValue(ref doc.report, texts.msg_Class) == "IPM.Note" and rowValue(ref doc.report, "From") == "Ada")
    Swag.require(rowValue(ref doc.report, texts.msg_Sent) == "2020-01-02 03:04:05")
    Swag.require(rowValue(ref doc.report, "1") == "Hello TNEF" and rowValue(ref doc.report, "2") == "Second line")
    Swag.require(rowValue(ref doc.report, texts.eml_DecodedSize) == StrConv.toDisplaySize(5))
    Swag.require(doc.report.attachments.count == 1 and doc.report.attachments[0].data.count == 5)
    Swag.require(Utf8.contains(doc.report.toText(), "report.txt"))
}

// A TNEF stream that stops inside an attribute is reported as incomplete.
#test
{
    var stream: Array!{u8}
    append(ref stream, 4, 0x223E_9F78)
    append(ref stream, 2, 1)
    tnefAttribute(ref stream, 1, 0x0001_8004, tnefText("Cut short").toSlice())
    stream.resize(stream.count - 6)
    let file = Testing.tempFilePath("scope-tnef-cut-", ".tnef")
    defer discard catch File.delete(file)
    discard expect File.writeAllBytes(file, stream.toSlice())
    var doc: Binary.Document
    Swag.require(doc.open(file) and doc.kind == .Tnef)
    Swag.require(Utf8.contains(doc.report.toText(), Binary.texts().eml_InspectionLimit))
}

// An Apple Mail file is the message after its length line, read like the same `.eml`.
#test
{
    let message = expect File.readAllText(scopeTestFixturePath("eml/sample.eml"))
    var source: String
    source += Format.toString("%\n", message.count)
    source += message
    source += "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict/></plist>\n"
    let file = Testing.tempFilePath("scope-emlx-", ".emlx")
    defer discard catch File.delete(file)
    discard expect File.writeAllText(file, source)

    var doc: Binary.Document
    Swag.require(doc.open(file) and doc.report.formatName == "EMLX")
    let report = doc.report.toText()
    Swag.require(Utf8.contains(report, "Field Desk <field-desk@example.invalid>"))
    Swag.require(Utf8.contains(report, "relevé.csv") and not Utf8.contains(report, "plist"))
    Swag.require(not Utf8.contains(report, Binary.texts().eml_InspectionLimit))

    // A length beyond the file means the message is cut off.
    var cut: String
    cut += Format.toString("%\n", message.count + 4000)
    cut += message
    discard expect File.writeAllText(file, cut)
    var other: Binary.Document
    Swag.require(other.open(file) and other.report.formatName == "EMLX")
    Swag.require(Utf8.contains(other.report.toText(), Binary.texts().eml_InspectionLimit))

    // A first line that is not a count is not an `.emlx` file.
    discard expect File.writeAllText(file, message)
    var plain: Binary.Document
    Swag.require(plain.open(file) and plain.report.formatName != "EMLX")
}

// Outlook and TNEF files open in Binary by default, whatever their name.
#test
{
    var pieces: Array!{Piece}
    pieces.add(piece("__properties_version1.0", 0, propertyTable(32, [0x0039_0040_u64], [filetime(2021, 5, 6, 7, 8, 9)])))
    pieces.add(piece("__substg1.0_0037001F", 0, wide("Routing")))
    let message = compoundFile(pieces.toSlice())

    var stream: Array!{u8}
    append(ref stream, 4, 0x223E_9F78)
    append(ref stream, 2, 7)
    tnefAttribute(ref stream, 1, 0x0001_8004, tnefText("Routing").toSlice())

    var host: Testing.HeadlessHost
    let window = createFramedViewerWindow(ref host, false)
    defer host.shutdown()
    var files: Array!{String}
    defer
    {
        for file in files
        {
            discard catch File.delete(deref file)
        }
    }

    let names = [".msg", ".oft", ".tnef", ".dat"]
    for extension, index in names
    {
        let file = Testing.tempFilePath("scope-mail-route-", extension)
        files.add(file)
        discard expect File.writeAllBytes(file, index < 2 ? message.toSlice() : stream.toSlice())
        window.openFile(file, remember: false)
        completeQueuedViewerFile(ref host, window)
        Swag.require(window.currentView is Binary.Panel, extension)
    }
}
