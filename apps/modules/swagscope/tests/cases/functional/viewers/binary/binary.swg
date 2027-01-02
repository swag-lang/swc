#global private

using Core, Pixel, Gui, Viewers

// Returns the path of one immutable fixture of this test suite.
func binaryFixturePath(name: string)->String => Path.combine(scopeTestFixtureDirectory(), name)

// Total size of the synthesized image. Two sections of one file-alignment unit each, behind a
// header block of the same size.
internal const FixtureSize = 0x800_u64

// Where the synthesized image puts each of its parts. A fixture whose offsets are named is a
// fixture whose assertions can name them too.
const FixturePeAt   = 0x80_u64
internal const FixtureTextAt = 0x400_u64
const FixtureDataAt = 0x600_u64

// Writes `value` as `size` little-endian bytes at `at`.
func poke(bytes: *Array!{u8}, at, value, size: u64)
{
    for index in size
    {
        bytes[at + index] = cast(u8, ((value >> (index * 8)) & 0xFF))
    }
}

// Writes `value` as `size` big-endian bytes at `at`, for the formats written that way round.
func pokeBig(bytes: *Array!{u8}, at, value, size: u64)
{
    for index in size
    {
        bytes[at + index] = cast(u8, ((value >> ((size - 1 - index) * 8)) & 0xFF))
    }
}

// Writes `text` at `at`, leaving the byte after it as the zero the buffer already holds.
func pokeText(bytes: *Array!{u8}, at: u64, text: string)
{
    for index in text.count
    {
        bytes[at + index] = text[index]
    }
}

// Builds a complete, self-consistent PE32+ library: two sections, one export, one import.
//
// A checked-in binary would say nothing about which byte an assertion is reading, and could not be
// changed to probe one field. Every offset here is computed from the same constants the reader
// walks, so a mistake in either shows up as a failing assertion rather than as a silent skip.
internal func buildPeFixture()->Array!{u8}
{
    var bytes: #returntype
    bytes.resize(FixtureSize)

    pokeText(ref bytes, 0, "MZ")
    pokeText(ref bytes, 0x40, "This program cannot be run in DOS mode.$")
    poke(ref bytes, 0x3C, FixturePeAt, 4)

    pokeText(ref bytes, FixturePeAt, "PE")
    let fileAt = FixturePeAt + 4
    poke(ref bytes, fileAt, 0x8664, 2)                // Machine: x64.
    poke(ref bytes, fileAt + 2, 2, 2)                 // NumberOfSections.
    poke(ref bytes, fileAt + 4, 1_600_000_000, 4)     // TimeDateStamp.
    poke(ref bytes, fileAt + 16, 240, 2)              // SizeOfOptionalHeader.
    poke(ref bytes, fileAt + 18, 0x2022, 2)           // EXECUTABLE_IMAGE | LARGE_ADDRESS_AWARE | DLL.

    let optAt = fileAt + 20
    poke(ref bytes, optAt, 0x20B, 2)                  // PE32+.
    poke(ref bytes, optAt + 2, 14, 1)                 // Linker major.
    poke(ref bytes, optAt + 4, 0x200, 4)              // SizeOfCode.
    poke(ref bytes, optAt + 16, 0x1000, 4)            // AddressOfEntryPoint.
    poke(ref bytes, optAt + 20, 0x1000, 4)            // BaseOfCode.
    poke(ref bytes, optAt + 24, 0x180000000, 8)       // ImageBase.
    poke(ref bytes, optAt + 32, 0x1000, 4)            // SectionAlignment.
    poke(ref bytes, optAt + 36, 0x200, 4)             // FileAlignment.
    poke(ref bytes, optAt + 40, 6, 2)                 // OperatingSystemVersion major.
    poke(ref bytes, optAt + 48, 6, 2)                 // SubsystemVersion major.
    poke(ref bytes, optAt + 56, 0x3000, 4)            // SizeOfImage.
    poke(ref bytes, optAt + 60, FixtureTextAt, 4)     // SizeOfHeaders.
    poke(ref bytes, optAt + 68, 3, 2)                 // Subsystem: Windows console.
    poke(ref bytes, optAt + 70, 0x0160, 2)            // DYNAMIC_BASE | NX_COMPAT | HIGH_ENTROPY_VA.
    poke(ref bytes, optAt + 72, 0x100000, 8)          // SizeOfStackReserve.
    poke(ref bytes, optAt + 108, 16, 4)               // NumberOfRvaAndSizes.

    let dirAt = optAt + 112
    poke(ref bytes, dirAt, 0x2000, 4)          // Export directory address.
    poke(ref bytes, dirAt + 4, 0x80, 4)        // Export directory size.
    poke(ref bytes, dirAt + 8, 0x2100, 4)      // Import directory address.
    poke(ref bytes, dirAt + 12, 0x28, 4)       // Import directory size.
    poke(ref bytes, dirAt + 48, 0x2180, 4)     // Debug directory address.
    poke(ref bytes, dirAt + 52, 28, 4)         // Debug directory size.

    let sectionAt = optAt + 240
    pokeText(ref bytes, sectionAt, ".text")
    poke(ref bytes, sectionAt + 8, 0x100, 4)              // VirtualSize.
    poke(ref bytes, sectionAt + 12, 0x1000, 4)            // VirtualAddress.
    poke(ref bytes, sectionAt + 16, 0x200, 4)             // SizeOfRawData.
    poke(ref bytes, sectionAt + 20, FixtureTextAt, 4)     // PointerToRawData.
    poke(ref bytes, sectionAt + 36, 0x60000020, 4)        // CNT_CODE | MEM_EXECUTE | MEM_READ.

    pokeText(ref bytes, sectionAt + 40, ".rdata")
    poke(ref bytes, sectionAt + 48, 0x200, 4)
    poke(ref bytes, sectionAt + 52, 0x2000, 4)
    poke(ref bytes, sectionAt + 56, 0x200, 4)
    poke(ref bytes, sectionAt + 60, FixtureDataAt, 4)
    poke(ref bytes, sectionAt + 76, 0x40000040, 4)     // CNT_INITIALIZED_DATA | MEM_READ.

    // `.rdata` starts at file offset 0x600 and is mapped at 0x2000, so an address in it is its file
    // offset plus 0x1A00.
    poke(ref bytes, FixtureDataAt + 12, 0x2060, 4)     // Export Name.
    poke(ref bytes, FixtureDataAt + 16, 1, 4)          // Export Base.
    poke(ref bytes, FixtureDataAt + 20, 1, 4)          // NumberOfFunctions.
    poke(ref bytes, FixtureDataAt + 24, 1, 4)          // NumberOfNames.
    poke(ref bytes, FixtureDataAt + 28, 0x2028, 4)     // AddressOfFunctions.
    poke(ref bytes, FixtureDataAt + 32, 0x202C, 4)     // AddressOfNames.
    poke(ref bytes, FixtureDataAt + 36, 0x2030, 4)     // AddressOfNameOrdinals.
    poke(ref bytes, FixtureDataAt + 40, 0x1000, 4)     // The one exported address.
    poke(ref bytes, FixtureDataAt + 44, 0x2040, 4)     // Address of its name.
    poke(ref bytes, FixtureDataAt + 48, 0, 2)          // Its ordinal, biased by Base.
    pokeText(ref bytes, FixtureDataAt + 64, "swagExport")
    pokeText(ref bytes, FixtureDataAt + 96, "fixture.dll")

    let importAt = FixtureDataAt + 0x100
    poke(ref bytes, importAt, 0x2120, 4)                  // OriginalFirstThunk.
    poke(ref bytes, importAt + 12, 0x2140, 4)             // Name.
    poke(ref bytes, importAt + 16, 0x2160, 4)             // FirstThunk.
    poke(ref bytes, FixtureDataAt + 0x120, 0x2150, 8)     // One lookup entry, then the zero after it.
    pokeText(ref bytes, FixtureDataAt + 0x140, "KERNEL32.dll")
    poke(ref bytes, FixtureDataAt + 0x150, 7, 2)     // Hint.
    pokeText(ref bytes, FixtureDataAt + 0x152, "ExitProcess")
    poke(ref bytes, FixtureDataAt + 0x160, 0x2150, 8)     // The bound address table.

    // One debug entry pointing at a CodeView record, which is what pairs an image with its symbol
    // file. The four fields between the version and the payload are the ones easiest to misplace,
    // so the fixture carries values that make a shift by one field visible.
    let debugAt = FixtureDataAt + 0x180
    poke(ref bytes, debugAt + 4, 1_600_000_000, 4)     // TimeDateStamp.
    poke(ref bytes, debugAt + 12, 2, 4)                // Type: CODEVIEW.
    poke(ref bytes, debugAt + 16, 36, 4)               // SizeOfData.
    poke(ref bytes, debugAt + 20, 0x21A0, 4)           // AddressOfRawData.
    poke(ref bytes, debugAt + 24, FixtureDataAt + 0x1A0, 4)

    let codeViewAt = FixtureDataAt + 0x1A0
    pokeText(ref bytes, codeViewAt, "RSDS")
    for index in 16
    {
        bytes[codeViewAt + 4 + index] = cast(u8, index + 1)
    }

    poke(ref bytes, codeViewAt + 20, 1, 4)     // Age.
    pokeText(ref bytes, codeViewAt + 24, "fixture.pdb")

    return bytes
}

