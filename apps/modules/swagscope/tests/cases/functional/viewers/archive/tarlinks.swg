#global private

using Core, Gui, Viewers

func writeOctal(field: [..] u8, value: u64)
{
    var rest = value
    for index in reversed(field.count)
    {
        field[index] = '0'_u8 + cast(u8, rest & 7)
        rest         >>= 3
    }

    Swag.require(rest == 0)
}

func writeTarText(header: [..] u8, offset: u64, text: string)
{
    for value, index in cast([..] const u8, text)
    {
        header[offset + index] = value
    }
}

func appendTarMember(bytes: *Array!{u8}, name: string, kind: u8, body: string = "", target: string = "", ustar = true, modified: string = "", mode: u64 = 0x1A4)
{
    Swag.require(name.count <= 100 and target.count <= 100 and modified.count <= 12)
    var header: [512] u8
    writeTarText(header[0 until header.count], 0, name)
    writeTarText(header[0 until header.count], 136, modified)
    writeTarText(header[0 until header.count], 157, target)
    if ustar
    {
        writeTarText(header[0 until header.count], 257, "ustar")
        writeTarText(header[0 until header.count], 263, "00")
    }

    writeOctal(header[100 until 107], kind == '2' ? 0x1FF_u64 : mode)
    writeOctal(header[124 until 135], body.count)
    header[156] = kind
    for index in 148 until 156
    {
        header[index] = ' '
    }

    var checksum: u64
    for byte in header
    {
        checksum += byte
    }

    writeOctal(header[148 until 154], checksum)
    header[154] = 0
    bytes.add(header[0 until header.count])
    bytes.add(body)
    bytes.resize((bytes.count + 511) & ~511_u64)
}

func paxRecord(key, value: string)->String
{
    let body   = Format.toString(" %=%\n", key, value)
    var length = body.count + 1
    for
    {
        let prefix = Format.toString("%", length)
        let total  = prefix.count + body.count
        if total == length
        {
            var record = prefix
            record += body
            return record
        }

        length = total
    }
}

func gzipTar(bytes: [..] const u8)->Array!{u8}
{
    var result: #returntype
    result.add([0x1F_u8, 0x8B, 8, 0, 0, 0, 0, 0, 0, 255])
    var packed:   Array!{u8}
    var deflater: Compress.Deflate
    deflater.init(.BestSpeed, flags: .Zero)
    expect deflater.compress(ref packed, bytes)
    result.add(packed.toSlice())
    zipFixtureU32(ref result, Hash.Crc32.compute(bytes))
    zipFixtureU32(ref result, cast(u32, bytes.count))
    return result
}

const Content = "Regular payload after the archive links.\n"
const Regular = "links/source.txt"

func buildTarLinks(longTarget: string)->Array!{u8}
{
    var bytes: #returntype
    appendTarMember(ref bytes, "pax-global", 'g', paxRecord("linkpath", Regular))
    var overrides = paxRecord("linkpath", "earlier.txt")
    overrides += paxRecord("linkpath", longTarget)
    appendTarMember(ref bytes, "pax-local", 'x', overrides)
    appendTarMember(ref bytes, "links/readme", '2', target: "header.txt")
    appendTarMember(ref bytes, "links/hard", '1', target: "overridden.txt")
    appendTarMember(ref bytes, "pax-cleared", 'x', paxRecord("linkpath", ""))
    appendTarMember(ref bytes, "links/hard-local", '1', target: "source.txt")
    appendTarMember(ref bytes, Regular, '0', Content)
    bytes.resize(bytes.count + 1024)
    return bytes
}

// The TAR envelope preserves the same inert link records and regular-member bytes.
#test
{
    var target: String = "archive-description/"
    for _ in 24
    {
        target += "nested/"
    }

    target += "document.txt"
    var bytes = buildTarLinks(target)
    for extension, index in [".tar", ".tar.gz", ".tar.zst"]
    {
        let fileName = Testing.tempFilePath("scope-tar-links-", extension)
        defer discard catch File.delete(fileName)
        var data: Array!{u8}
        switch index
        {
        case 1:  data = gzipTar(bytes.toSlice())
        case 2:  data = Compress.Zstd.compress(bytes.toSlice())
        default: data = bytes
        }

        discard expect File.writeAllBytes(fileName, data.toSlice())
        let archive = expect Archive.Zip.load(fileName)
        Swag.require(archive.entries.count == 4 and archive.uncompressedSize == Content.count)
        let sym     = unwrap archive.tryFindEntry("links/readme")
        let hard    = unwrap archive.tryFindEntry("links/hard")
        let local   = unwrap archive.tryFindEntry("links/hard-local")
        let regular = unwrap archive.tryFindEntry(Regular)
        Swag.require(sym.linkKind == .Symbolic and
                     hard.linkKind == .Hard and
                     local.linkKind == .Hard and
                     not regular.isLink())
        Swag.require(not sym.isDirectory and
                     not hard.isDirectory and
                     sym.uncompressedSize == 0 and
                     hard.uncompressedSize == 0)
        Swag.require(sym.isGzip == (index == 1) and sym.isZstdTar == (index == 2))
        Swag.require(Archive.memberPermissions(sym) == "lrwxrwxrwx" and Archive.memberPermissions(hard) == "hrw-r--r--")
        var range = Archive.MemberRange{offset: 10, length: 10, known: true}
        Swag.require((expect Archive.Zip.loadLinkTarget("unopened", sym, ref range)) == target and not range.known)
        Swag.require((expect Archive.Zip.loadLinkTarget("unopened", hard)) == Regular)
        Swag.require((expect Archive.Zip.loadLinkTarget("unopened", local)) == "source.txt")
        let plain = expect Archive.Zip.loadEntry(fileName, regular, ref range)
        Swag.require(cast(string, plain.toSlice()) == Content and range.known == (index == 0))
        var readError: Swag.Error
        discard catch Archive.Zip.loadEntry(fileName, sym) into readError
        Swag.require(readError.value() is Errors.UnsupportedFormatError)
    }

    let fileName = Testing.tempFilePath("scope-tar-link-view-", ".tar.gz")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllBytes(fileName, gzipTar(bytes.toSlice()).toSlice())
    var host: Testing.HeadlessHost
    host.setup(960, 680)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(fileName)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    explorer.activate(0)
    completeExplorer(ref host, explorer)
    for ref entry, index in explorer.entries where entry.name == "hard"
    {
        explorer.activate(index)
    }

    completeInformation(ref host, window)
    let sheet = window.infoSheet.text()
    Swag.require(window.infoSheet.isLocallyVisible() and
                 Utf8.contains(sheet, Archive.texts().ui_HardLink) and
                 Utf8.contains(sheet, Regular))
    Swag.require(explorer.temporaryFiles.isEmpty() and window.currentFile.isEmpty())

    let output = Testing.tempFilePath("scope-tar-links-output-", "")
    defer discard catch Directory.delete(output, recurse: true)
    explorer.extractTo(output, all: true)
    explorer.extraction.task.wait()
    host.pump()
    Swag.require(explorer.extraction.linksSkipped == 3 and
                 explorer.extraction.written == 1 and
                 explorer.extraction.error.isEmpty())
    Swag.require((expect File.readAllText(Path.combine(output, Regular))) == Content)
    Swag.require(not File.exists(Path.combine(output, "links/hard")) and not File.exists(Path.combine(output, "links/readme")))
}

// Compressed TAR members use their decoded provenance and a matching cached source revision.
#test
{
    let fileName = Testing.tempFilePath("scope-tarzstd-member-", ".pkg.tar.zst")
    let output   = Testing.tempFilePath("scope-tarzstd-preview-", ".txt")
    let busy     = Testing.tempFilePath("scope-tarzstd-busy-", "")
    defer discard catch File.delete(fileName)
    defer discard catch File.delete(output)
    let tar    = buildTarLinks("/links/absolute-target.txt")
    let source = Compress.Zstd.compress(tar.toSlice())
    discard expect File.writeAllBytes(fileName, source.toSlice())

    var pool: Archive.PreviewPool
    let listing = expect ExplorerListing.load(fileName, ref pool)
    Swag.require(listing.isArchive and listing.archive.compressedSize == source.count)
    let member = unwrap listing.archive.tryFindEntry(Regular)
    Swag.require(member.isZstdTar and member.isTar and not Archive.memberHasPackedSize(member))
    Swag.require(Archive.memberCompression(member, compact: true) == "ZSTD")
    Swag.require(member.sourceVersion.sameVersion(expect File.version(fileName)))

    expect pool.reserve(busy, 0, Archive.PreviewPool.workLimit() - 1024)
    defer pool.finish(busy, written: false, needsCleanup: false)
    var range = Archive.MemberRange{offset: 10, length: 10, known: true}
    expect Archive.Zip.extractEntry(fileName, member, output, ref range, ref pool)
    Swag.require((expect File.readAllText(output)) == Content and not range.known)

    let bareFrame = Compress.Zstd.compress("plain Zstandard content")
    discard expect File.writeAllBytes(fileName, bareFrame.toSlice())
    var changed: Swag.Error
    discard catch Archive.Zip.loadEntry(fileName, member) into changed
    Swag.require(changed.value() is Errors.InvalidFormatError)

    // A frame that is not a TAR is one decoded member named after the file.
    let bare = expect Archive.Zip.load(fileName)
    Swag.require(bare.entries.count == 1 and not bare.entries[0].isTar and bare.entries[0].uncompressedSize == 23)
}