// Writes `bytes` to a uniquely named temporary file and returns its path.
internal func writeFixture(name: string, bytes: [..] const u8)->String
{
    let prefix   = Format.toString("viewer_binary_%_", name)
    let fileName = Testing.tempFilePath(prefix, ".bin")
    discard expect File.writeAllBytes(fileName, bytes)
    return fileName
}

// Returns the first row carrying `label`, or `null` when the report never wrote one.
func findRow(report: *const Binary.Report, label: string)->maybe *const Binary.Row
{
    for row in report.rows where row.label == label
    {
        return row
    }

    return null
}

func rowValue(report: *const Binary.Report, label: string)->string
{
    let row = findRow(report, label)
    return row ? row.value.toString() : ""
}

func rowDetail(report: *const Binary.Report, label: string)->string
{
    let row = findRow(report, label)
    return row ? row.detail.toString() : ""
}

func fixtureGuid(text: string)->Guid128 => expect Guid128.parse(text)

// A synthesized library is taken apart down to the symbol it imports and the one it exports.
#test
{
    let bytes    = buildPeFixture()
    let fileName = writeFixture("pe", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var doc: Binary.Document
    let documentOpened = doc.open(fileName)
    Swag.require(documentOpened)
    Swag.require(doc.kind == .PeImage)
    Swag.require(doc.report.formatName == "PE32+")
    Swag.require(Utf8.contains(doc.report.summary.toSlice(), "x64"))
    Swag.require(Utf8.contains(doc.report.summary.toSlice(), "DLL"))
    Swag.require(not doc.image.truncated)

    // The header block, read field by field.
    Swag.require(rowDetail(ref doc.report, "Machine") == "x64")
    Swag.require(rowValue(ref doc.report, "NumberOfSections") == "2")
    Swag.require(rowValue(ref doc.report, "AddressOfEntryPoint") == "0x00001000")
    Swag.require(rowValue(ref doc.report, "ImageBase") == "0x0000000180000000")
    Swag.require(rowDetail(ref doc.report, "Subsystem") == "Windows console")
    Swag.require(Utf8.contains(rowDetail(ref doc.report, "DllCharacteristics"), "NX_COMPAT"))
    Swag.require(Utf8.contains(rowDetail(ref doc.report, "Characteristics"), "DLL"))
    Swag.require(Utf8.contains(rowDetail(ref doc.report, "TimeDateStamp"), "2020-09-13"))

    // The two sections, and the one directory each of them carries.
    let text = findRow(ref doc.report, ".text")
    Swag.require(text != null)
    Swag.require(text.offset == FixtureTextAt and text.length == 0x200)
    Swag.require(findRow(ref doc.report, ".rdata") != null)

    let exported = findRow(ref doc.report, "swagExport")
    Swag.require(exported != null)
    Swag.require(exported.value == "ordinal 1")

    let module = findRow(ref doc.report, "KERNEL32.dll")
    Swag.require(module != null)
    Swag.require(module.value == "1 symbol")

    let imported = findRow(ref doc.report, "ExitProcess")
    Swag.require(imported != null)
    Swag.require(imported.detail == "hint 7")

    // The debug entry names the symbol file, and the pair only holds when the identity and the age
    // both match. Reading either from the wrong field would still print something plausible.
    Swag.require(findRow(ref doc.report, "CODEVIEW") != null)
    Swag.require(rowValue(ref doc.report, "Type") == "2")
    Swag.require(rowValue(ref doc.report, "GUID") == "04030201-0605-0807-090A-0B0C0D0E0F10")
    Swag.require(rowValue(ref doc.report, "Age") == "1")
    Swag.require(rowValue(ref doc.report, "PDB") == "fixture.pdb")
}

// The binary view exposes every image in an ICO instead of silently keeping only its largest one.
#test
{
    let fileName = binaryFixturePath("ico/appicon.ico")

    var doc: Binary.Document
    let documentOpened = doc.open(fileName)
    Swag.require(documentOpened)
    Swag.require(doc.kind == .Icon)
    Swag.require(doc.previews.count > 1)
    Swag.require(doc.previews[0].image.isValid())
    Swag.require(rowValue(ref doc.report, "ImageCount") == "9")

    var host: Testing.HeadlessHost
    host.setup(860, 520)
    let commands      = Wnd.create!{Wnd}(ref host.root, {0, 0, 36, 36})
    var viewerSession = openTestViewer(Binary.viewerPlugin(), ref host.root, fileName, actionParent: commands)
    let view          = assume cast(*Binary.Panel, viewerSession.view)
    finishBinaryViewer(ref host, view)
    view.resize(860, 520)
    view.applyLayout()
    view.layoutPreviews()
    Swag.require(view.previewBand != null)
    Swag.require(view.previewBand.children.count == view.doc.previews.count)
    Swag.require(view.list.position.y >= view.previewBand.position.bottom())
    Testing.assertContentFits(view)
}

// Swag Capture's preview role is decoded after SCC deflate, using only the public container contract.
#test
{
    let pngPath = binaryFixturePath("png/appicon.png")
    let png     = expect File.readAllBytes(pngPath)

    let fileName = Testing.tempFilePath("viewer_binary_capture_", ".scc")
    defer discard catch File.delete(fileName)

    var writer: Scc.Writer
    writer.initialize(fixtureGuid("4a67acc2-5930-4e81-81dc-d12675bc6deb"))
    var options: Scc.ChunkOptions
    options.roleId  = fixtureGuid("9b5e375d-e615-4a80-8680-6c7c37f94ceb")
    options.codecId = Scc.deflateCodecId()
    let id = expect writer.addChunk(png.toSlice(), options)
    expect writer.saveAtomic(fileName)

    var doc: Binary.Document
    let documentOpened = doc.open(fileName)
    Swag.require(documentOpened)
    Swag.require(doc.kind == .Scc and doc.previews.count == 1)
    Swag.require(doc.previews[0].label == "Preview" and doc.previews[0].image.isValid())

    var reader: Scc.Reader
    expect reader.initialize(fileName)
    let chunk = unwrap reader.findChunk(id)
    let group = unwrap findRow(ref doc.report, id.toString())
    Swag.require(group.offset == chunk.offset and group.length == chunk.storedSize)
    Swag.require(chunk.decodedSize == png.count and chunk.storedSize != chunk.decodedSize)
    Swag.require(doc.report.rows[doc.report.rowAt(chunk.offset)].label == id.toString())
}

// Both typed Capture payloads and unknown SCC chunks open from Explorer as files of their own.
#test
{
    let path = Testing.tempFilePath("scope-scc-contents-", ".scc")
    defer discard catch File.delete(path)
    let png = expect File.readAllBytes(binaryFixturePath("png/appicon.png"))
    let raw = [7_u8, 3, 0, 5]
    var writer: Scc.Writer
    writer.initialize(fixtureGuid("4a67acc2-5930-4e81-81dc-d12675bc6deb"))
    let id    = expect writer.addChunk(png.toSlice(), {roleId: fixtureGuid("9b5e375d-e615-4a80-8680-6c7c37f94ceb"), codecId: Scc.deflateCodecId()})
    let rawId = expect writer.addChunk(raw, {})
    expect writer.saveAtomic(path)

    var host: Testing.HeadlessHost
    host.setup(920, 680)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.queueFile(path)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentView is Binary.Panel)
    window.sendCommandEvent(ViewerCommands.ExploreContents)
    host.pump()
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    Swag.require(window.isExploring() and explorer.listing.showsContents() and explorer.entries.count == 2)

    for wanted in [id, rawId]
    {
        var index = Swag.U64.Max
        for ref entry, position in explorer.entries where Utf8.contains(entry.name, wanted.toString().toString())
        {
            index = position
            break
        }

        Swag.require(index != Swag.U64.Max)
        openArchiveMember(ref host, explorer, index)
        completeQueuedViewerFile(ref host, window)
        let opened = expect File.readAllBytes(window.currentFile)
        if wanted == id
        {
            Swag.require(window.currentView is Picture.Panel)
            Swag.require(Slice.equals(opened.toSlice(), png.toSlice()))
        }
        else
        {
            Swag.require(window.currentView is Hex.Panel)
            let view = assume cast(*Hex.Panel, window.currentView)
            Swag.require(view.grid.doc.fileSize == 4 and view.grid.doc.byteAt(3) == 5)
        }

        window.openExplorer(path)
        completeExplorer(ref host, explorer)
    }
}