// Oversized metadata and a missing second end record cannot produce a partial archive listing.
#test
{
    let fileName = Testing.tempFilePath("scope-bounded-tar-links-", ".tar")
    defer discard catch File.delete(fileName)
    var longTarget: String
    for _ in 32 * 1024 + 1
    {
        longTarget += 'x'
    }

    var bytes = buildTarLinks(longTarget)
    discard expect File.writeAllBytes(fileName, bytes.toSlice())
    var oversized: Swag.Error
    discard catch Archive.Zip.load(fileName) into oversized
    Swag.require(oversized.value() is Errors.UnsupportedFormatError)

    bytes = buildTarLinks("metadata.txt")
    bytes.resize(bytes.count - 512)
    discard expect File.writeAllBytes(fileName, bytes.toSlice())
    var truncated: Swag.Error
    discard catch Archive.Zip.load(fileName) into truncated
    Swag.require(truncated.value() is Errors.InvalidFormatError)
}

// Zero-length TAR.GZ members can be read directly and materialized from the decoded cache.
#test
{
    var tar: Array!{u8}
    appendTarMember(ref tar, "empty.txt", '0')
    tar.resize(tar.count + 1024)
    let source = Testing.tempFilePath("scope-targz-empty-", ".tar.gz")
    let output = Testing.tempFilePath("scope-targz-empty-", ".txt")
    let busy   = Testing.tempFilePath("scope-targz-busy-", "")
    defer discard catch File.delete(source)
    defer discard catch File.delete(output)
    discard expect File.writeAllBytes(source, gzipTar(tar.toSlice()).toSlice())

    var pool: Archive.PreviewPool
    let listing = expect Archive.Zip.loadForPreview(source, ref pool)
    let member  = unwrap listing.tryFindEntry("empty.txt")
    let decoded = expect Archive.Zip.loadEntry(source, member)
    Swag.require(decoded.isEmpty())

    expect pool.reserve(busy, 0, Archive.PreviewPool.workLimit())
    defer pool.finish(busy, written: false, needsCleanup: false)
    var range = Archive.MemberRange{offset: 10, length: 10, known: true}
    expect Archive.Zip.extractEntry(source, member, output, ref range, ref pool)
    let materialized = expect File.readAllBytes(output)
    Swag.require(materialized.isEmpty() and not range.known)
}

// Old TAR headers have no signature. Their checksum and archive structure still matter.
#test
{
    var tar: Array!{u8}
    appendTarMember(ref tar, "release/", 0, ustar: false)
    appendTarMember(ref tar, "release/readme.txt", 0, Content, ustar: false)
    tar.resize(tar.count + 1024)
    for extension, index in [".tar", ".tar.gz", ".tar.zst"]
    {
        let fileName = Testing.tempFilePath("scope-tar-v7-", extension)
        defer discard catch File.delete(fileName)
        var data: Array!{u8}
        switch index
        {
        case 1:  data = gzipTar(tar.toSlice())
        case 2:  data = Compress.Zstd.compress(tar.toSlice())
        default: data = tar
        }

        discard expect File.writeAllBytes(fileName, data.toSlice())
        let listing = expect ExplorerListing.load(fileName, null)
        Swag.require(listing.isArchive and listing.archive.entries.count == 2)
        let folder = unwrap listing.archive.tryFindEntry("release")
        let member = unwrap listing.archive.tryFindEntry("release/readme.txt")
        Swag.require(folder.isDirectory and folder.isTar and member.isTar)
        Swag.require(Archive.memberPermissions(member) == "-rw-r--r--")
        let decoded = expect Archive.Zip.loadEntry(fileName, member)
        Swag.require(cast(string, decoded.toSlice()) == Content)
    }

    let fileName = Testing.tempFilePath("scope-tar-v7-invalid-", ".tar.gz")
    defer discard catch File.delete(fileName)
    let truncated = gzipTar(tar[until tar.count - 512])
    discard expect File.writeAllBytes(fileName, truncated.toSlice())
    var missingEnd: Swag.Error
    discard catch Archive.Zip.load(fileName) into missingEnd
    Swag.require(Utf8.contains(Viewer.failureText(missingEnd.value()), Archive.texts().err_TarEnd))

    tar[0] = 'R'
    let badChecksum = gzipTar(tar.toSlice())
    discard expect File.writeAllBytes(fileName, badChecksum.toSlice())
    let ordinaryGzip = expect Archive.Zip.load(fileName)
    Swag.require(ordinaryGzip.entries.count == 1 and
                 ordinaryGzip.entries[0].isGzip and
                 not ordinaryGzip.entries[0].isTar)
}