// A byte anywhere in the file maps back onto the innermost structure that covers it.
#test
{
    let bytes    = buildPeFixture()
    let fileName = writeFixture("pe_map", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var doc: Binary.Document
    let documentOpened = doc.open(fileName)
    Swag.require(documentOpened)

    // A hit inside a section's payload lands on that section even though no field was decoded
    // there, because a group carries the range it covers.
    let inText = doc.report.rowAt(FixtureTextAt + 0x40)
    Swag.require(inText != Swag.U64.Max)
    Swag.require(doc.report.rows[inText].label == ".text")

    // A hit on a decoded field lands on the field rather than on the header around it.
    let onMachine = doc.report.rowAt(FixturePeAt + 4)
    Swag.require(onMachine != Swag.U64.Max)
    Swag.require(doc.report.rows[onMachine].label == "Machine")

    Swag.require(doc.report.rowAt(FixtureSize + 16) == Swag.U64.Max)
}

// The whole report leaves as text, one indented line per row.
#test
{
    let bytes    = buildPeFixture()
    let fileName = writeFixture("pe_text", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var doc: Binary.Document
    let documentOpened = doc.open(fileName)
    Swag.require(documentOpened)

    let text = doc.report.toText()
    Swag.require(Utf8.contains(text.toSlice(), "Machine: 0x8664"))
    Swag.require(Utf8.contains(text.toSlice(), "    .text"))
    Swag.require(Utf8.contains(text.toSlice(), "ExitProcess"))
}

// An object file has no image header, and is recognized by the header it does have.
#test
{
    var bytes: Array!{u8}
    bytes.resize(0x100)
    poke(ref bytes, 0, 0x8664, 2)     // Machine.
    poke(ref bytes, 2, 1, 2)          // NumberOfSections.
    poke(ref bytes, 8, 0x60, 4)       // PointerToSymbolTable.
    poke(ref bytes, 12, 1, 4)         // NumberOfSymbols.
    pokeText(ref bytes, 20, ".text")
    poke(ref bytes, 20 + 16, 0x20, 4)     // SizeOfRawData.
    pokeText(ref bytes, 0x60, "main")
    poke(ref bytes, 0x60 + 16, 2, 1)     // Storage class: external.

    let fileName = writeFixture("obj", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var doc: Binary.Document
    let documentOpened = doc.open(fileName)
    Swag.require(documentOpened)
    Swag.require(doc.kind == .CoffObject)
    Swag.require(doc.report.formatName == "COFF")
    Swag.require(rowDetail(ref doc.report, "Machine") == "x64")
    Swag.require(findRow(ref doc.report, ".text") != null)

    let symbol = findRow(ref doc.report, "main")
    Swag.require(symbol != null)
    Swag.require(Utf8.contains(symbol.detail.toSlice(), "EXTERNAL"))
}

// An archive is a directory of members before it is a container of objects.
#test
{
    var bytes: Array!{u8}
    bytes.resize(0x100)
    pokeText(ref bytes, 0, "!<arch>\n")

    // One member of sixteen bytes, with the fixed sixty-byte header every member carries.
    pokeText(ref bytes, 8, "greeting.o      ")
    pokeText(ref bytes, 8 + 16, "1600000000  ")
    pokeText(ref bytes, 8 + 40, "100644  ")
    pokeText(ref bytes, 8 + 48, "16        ")
    pokeText(ref bytes, 8 + 58, "`\n")
    pokeText(ref bytes, 8 + 60, "0123456789abcde")
    bytes.resize(8 + 60 + 16)

    let fileName = writeFixture("lib", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var doc: Binary.Document
    let documentOpened = doc.open(fileName)
    Swag.require(documentOpened)
    Swag.require(doc.kind == .Archive)

    let member = findRow(ref doc.report, "greeting.o")
    Swag.require(member != null)
    Swag.require(member.offset == 68 and member.length == 16)
    Swag.require(Utf8.contains(doc.report.summary.toSlice(), "1 member"))
}

func appendArFixture(bytes: *Array!{u8}, name: string, payload: [..] const u8)->u64
{
    Swag.require(name.count <= 16)
    let at     = bytes.count
    let dataAt = at + 60
    bytes.resize(dataAt)
    for index in at until dataAt
    {
        bytes[index] = ' '
    }

    pokeText(bytes, at, name)
    pokeText(bytes, at + 40, "100644")
    pokeText(bytes, at + 48, Format.toString("%", payload.count))
    pokeText(bytes, at + 58, "`\n")
    bytes.add(payload)
    if payload.count & 1
    {
        bytes.add('\n'_u8)
    }

    return dataAt
}

// GNU long names stop at their delimiter inside the names member, and BSD names come before the
// payload they are counted in.
#test
{
    var bytes: Array!{u8}
    bytes.add("!<arch>\n")
    discard appendArFixture(ref bytes, "//", "first_long_member_name.o/\nsecond_long_member_name.o/\nunterminated")
    discard appendArFixture(ref bytes, "/0", "aaaa")
    discard appendArFixture(ref bytes, "/26", "bbbb")
    discard appendArFixture(ref bytes, "/53", "cccc")
    discard appendArFixture(ref bytes, "/9999", "dddd")

    var object: Array!{u8}
    object.add("bsd.o\0\0\0")
    object.resize(8 + 60)
    poke(ref object, 8, 0x8664, 2)
    poke(ref object, 10, 1, 2)
    let bsdAt     = appendArFixture(ref bytes, "#1/8", object.toSlice())
    let overAt    = appendArFixture(ref bytes, "#1/99", "eeee")
    let followsAt = appendArFixture(ref bytes, "after.o/", "ffff")

    let fileName = writeFixture("archive-names", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var doc: Binary.Document
    Swag.require(doc.open(fileName) and doc.kind == .Archive)
    Swag.require(findRow(ref doc.report, "first_long_member_name.o") != null)
    Swag.require(findRow(ref doc.report, "second_long_member_name.o") != null)
    Swag.require(findRow(ref doc.report, "/53") != null)
    Swag.require(findRow(ref doc.report, "/9999") != null)

    let bsd = unwrap findRow(ref doc.report, "bsd.o")
    Swag.require(bsd.offset == bsdAt + 8 and bsd.length == 60)
    let name = unwrap findRow(ref doc.report, Binary.texts().ar_Name)
    Swag.require(name.offset == bsdAt and name.length == 8 and name.value == "bsd.o")
    let machine = unwrap findRow(ref doc.report, "Machine")
    Swag.require(machine.offset == bsdAt + 8)

    let over  = unwrap findRow(ref doc.report, "#1/99")
    let after = unwrap findRow(ref doc.report, "after.o")
    Swag.require(over.offset == overAt and over.length == 4)
    Swag.require(after.offset == followsAt and after.length == 4)
}

// Memory imports show their limits and leave the following import in place, and a descriptor cannot
// read past its section.
#test
{
    var bytes: Array!{u8}
    bytes.add("\x00asm\x01\x00\x00\x00")

    var body: Array!{u8}
    body.add(4)
    body.add("\x03env\x06memory\x02\x01")
    for value in [0x80_u8, 0x01, 0x80, 0x80, 0x02]
    {
        body.add(value)
    }

    body.add("\x03env\x01e\x04\x00\x05")
    body.add("\x03env\x04open\x02\x00\x02")
    body.add("\x03env\x03cut\x02\x01\x01")

    // The byte after the section would complete the last maximum.
    bytes.add(2)
    bytes.add(cast(u8, body.count))
    let bodyAt = bytes.count
    bytes.add(body.toSlice())
    bytes.add(7)
    bytes.add(0)

    let fileName = writeFixture("wasm-memory", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var doc: Binary.Document
    Swag.require(doc.open(fileName) and doc.kind == .Wasm)
    let memory = unwrap findRow(ref doc.report, "env.memory")
    Swag.require(memory.value == "128 / 32768 pages" and memory.offset == bodyAt + 1)
    let initial = unwrap findRow(ref doc.report, Binary.texts().wasm_Initial)
    Swag.require(initial.offset == bodyAt + 14 and initial.length == 2)
    let maximum = unwrap findRow(ref doc.report, Binary.texts().wasm_Maximum)
    Swag.require(maximum.offset == bodyAt + 16 and maximum.length == 3 and maximum.value == "32768 pages")
    let tag = unwrap findRow(ref doc.report, "env.e")
    Swag.require(tag.detail == "tag")
    let open = unwrap findRow(ref doc.report, "env.open")
    Swag.require(open.value == "2 pages, no maximum")
    let cut = unwrap findRow(ref doc.report, "env.cut")
    Swag.require(cut.value == "")
    Swag.require(findRow(ref doc.report, Binary.texts().wasm_ImportCut) != null)
}

// A code signature range counts from the start of its slice, and one that leaves the slice is noted.
#test
{
    var bytes: Array!{u8}
    bytes.resize(0x300)
    pokeBig(ref bytes, 0, 0xCAFEBABE, 4)
    pokeBig(ref bytes, 4, 2, 4)

    let slices = [0x100_u64, 0x200]
    for sliceAt, index in slices
    {
        let entryAt = 8 + index * 20
        pokeBig(ref bytes, entryAt, 0x01000007, 4)
        pokeBig(ref bytes, entryAt + 8, sliceAt, 4)
        pokeBig(ref bytes, entryAt + 12, 0x100, 4)

        poke(ref bytes, sliceAt, 0xFEEDFACF, 4)
        poke(ref bytes, sliceAt + 4, 0x01000007, 4)
        poke(ref bytes, sliceAt + 16, 1, 4)
        poke(ref bytes, sliceAt + 20, 16, 4)
        poke(ref bytes, sliceAt + 32, 0x1D, 4)
        poke(ref bytes, sliceAt + 36, 16, 4)
        poke(ref bytes, sliceAt + 40, 0x80, 4)
        poke(ref bytes, sliceAt + 44, index ? 0x100 : 0x20, 4)
    }

    let fileName = writeFixture("macho-signature", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var doc: Binary.Document
    Swag.require(doc.open(fileName) and doc.kind == .MachO)
    let offset = unwrap findRow(ref doc.report, "dataoff")
    Swag.require(offset.offset == 0x128 and offset.length == 4)
    let signature = unwrap findRow(ref doc.report, Binary.texts().mo_Signature)
    Swag.require(signature.offset == 0x180 and signature.length == 0x20)

    var ranges: u64
    var notes:  u64
    for row in doc.report.rows
    {
        if row.label == Binary.texts().mo_Signature
        {
            ranges += 1
        }

        if row.label == Binary.texts().mo_SignatureOutside
        {
            notes += 1
        }
    }

    Swag.require(ranges == 1 and notes == 1)
}

// A ZIP64 archive is reported with the sizes and counts of its ZIP64 records, and an impossible
// DOS date is not shown as a date.
#test
{
    let entryAt  = 64_u64
    let extraAt  = entryAt + 46 + 5
    let recordAt = extraAt + 28
    let locator  = recordAt + 56
    let endAt    = locator + 20

    var bytes: Array!{u8}
    bytes.resize(endAt + 22)
    pokeText(ref bytes, 0, "PK\x03\x04")

    poke(ref bytes, entryAt, 0x02014B50, 4)
    poke(ref bytes, entryAt + 14, 0xFFFF, 2)     // Month 15.
    poke(ref bytes, entryAt + 20, 0xFFFF_FFFF, 4)
    poke(ref bytes, entryAt + 24, 0xFFFF_FFFF, 4)
    poke(ref bytes, entryAt + 28, 5, 2)
    poke(ref bytes, entryAt + 30, 28, 2)
    poke(ref bytes, entryAt + 42, 0xFFFF_FFFF, 4)
    pokeText(ref bytes, entryAt + 46, "a.bin")
    poke(ref bytes, extraAt, 1, 2)
    poke(ref bytes, extraAt + 2, 24, 2)
    poke(ref bytes, extraAt + 4, 0x2_0000_0000, 8)     // Uncompressed.
    poke(ref bytes, extraAt + 12, 0x1_0000_0000, 8)    // Compressed.
    poke(ref bytes, extraAt + 20, 0, 8)                // Local offset.

    poke(ref bytes, recordAt, 0x06064B50, 4)
    poke(ref bytes, recordAt + 4, 44, 8)
    poke(ref bytes, recordAt + 24, 1, 8)
    poke(ref bytes, recordAt + 32, 1, 8)
    poke(ref bytes, recordAt + 40, recordAt - entryAt, 8)
    poke(ref bytes, recordAt + 48, entryAt, 8)

    poke(ref bytes, locator, 0x07064B50, 4)
    poke(ref bytes, locator + 8, recordAt, 8)
    poke(ref bytes, locator + 16, 1, 4)

    poke(ref bytes, endAt, 0x06054B50, 4)
    poke(ref bytes, endAt + 8, 0xFFFF, 2)
    poke(ref bytes, endAt + 10, 0xFFFF, 2)
    poke(ref bytes, endAt + 12, 0xFFFF_FFFF, 4)
    poke(ref bytes, endAt + 16, 0xFFFF_FFFF, 4)

    let fileName = writeFixture("zip64", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var doc: Binary.Document
    Swag.require(doc.open(fileName) and doc.kind == .Zip)
    Swag.require(Utf8.contains(doc.report.summary.toSlice(), "1 entry"))
    Swag.require(rowValue(ref doc.report, "TotalEntries") == "1")
    Swag.require(rowValue(ref doc.report, "UncompressedSize") == "0x0000000200000000 (8589934592)")
    Swag.require(rowValue(ref doc.report, "CompressedSize") == "0x0000000100000000 (4294967296)")
    let size = unwrap findRow(ref doc.report, "UncompressedSize")
    Swag.require(size.offset == extraAt + 4 and size.length == 8)
    let directory = unwrap findRow(ref doc.report, "DirectoryOffset")
    Swag.require(directory.offset == recordAt + 48)
    Swag.require(rowValue(ref doc.report, "Modified") == Binary.texts().ui_NotDate)

    // Without its ZIP64 locator, the saturated record is reported as damaged.
    poke(ref bytes, locator, 0, 4)
    let damagedName = writeFixture("zip64-damaged", bytes.toSlice())
    defer discard catch File.delete(damagedName)
    var damaged: Binary.Document
    Swag.require(damaged.open(damagedName) and damaged.kind == .Zip)
    Swag.require(findRow(ref damaged.report, Binary.texts().zip_BadEnd) != null)
}

// AR object fields use the member range. Non-object bytes and a neighboring header provide no COFF facts.
#test
{
    var bytes: Array!{u8}
    bytes.add("!<arch>\n")
    let markerAt = appendArFixture(ref bytes, "debian-binary", "2.0\n")

    var object: Array!{u8}
    object.resize(60)
    poke(ref object, 0, 0x8664, 2)
    poke(ref object, 2, 1, 2)
    poke(ref object, 12, 2, 4)
    let objectAt = appendArFixture(ref bytes, "member.obj", object.toSlice())

    var import: Array!{u8}
    import.resize(20)
    poke(ref import, 2, 0xFFFF, 2)
    poke(ref import, 6, 0x8664, 2)
    poke(ref import, 12, 18, 4)
    import.add("sample\0sample.dll\0")
    let importAt = appendArFixture(ref bytes, "sample.imp", import.toSlice())

    // The symbol fits while the unterminated DLL name ends at this member's boundary.
    import.resize(20)
    import.add("symbol\0clipped")
    let clippedAt = appendArFixture(ref bytes, "clipped.imp", import.toSlice())
    discard appendArFixture(ref bytes, "control.tar.xz", "compressed data")

    let fileName = writeFixture("archive-member-coff", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var doc: Binary.Document
    Swag.require(doc.open(fileName) and doc.kind == .Archive)
    let marker = unwrap findRow(ref doc.report, "debian-binary")
    Swag.require(marker.offset == markerAt and marker.length == 4)
    Swag.require(findRow(ref doc.report, "control.tar.xz") != null)
    let sections = unwrap findRow(ref doc.report, "NumberOfSections")
    let symbols  = unwrap findRow(ref doc.report, "NumberOfSymbols")
    Swag.require(sections.offset == objectAt + 2 and symbols.offset == objectAt + 12)

    var machineRows: u64
    var libraryRows: u64
    for row in doc.report.rows
    {
        if row.label == "Machine"
        {
            Swag.require(row.offset == objectAt or row.offset == importAt + 6 or row.offset == clippedAt + 6)
            machineRows += 1
        }

        if row.label == Binary.texts().ar_ImportDll
        {
            Swag.require(row.offset == importAt + 27 and row.value == "sample.dll")
            libraryRows += 1
        }
    }

    Swag.require(machineRows == 3 and libraryRows == 1)
}

// A container written by the standard writer is read back through its own reader.
#test
{
    let fileName = Testing.tempFilePath("viewer_binary_scc_", ".scc")
    defer discard catch File.delete(fileName)

    var writer: Scc.Writer
    writer.initialize(Guid128.random())
    writer.manifest().name = "fixture container"
    writer.manifest().tags.add("probe")

    let knownType   = fixtureGuid("4d9b85e3-f2ec-4b30-81a9-4d7f6ca7fefa")
    let knownRole   = fixtureGuid("6e677ece-9001-44bf-94cd-6721bdd7c339")
    let unknownType = fixtureGuid("f6911165-8018-41dd-bf25-091be468d65a")
    let unknownRole = fixtureGuid("4f429fc4-b98c-49dd-a310-0cb65e87fda8")
    let payload     = [1_u8, 2, 3, 4, 5, 6, 7, 8]

    // SwagScope can inspect a type it does not understand from the SCC directory without decoding
    // or rejecting its payload. The other chunk uses the capture model type and remains listed too.
    var knownOptions: Scc.ChunkOptions
    knownOptions.typeId = knownType
    knownOptions.roleId = knownRole
    let knownId = expect writer.addChunk(payload, knownOptions)

    var unknownOptions: Scc.ChunkOptions
    unknownOptions.typeId = unknownType
    unknownOptions.roleId = unknownRole
    let unknownId = expect writer.addChunk(payload, unknownOptions)
    expect writer.saveAtomic(fileName)

    var doc: Binary.Document
    let documentOpened = doc.open(fileName)
    Swag.require(documentOpened)
    Swag.require(doc.kind == .Scc)
    Swag.require(doc.report.formatName == "SCC")
    Swag.require(Utf8.contains(doc.report.summary.toSlice(), "2 chunks"))
    Swag.require(rowValue(ref doc.report, "FormatMajor") == Format.toString("%", Scc.FormatMajor))
    Swag.require(rowValue(ref doc.report, Binary.texts().scc_Manifest) == "fixture container")
    Swag.require(rowValue(ref doc.report, "StoredSize") == "0x0000000000000008 (8)")
    Swag.require(rowValue(ref doc.report, Binary.texts().scc_Tags) == "probe")

    var foundKnown   = false
    var foundUnknown = false
    for row in doc.report.rows
    {
        if row.label == "TypeId" and row.value == knownType.toString()
        {
            foundKnown = true
        }
        else if row.label == "TypeId" and row.value == unknownType.toString()
        {
            foundUnknown = true
        }
    }

    Swag.require(foundKnown and foundUnknown)
    var reader: Scc.Reader
    expect reader.initialize(fileName)
    for id in [knownId, unknownId]
    {
        let chunk = unwrap reader.findChunk(id)
        let group = unwrap findRow(ref doc.report, id.toString())
        Swag.require(group.offset == chunk.offset and group.length == chunk.storedSize)
        Swag.require(doc.report.rows[doc.report.rowAt(chunk.offset)].label == group.label)
        Swag.require(doc.report.rows[doc.report.rowAt(chunk.offset + chunk.storedSize - 1)].label == group.label)
    }

    for row in doc.report.rows where row.label == "Offset" or row.label == "StoredSize" or row.label == "DecodedSize"
    {
        Swag.require(row.offset == Swag.U64.Max and row.length == 0)
    }
}

// A Mach-O image is read down to the segment it maps and the library it needs.
#test
{
    var bytes: Array!{u8}
    bytes.resize(0x200)

    let segmentSize = 72 + 80_u64
    let dylibSize   = 56_u64
    poke(ref bytes, 0, 0xFEEDFACF, 4)      // MH_MAGIC_64.
    poke(ref bytes, 4, 0x01000007, 4)      // cputype: x86-64.
    poke(ref bytes, 12, 2, 4)              // filetype: MH_EXECUTE.
    poke(ref bytes, 16, 2, 4)              // ncmds.
    poke(ref bytes, 20, segmentSize + dylibSize, 4)     // sizeofcmds.
    poke(ref bytes, 24, 0x00200085, 4)     // NOUNDEFS | DYLDLINK | TWOLEVEL | PIE.

    let segmentAt = 32_u64
    poke(ref bytes, segmentAt, 0x19, 4)     // LC_SEGMENT_64.
    poke(ref bytes, segmentAt + 4, segmentSize, 4)
    pokeText(ref bytes, segmentAt + 8, "__TEXT")
    poke(ref bytes, segmentAt + 24, 0x100000000, 8)     // vmaddr.
    poke(ref bytes, segmentAt + 32, 0x1000, 8)          // vmsize.
    poke(ref bytes, segmentAt + 48, 0x1000, 8)          // filesize.
    poke(ref bytes, segmentAt + 56, 5, 4)               // maxprot: READ | EXECUTE.
    poke(ref bytes, segmentAt + 60, 5, 4)               // initprot.
    poke(ref bytes, segmentAt + 64, 1, 4)               // nsects.

    let sectionAt = segmentAt + 72
    pokeText(ref bytes, sectionAt, "__text")
    pokeText(ref bytes, sectionAt + 16, "__TEXT")
    poke(ref bytes, sectionAt + 32, 0x100000F00, 8)     // addr.
    poke(ref bytes, sectionAt + 40, 0x40, 8)            // size.
    poke(ref bytes, sectionAt + 48, 0xF00, 4)           // offset.
    poke(ref bytes, sectionAt + 64, 0x80000400, 4)      // flags.

    let dylibAt = segmentAt + segmentSize
    poke(ref bytes, dylibAt, 0x0C, 4)     // LC_LOAD_DYLIB.
    poke(ref bytes, dylibAt + 4, dylibSize, 4)
    poke(ref bytes, dylibAt + 8, 24, 4)     // Offset of the name inside the command.
    poke(ref bytes, dylibAt + 16, 0x00010203, 4)     // current_version 1.2.3.
    pokeText(ref bytes, dylibAt + 24, "/usr/lib/libSystem.B.dylib")

    let fileName = writeFixture("macho", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var doc: Binary.Document
    let documentOpened = doc.open(fileName)
    Swag.require(documentOpened)
    Swag.require(doc.kind == .MachO)
    Swag.require(doc.report.formatName == "Mach-O 64")
    Swag.require(Utf8.contains(doc.report.summary.toSlice(), "x86-64"))
    Swag.require(Utf8.contains(doc.report.summary.toSlice(), "MH_EXECUTE"))
    Swag.require(Utf8.contains(rowDetail(ref doc.report, "flags"), "PIE"))

    let segment = findRow(ref doc.report, "segname")
    Swag.require(segment != null)
    Swag.require(segment.value == "__TEXT")
    Swag.require(Utf8.contains(segment.detail.toSlice(), "EXECUTE"))

    let section = findRow(ref doc.report, "__text")
    Swag.require(section != null)
    Swag.require(section.offset == 0xF00 and section.length == 0x40)

    let library = findRow(ref doc.report, "name")
    Swag.require(library != null)
    Swag.require(library.value == "/usr/lib/libSystem.B.dylib")
    Swag.require(rowValue(ref doc.report, "current_version") == "1.2.3")
    Swag.require(findRow(ref doc.report, Binary.texts().shr_Libraries) != null)
}

// A locally compiled field-station ELF exercises a real linker layout and dynamic runtime table.
#test
{
    var doc: Binary.Document
    Swag.require(doc.open(binaryFixturePath("elf/field-station.elf")))
    Swag.require(doc.kind == .Elf and doc.report.formatName == "ELF64")
    Swag.require(Utf8.contains(doc.report.summary.toSlice(), "ET_DYN") and
                 Utf8.contains(doc.report.summary.toSlice(), "x86-64"))
    Swag.require(findRow(ref doc.report, "PT_LOAD") != null)
    Swag.require(findRow(ref doc.report, "PT_INTERP") != null)
    Swag.require(findRow(ref doc.report, "DT_NEEDED") != null)
    Swag.require(findRow(ref doc.report, ".text") != null)

    let flags = unwrap findRow(ref doc.report, "DT_FLAGS_1")
    let isa   = unwrap findRow(ref doc.report, Binary.texts().elf_X86IsaNeeded)
    Swag.require(flags.detail == "PIE" and flags.length == 8 and doc.image.u64At(flags.offset) == 0x0800_0000)
    Swag.require(isa.detail == "x86-64-baseline" and isa.length == 4 and doc.image.u32At(isa.offset) == 1)

    // The GNU property cannot borrow bytes from the next ELF section.
    var clipped = expect File.readAllBytes(binaryFixturePath("elf/field-station.elf"))
    poke(ref clipped, isa.offset - 20, 0xFFFF_FFFF, 4)
    let fileName = writeFixture("elf_short_property", clipped.toSlice())
    defer discard catch File.delete(fileName)
    var malformed: Binary.Document
    Swag.require(malformed.open(fileName) and malformed.kind == .Elf)
    Swag.require(findRow(ref malformed.report, Binary.texts().elf_X86IsaNeeded) == null)
    Swag.require(findRow(ref malformed.report, "DT_FLAGS_1") != null)
}

// A ZIP archive is read through the index it keeps of itself, without decompressing anything.
#test
{
    let entryAt = 51_u64
    let endAt   = 106_u64

    var bytes: Array!{u8}
    bytes.resize(128)

    pokeText(ref bytes, 0, "PK\x03\x04")
    pokeText(ref bytes, 30, "hello.txt")
    pokeText(ref bytes, 39, "hello world!")

    pokeText(ref bytes, entryAt, "PK\x01\x02")
    poke(ref bytes, entryAt + 10, 0, 2)         // Method: store.
    poke(ref bytes, entryAt + 12, 25536, 2)     // 12:30:00.
    poke(ref bytes, entryAt + 14, 20687, 2)     // 2020-06-15.
    poke(ref bytes, entryAt + 16, 0x1C291CA3, 4)
    poke(ref bytes, entryAt + 20, 12, 4)     // CompressedSize.
    poke(ref bytes, entryAt + 24, 12, 4)     // UncompressedSize.
    poke(ref bytes, entryAt + 28, 9, 2)      // NameLength.
    pokeText(ref bytes, entryAt + 46, "hello.txt")

    pokeText(ref bytes, endAt, "PK\x05\x06")
    poke(ref bytes, endAt + 8, 1, 2)            // Entries on this disk.
    poke(ref bytes, endAt + 10, 1, 2)           // Total entries.
    poke(ref bytes, endAt + 12, 55, 4)          // DirectorySize.
    poke(ref bytes, endAt + 16, entryAt, 4)     // DirectoryOffset.

    let fileName = writeFixture("zip", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var doc: Binary.Document
    let documentOpened = doc.open(fileName)
    Swag.require(documentOpened)
    Swag.require(doc.kind == .Zip)
    Swag.require(doc.report.formatName == "ZIP")
    Swag.require(Utf8.contains(doc.report.summary.toSlice(), "1 entry"))

    let entry = findRow(ref doc.report, "hello.txt")
    Swag.require(entry != null)
    Swag.require(entry.detail == "store")
    Swag.require(rowValue(ref doc.report, "Modified") == "2020-06-15 12:30:00")
    Swag.require(rowValue(ref doc.report, "UncompressedSize") == "0x0000000C (12)")
    Swag.require(rowValue(ref doc.report, "TotalEntries") == "1")
}

// A WebAssembly module is a chain of sections, and the two that name things are decoded.
#test
{
    var bytes: Array!{u8}
    bytes.resize(64)

    pokeText(ref bytes, 0, "\0asm")
    poke(ref bytes, 4, 1, 4)

    // One import of `env.puts`, then one export of `memory`.
    poke(ref bytes, 8, 2, 1)
    poke(ref bytes, 9, 12, 1)
    poke(ref bytes, 10, 1, 1)
    poke(ref bytes, 11, 3, 1)
    pokeText(ref bytes, 12, "env")
    poke(ref bytes, 15, 4, 1)
    pokeText(ref bytes, 16, "puts")
    poke(ref bytes, 20, 0, 1)
    poke(ref bytes, 21, 0, 1)

    poke(ref bytes, 22, 7, 1)
    poke(ref bytes, 23, 10, 1)
    poke(ref bytes, 24, 1, 1)
    poke(ref bytes, 25, 6, 1)
    pokeText(ref bytes, 26, "memory")
    poke(ref bytes, 32, 2, 1)
    poke(ref bytes, 33, 0, 1)
    bytes.resize(34)

    let fileName = writeFixture("wasm", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var doc: Binary.Document
    let documentOpened = doc.open(fileName)
    Swag.require(documentOpened)
    Swag.require(doc.kind == .Wasm)
    Swag.require(Utf8.contains(doc.report.summary.toSlice(), "2 sections"))
    Swag.require(findRow(ref doc.report, "import") != null)
    Swag.require(findRow(ref doc.report, "export") != null)

    let imported = findRow(ref doc.report, "env.puts")
    Swag.require(imported != null)
    Swag.require(imported.detail == Binary.texts().wasm_Function)

    let exported = findRow(ref doc.report, "memory")
    Swag.require(exported != null)
    Swag.require(exported.detail == Binary.texts().wasm_Memory)
}

// A RIFF container is one chunk chain, and the header chunks inside it are read as headers.
#test
{
    var bytes: Array!{u8}
    bytes.resize(52)

    pokeText(ref bytes, 0, "RIFF")
    poke(ref bytes, 4, 44, 4)
    pokeText(ref bytes, 8, "WAVE")

    pokeText(ref bytes, 12, "fmt ")
    poke(ref bytes, 16, 16, 4)
    poke(ref bytes, 20, 1, 2)         // PCM.
    poke(ref bytes, 22, 2, 2)         // Channels.
    poke(ref bytes, 24, 44100, 4)     // Sample rate.
    poke(ref bytes, 28, 176400, 4)
    poke(ref bytes, 32, 4, 2)
    poke(ref bytes, 34, 16, 2)     // Bits per sample.

    pokeText(ref bytes, 36, "data")
    poke(ref bytes, 40, 8, 4)

    let fileName = writeFixture("riff", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var doc: Binary.Document
    let documentOpened = doc.open(fileName)
    Swag.require(documentOpened)
    Swag.require(doc.kind == .Riff)
    Swag.require(doc.report.formatName == "RIFF WAVE")
    Swag.require(Utf8.contains(doc.report.summary.toSlice(), "2 chunks"))
    Swag.require(rowDetail(ref doc.report, "wFormatTag") == "PCM")
    Swag.require(rowValue(ref doc.report, "nChannels") == "2")
    Swag.require(rowValue(ref doc.report, "nSamplesPerSec") == "44100")

    let data = findRow(ref doc.report, "data")
    Swag.require(data != null)
    Swag.require(data.offset == 44 and data.length == 8)
}

// A short LIST payload must not borrow its form from the following chunk.
#test
{
    var bytes: Array!{u8}
    bytes.resize(32)

    pokeText(ref bytes, 0, "RIFF")
    poke(ref bytes, 4, 24, 4)
    pokeText(ref bytes, 8, "WAVE")
    pokeText(ref bytes, 12, "LIST")
    poke(ref bytes, 16, 2, 4)
    pokeText(ref bytes, 20, "AB")
    pokeText(ref bytes, 22, "data")
    poke(ref bytes, 26, 2, 4)
    pokeText(ref bytes, 30, "xy")

    let fileName = writeFixture("riff-short-list", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var doc: Binary.Document
    Swag.require(doc.open(fileName))
    Swag.require(rowValue(ref doc.report, "LIST") == StrConv.toDisplaySize(2))
    let data = findRow(ref doc.report, "data")
    Swag.require(data != null and data.offset == 30 and data.length == 2)
}

// A chunk can claim only bytes inside its RIFF parent in either byte order.
#test
{
    for signature in ["RIFF", "RIFX"]
    {
        var bytes: Array!{u8}
        bytes.resize(52)
        pokeText(ref bytes, 0, signature)
        pokeText(ref bytes, 8, "WAVE")
        pokeText(ref bytes, 12, "LIST")
        pokeText(ref bytes, 20, "INFO")
        pokeText(ref bytes, 24, "INAM")
        pokeText(ref bytes, 32, "abc")
        pokeText(ref bytes, 36, "data")
        let sizeOffsets = [4_u64, 16, 28, 40]
        for size, index in [40_u64, 16, 3, 8]
        {
            if signature == "RIFX"
            {
                pokeBig(ref bytes, sizeOffsets[index], size, 4)
            }
            else
            {
                poke(ref bytes, sizeOffsets[index], size, 4)
            }
        }

        let fileName = writeFixture("riff_parent_range", bytes.toSlice())
        defer discard catch File.delete(fileName)
        var doc: Binary.Document
        Swag.require(doc.open(fileName))

        let container = unwrap findRow(ref doc.report, Binary.texts().riff_Container)
        let list      = unwrap findRow(ref doc.report, "LIST")
        let name      = unwrap findRow(ref doc.report, "INAM")
        Swag.require(container.offset == 0 and container.length == 48, signature)
        Swag.require(list.offset == 20 and list.length == 16)
        Swag.require(name.offset == 32 and name.length == 3)
        Swag.require(doc.report.rows[doc.report.rowAt(34)].label == Binary.texts().fld_Text)
        Swag.require(doc.report.rows[doc.report.rowAt(35)].label == Binary.texts().riff_Chunks)
        Swag.require(findRow(ref doc.report, "data") == null)
        Swag.require(doc.report.rows[doc.report.rowAt(50)].label == Binary.texts().rep_File)
    }
}

// The form has a range only when the complete identifier lies in the declared parent.
#test
{
    var bytes: Array!{u8}
    bytes.resize(12)
    pokeText(ref bytes, 0, "RIFF")
    poke(ref bytes, 4, 2, 4)
    pokeText(ref bytes, 8, "WAVE")

    let fileName = writeFixture("riff_short_parent", bytes.toSlice())
    defer discard catch File.delete(fileName)
    var doc: Binary.Document
    Swag.require(doc.open(fileName))
    let container = unwrap findRow(ref doc.report, Binary.texts().riff_Container)
    Swag.require(container.length == 10)
    Swag.require(findRow(ref doc.report, Binary.texts().riff_Form) == null)
}

// A Standard MIDI File exposes its timing, track metadata, and running-status channel events.
#test
{
    var bytes: Array!{u8}
    bytes.resize(22)

    pokeText(ref bytes, 0, "MThd")
    pokeBig(ref bytes, 4, 6, 4)
    pokeBig(ref bytes, 8, 1, 2)        // Format 1.
    pokeBig(ref bytes, 10, 1, 2)       // One track.
    pokeBig(ref bytes, 12, 480, 2)     // Ticks per quarter note.
    pokeText(ref bytes, 14, "MTrk")

    const Track = [0_u8, 0xFF, 0x03, 5, 'P'_u8, 'i'_u8, 'a'_u8, 'n'_u8, 'o'_u8,
                   0, 0xFF, 0x51, 3, 0x07, 0xA1, 0x20,
                   0, 0xFF, 0x58, 4, 4, 2, 24, 8,
                   0, 0xFF, 0x59, 2, 0xFD, 1,
                   0, 0xF0, 3, 1, 2, 0xF7,
                   0, 0xC0, 40,
                   0, 0x90, 60, 96,
                   0x83, 0x60, 60, 0,
                   0, 0xFF, 0x2F, 0]
    pokeBig(ref bytes, 18, Track.count, 4)
    bytes.add(Track)

    let fileName = writeFixture("midi", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var doc: Binary.Document
    let documentOpened = doc.open(fileName)
    Swag.require(documentOpened)
    Swag.require(doc.kind == .Midi)
    Swag.require(doc.report.formatName == Binary.texts().midi_File)
    Swag.require(rowDetail(ref doc.report, "Division") == "480 ticks per quarter note")
    Swag.require(rowValue(ref doc.report, "Sequence/Track Name") == "Piano")
    Swag.require(rowValue(ref doc.report, "Set Tempo") == "120 BPM")
    Swag.require(rowValue(ref doc.report, "Time Signature") == "4/4")
    Swag.require(rowValue(ref doc.report, "Key Signature") == "E-flat minor")
    Swag.require(findRow(ref doc.report, "System Exclusive") != null)
    Swag.require(rowValue(ref doc.report, "Program Change") == "40")

    let note = findRow(ref doc.report, "Note On")
    Swag.require(note != null and note.value == "60 · velocity 96")
    Swag.require(Utf8.contains(doc.report.summary.toSlice(), "9 events"))
    Swag.require(not doc.image.truncated)
}

// A font is read through the directory of tables it is assembled from.
#test
{
    let headAt = 44_u64
    let nameAt = 100_u64

    var bytes: Array!{u8}
    bytes.resize(128)

    pokeBig(ref bytes, 0, 0x00010000, 4)
    pokeBig(ref bytes, 4, 2, 2)     // numTables.

    pokeText(ref bytes, 12, "head")
    pokeBig(ref bytes, 20, headAt, 4)
    pokeBig(ref bytes, 24, 54, 4)
    pokeText(ref bytes, 28, "name")
    pokeBig(ref bytes, 36, nameAt, 4)
    pokeBig(ref bytes, 40, 26, 4)

    pokeBig(ref bytes, headAt + 18, 2048, 2)     // unitsPerEm.

    pokeBig(ref bytes, nameAt + 2, 1, 2)      // One naming record.
    pokeBig(ref bytes, nameAt + 4, 18, 2)     // Where the strings begin.
    pokeBig(ref bytes, nameAt + 6, 1, 2)      // Platform: Macintosh, so the name is one byte per letter.
    pokeBig(ref bytes, nameAt + 12, 1, 2)     // nameID: family.
    pokeBig(ref bytes, nameAt + 14, 7, 2)     // Length.
    pokeBig(ref bytes, nameAt + 16, 0, 2)     // Offset within the strings.
    pokeText(ref bytes, nameAt + 18, "Fixtura")

    let fileName = writeFixture("font", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var doc: Binary.Document
    let documentOpened = doc.open(fileName)
    Swag.require(documentOpened)
    Swag.require(doc.kind == .Font)
    Swag.require(Utf8.contains(doc.report.summary.toSlice(), "Fixtura"))
    Swag.require(rowValue(ref doc.report, Binary.texts().font_UnitsPerEm) == "2048")
    Swag.require(rowValue(ref doc.report, Binary.texts().font_Family) == "Fixtura")

    let table = findRow(ref doc.report, "head")
    Swag.require(table != null)
    Swag.require(table.offset == headAt and table.length == 54)
}

// A file no reader claims is still named, measured, and weighed.
#test
{
    var bytes: Array!{u8}
    bytes.resize(64)
    pokeText(ref bytes, 0, "GIF89a")

    let fileName = writeFixture("gif", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var doc: Binary.Document
    let documentOpened = doc.open(fileName)
    Swag.require(documentOpened)
    Swag.require(doc.kind == .Unknown)
    Swag.require(doc.report.formatName == "GIF image")
    Swag.require(doc.image.region.isOpen() and doc.image.bytes.count == bytes.count)

    // A run of zeros carries no information at all, and the reading says so.
    let entropy = findRow(ref doc.report, Binary.texts().rep_Entropy)
    Swag.require(entropy != null)
    Swag.require(entropy.detail == Binary.texts().rep_EntropyLow)
    Swag.require(findRow(ref doc.report, Binary.texts().rep_FirstBytes) != null)
}

// A signature is compared byte for byte, those above 0x7F included.
#test
{
    var bytes: Array!{u8}
    bytes.resize(32)
    for value, index in [0xFF_u8, 0xD8, 0xFF]
    {
        bytes[index] = value
    }

    let fileName = writeFixture("jpg", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var doc: Binary.Document
    Swag.require(doc.open(fileName) and doc.report.formatName == "JPEG image")
}

// A PNG is read as its chunk chain: each chunk a structure of its own, the image header decoded.
#test
{
    let fileName = scopeTestFixturePath("png/title.png")

    var doc: Binary.Document
    Swag.require(doc.open(fileName) and doc.kind == .Png and doc.image.bigEndian)
    Swag.require(doc.report.formatName == "PNG" and Utf8.contains(doc.report.summary.toSlice(), "5000 × 367"))

    let header = findRow(ref doc.report, "IHDR")
    Swag.require(header != null and header.offset == 8 and header.length == 25)
    Swag.require(rowValue(ref doc.report, "Width") == "5000" and rowValue(ref doc.report, "Colour type") == "6")
    Swag.require(findRow(ref doc.report, "IEND") != null and findRow(ref doc.report, Binary.texts().png_Malformed) == null)
}

// PNG fields and chunk descriptions are rebuilt in French for an open report.
#test
{
    var host: Testing.HeadlessHost
    host.setup(1100, 640)
    let view = binaryTestViewer(ref host, scopeTestFixturePath("png/title.png"), 1100, 600)
    defer expect host.app.setLanguage(ReferenceLanguage)
    Swag.require(rowDetail(ref view.doc.report, "IHDR") == "image header")
    Swag.require(rowValue(ref view.doc.report, "Width") == "5000")

    expect host.app.setLanguage("fr")
    finishBinaryViewer(ref host, view)
    Swag.require(rowDetail(ref view.doc.report, "IHDR") == "en-tête de l’image")
    Swag.require(rowValue(ref view.doc.report, "Largeur") == "5000")
}

// A file the reader cannot open crosses the viewer boundary without a local error view.
#test
{
    var doc: Binary.Document
    let documentOpened = doc.open("this-file-does-not-exist.bin")
    Swag.require(not documentOpened)
    Swag.require(not doc.image.failureReason.isEmpty())

    var host: Testing.HeadlessHost
    host.setup(640, 420)
    var result = openTestViewer(Binary.viewerPlugin(), ref host.root, "this-file-does-not-exist.bin", commandParent: ref host.root, actionParent: ref host.root)
    Swag.require(result.view != null and
                 result.actions == null and
                 result.commands != null and
                 result.collectMatches != null and
                 result.isLoading != null)
    let view = assume cast(*Binary.Panel, result.view)
    finishBinaryViewer(ref host, view)
    Swag.require(not view.failureReason.isEmpty())
}

internal func binaryCellText(line: *ListLine, column: Binary.Column)->String => line.itemAt(cast(u32, column)).name.text

// What leaves through the clipboard is the report a reader is looking at.
#test
{
    if not Clipboard.isFake()
    {
        return
    }

    let bytes    = buildPeFixture()
    let fileName = writeFixture("pe_copy", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(1100, 640)

    let view = binaryTestViewer(ref host, fileName, 1100, 600)

    // A copy replaces whatever the clipboard held, a picture included, so pasting gives the text.
    Clipboard.addImage(Image.create(4, 4, .RGB8))
    view.copyReport()
    let all = Clipboard.getString()
    Swag.require(Utf8.contains(all.toSlice(), "swagExport") and not Clipboard.hasImage())

    view.setExpandedAll(true)
    let revealed = view.revealOffset(FixtureTextAt)
    Swag.require(revealed)
    Clipboard.addImage(Image.create(4, 4, .RGB8))
    view.copySelectedLine()
    let one = Clipboard.getString()
    Swag.require(Utf8.contains(one.toSlice(), ".text") and not Clipboard.hasImage())
    Swag.require(not Utf8.contains(one.toSlice(), "swagExport"))

    // The lens offers the same copies as the context menu.
    discard catch Clipboard.resetFake()
    var results: Lens.Results
    var entries = Viewer.LensEntries.create(ref results, "Binary", host.theme)
    view.describeLens(ref entries)
    var copies = 0
    for ref entry in results.sections[0]!.entries
    {
        if entry.title == Binary.texts().ui_MenuBack
        {
            Swag.require(entry.shortcut == Input.formatKeyShortcut(.Alt, .Left), "the lens teaches the key of the context menu")
        }

        if entry.title != Binary.texts().ui_MenuCopyAll
        {
            continue
        }

        entry.run!()
        copies += 1
    }

    Swag.require(copies == 1 and Utf8.contains(Clipboard.getString().toSlice(), "swagExport"))
}

// Search indexes the decoded report, outlines the exact text, and reaches folded structures.
#test
{
    let bytes    = buildPeFixture()
    let fileName = writeFixture("pe_search", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(1100, 640)

    let view = binaryTestViewer(ref host, fileName, 1100, 600)
    var matches: Array!{Viewer.SearchMatch}
    view.collectMatches("file offset of the PE signature", {}, ref matches)
    Swag.require(matches.count == 1)
    Swag.require(matches[0].minor == cast(u64, Binary.Column.Detail))
    let revealed = view.revealMatch(matches[0], "")
    Swag.require(revealed)
    Swag.require(view.list.selectedLine() != null)
    Swag.require(binaryCellText(unwrap view.list.selectedLine(), .Field) == "e_lfanew")
    let item = view.list.selectedLine()!.itemAt(cast(u32, Binary.Column.Detail))
    Swag.require(item.name.text == "file offset of the PE signature")
    Swag.require(not item.colorBk.a)

    var bounds: Math.Rectangle
    let bounded = view.searchBounds(ref bounds)
    Swag.require(bounded)
    let rowWidth = view.list.listView.clientRect().width
    Swag.require(bounds.width > 0 and bounds.width < rowWidth * 0.5)

    view.clearSearch()
    Swag.require(view.list.selectedLine() == null)
}

// Filtering reuses the report search semantics, retains the ancestry of nested matches, and does
// not remove the ordinary occurrence index from the rows that remain visible.
#test
{
    let bytes    = buildPeFixture()
    let fileName = writeFixture("pe_filter", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(1100, 640)

    let view = binaryTestViewer(ref host, fileName, 1100, 600)
    view.applyFilter("file offset of the PE signature", {})
    while view.filterTimer
    {
        host.pump()
    }

    var matched = Swag.U64.Max
    for row, index in view.doc.report.rows where row.label == "e_lfanew"
    {
        matched = index
    }

    Swag.require(matched != Swag.U64.Max and view.rowLines[matched] != null)
    Swag.require(view.rowLines[matched]!.parent != null)
    Swag.require(view.list.lineCount() < view.doc.report.rows.count)

    var matches: Array!{Viewer.SearchMatch}
    view.collectMatches("e_lfanew", {}, ref matches)
    Swag.require(matches.count == 1 and matches[0].major == matched)

    view.applyFilter("", {})
    while view.filterTimer
    {
        host.pump()
    }

    for line in view.rowLines
    {
        Swag.require(line != null)
    }
}

// The report, its headings, and its controls all follow a live language change.
#test
{
    let bytes    = buildPeFixture()
    let fileName = writeFixture("pe_language", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(1100, 640)
    defer expect host.app.setLanguage(ReferenceLanguage)

    let view = binaryTestViewer(ref host, fileName, 1100, 600)
    Swag.require(findRow(ref view.doc.report, "File") != null)
    let revealed = view.revealOffset(FixtureTextAt)
    Swag.require(revealed)

    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    finishBinaryViewer(ref host, view)

    Swag.require(findRow(ref view.doc.report, "Fichier") != null)
    Swag.require(findRow(ref view.doc.report, "En-tête DOS") != null)
    Swag.require(view.list.header.itemAt(cast(u32, Binary.Column.Detail)).name.text == "Signification")
    Swag.require(view.list.selectedLine() != null)
    Swag.require(binaryCellText(unwrap view.list.selectedLine(), .Field) == ".text")
}

// File-offset jumps and row history make a large report navigable without flattening its tree.
#test
{
    let bytes    = buildPeFixture()
    let fileName = writeFixture("pe_navigation", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(1100, 640)

    let view    = binaryTestViewer(ref host, fileName, 1100, 600)
    var reached = view.goToTypedOffset("400")
    Swag.require(reached)
    Swag.require(binaryCellText(unwrap view.list.selectedLine(), .Field) == ".text")
    reached = view.goToTypedOffset("7F0")
    Swag.require(reached)
    Swag.require(binaryCellText(unwrap view.list.selectedLine(), .Field) == ".rdata")

    // The hexadecimal viewer's go-to grammar holds here too: `0d` is decimal, not hexadecimal 0xD1024.
    reached = view.goToTypedOffset("0d1024")
    Swag.require(reached)
    Swag.require(binaryCellText(unwrap view.list.selectedLine(), .Field) == ".text")
    reached = view.goToTypedOffset("7F0")
    Swag.require(reached)
    var navigated = view.navigateHistory(-1)
    Swag.require(navigated)
    Swag.require(binaryCellText(unwrap view.list.selectedLine(), .Field) == ".text")
    navigated = view.navigateHistory(1)
    Swag.require(navigated)
    Swag.require(binaryCellText(unwrap view.list.selectedLine(), .Field) == ".rdata")
}

// A font names itself in big-endian UTF-16 on the Unicode platform as on the Windows one, so the
// report reads the family as words, never as bytes parted by dots.
#test
{
    var doc: Binary.Document
    Swag.require(doc.open(binaryFixturePath("ttf/arabic.ttf")))
    Swag.require(doc.report.formatName == Binary.texts().font_Font)
    Swag.require(Utf8.contains(doc.report.summary.toSlice(), "Swag Scope Arabic Fixture"))
    Swag.require(not Utf8.contains(doc.report.summary.toSlice(), ".S.e"))
    Swag.require(rowValue(ref doc.report, Binary.texts().font_Family) == "Swag Scope Arabic Fixture")
}

// A colon and an offset in the lens select the report row that covers it.
#test
{
    let bytes    = buildPeFixture()
    let fileName = writeFixture("pe_lens_offset", bytes.toSlice())
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fileName, true)
    Swag.require(window.choices[window.activeChoiceIndex].key == "binary")
    let view = assume cast(*Binary.Panel, window.currentView)

    window.lens.open(Format.toString(":%{X}", FixtureTextAt).toString())
    host.finishAnimations()
    let section   = unwrap window.lens.results.sections[0]
    let arguments = CommandLine.argumentViews(section.entries[0].arguments.toSlice())
    window.sendCommandEvent(section.entries[0].commandId(), arguments.toSlice())
    window.lens.close()
    host.finishAnimations()
    Swag.require(view.list.selectedLine() != null)
    view.copySelectedLine()
    Swag.require(Utf8.contains(Clipboard.getString().toSlice(), ".text"))
}