// TAR dates use recorded octal seconds, including zero, and a stored directory keeps its own date.
#test
{
    const Earlier = "14544400201"
    const Later   = "14544660213"
    var tar: Array!{u8}
    appendTarMember(ref tar, "recorded/", '5', modified: Earlier)
    appendTarMember(ref tar, "recorded/child.txt", '0', Content, modified: Later)
    appendTarMember(ref tar, "implicit/child.txt", '0', Content, modified: Later)
    appendTarMember(ref tar, "epoch.txt", '0', modified: "00000000000")
    appendTarMember(ref tar, "blank.txt", '0')
    appendTarMember(ref tar, "invalid.txt", '0', modified: "0129")
    const BinaryTime = [0x80_u8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
    appendTarMember(ref tar, "base-256.txt", '0', modified: cast(string, BinaryTime[0 until BinaryTime.count]))
    appendTarMember(ref tar, "pax-local", 'x', paxRecord("mtime", "1704067201.5"))
    appendTarMember(ref tar, "pax.txt", '0', modified: Earlier)
    appendTarMember(ref tar, "after-pax.txt", '0', modified: Earlier)
    appendTarMember(ref tar, "pax-global", 'g', paxRecord("mtime", "1704067201.5"))
    appendTarMember(ref tar, "global.txt", '0', modified: Earlier)
    tar.resize(tar.count + 1024)

    let fileName = Testing.tempFilePath("scope-tar-dates-", ".tar.gz")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllBytes(fileName, gzipTar(tar.toSlice()).toSlice())
    var listing = expect ExplorerListing.load(fileName, null)
    let earlier = Time.DateTime{2024, 1, 1, 0, 0, 1}.toLocal()
    let later   = Time.DateTime{2024, 1, 2, 1, 2, 3}.toLocal()
    let epoch   = Time.DateTime{1970, 1, 1}.toLocal()
    Swag.require((unwrap listing.archive.tryFindEntry("epoch.txt")).modified == epoch)
    Swag.require((unwrap listing.archive.tryFindEntry("after-pax.txt")).modified == earlier)
    for path in ["pax.txt", "global.txt"]
    {
        let member = unwrap listing.archive.tryFindEntry(path)
        Swag.require(member.modified == Time.DateTime{2024, 1, 1, 0, 0, 1, 500}.toLocal())
    }

    // GNU writes a number that does not fit in octal in base 256: this one is one second.
    Swag.require((unwrap listing.archive.tryFindEntry("base-256.txt")).modified == Time.DateTime{1970, 1, 1, 0, 0, 1}.toLocal())

    for path in ["blank.txt", "invalid.txt"]
    {
        let member = unwrap listing.archive.tryFindEntry(path)
        Swag.require(not member.modified.year)
    }

    let folders = listing.children("")
    var datedFolders: u64
    for ref folder in folders where folder.directory
    {
        if folder.name == "recorded"
        {
            Swag.require(folder.when == earlier and folder.modified == earlier.toString(.DateTimeIso))
            datedFolders += 1
        }
        else if folder.name == "implicit"
        {
            Swag.require(folder.when == later)
            datedFolders += 1
        }
    }

    Swag.require(datedFolders == 2)
    let children = listing.children("recorded/")
    Swag.require(children.count == 1 and children[0].when == later)
    Swag.require(children[0].modified == later.toString(.DateTimeIso))
}

// An extracted program stays executable.
#static if #os == Swag.TargetOs.Linux
{
    #test
    {
        var bytes: Array!{u8}
        appendTarMember(ref bytes, "run", '0', "program", mode: 0x1ED)
        appendTarMember(ref bytes, "notes", '0', "text")
        bytes.resize(bytes.count + 1024)

        let fileName = Testing.tempFilePath("scope-tar-mode-", ".tar")
        let output   = Testing.tempFilePath("scope-tar-mode-output-", "")
        defer discard catch File.delete(fileName)
        defer discard catch Directory.delete(output, recurse: true)
        discard expect File.writeAllBytes(fileName, bytes.toSlice())

        var host: Testing.HeadlessHost
        host.setup(960, 680)
        defer host.shutdown()
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        window.openExplorer(fileName)
        let explorer = unwrap window.explorer
        completeExplorer(ref host, explorer)
        explorer.activate(0)
        completeExplorer(ref host, explorer)
        explorer.extractTo(output, all: true)
        explorer.extraction.task.wait()
        host.pump()
        Swag.require(explorer.extraction.written == 2 and explorer.extraction.error.isEmpty())

        func isExecutable(path: String)->bool
        {
            var status: Linux.stat
            Swag.require(Linux.fstatat(Linux.AT_FDCWD, path.storage(), ref status, 0) == 0)
            return (status.st_mode & 0x40) != 0
        }

        Swag.require(isExecutable(Path.combine(output, "run")))
        Swag.require(not isExecutable(Path.combine(output, "notes")))
    }
}
