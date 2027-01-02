#global internal
#global namespace Viewers.Archive

using Core, Swagscope.Viewers.Binary

// Pages searched for a picture before deciding whether a document offers its contents.
const ContentsProbePages = 48_u64

// The files whose contents can be explored although they are not archives. Each kind has one
// reader, which lists its members and reads any of them back.
enum ContentsKind
{
    None
    Executable       // Icons, cursors, pictures, manifests and data of a Windows program or library.
    Chunks           // Payloads of a Swag Chunk Container.
    Message          // Attachments of a mail message.
    Compound         // Pictures of an older Office document, or the streams of an installer.
    Pdf              // Attachments and pictures of a PDF document.
    Rtf              // Pictures of a rich-text document.
    Notebook         // Pictures saved in the outputs and attachments of a notebook.
    Markup           // Pictures written inside a page, a drawing or a style sheet.
    Audio            // The cover of a recording.
    Mp4              // The cover of an MP4 recording or film.
    Matroska         // The files attached to a Matroska film.
    Gltf             // Objects and pictures of a glTF model.
    Fbx              // Objects and pictures of an FBX model.
    Scene            // Objects of a model that embeds no picture.
    Package          // A document that is a ZIP package, listed by the archive reader.
    ScenePackage     // A model that is a ZIP package: its files, and the objects of its scene.
}

private struct ContentsFormat
{
    kind:       ContentsKind
    extensions: string
}

impl ContentsKind
{
    // Whether the file is a ZIP package, which always holds files.
    mtd const isPackage()->bool => me == .Package or me == .ScenePackage
}

private const ContentsFormats: [16] ContentsFormat = [
    {.Executable,   ".exe;.dll;.sys;.ocx;.cpl;.scr;.mui;.efi;.drv;.ax;.mun"},
    {.Chunks,       ".scc"},
    {.Message,      ".eml;.msg;.tnef"},
    {.Compound,     ".doc;.dot;.xls;.xlt;.ppt;.pps;.pot;.msi;.msp;.msm;.mst"},
    {.Pdf,          ".pdf"},
    {.Rtf,          ".rtf"},
    {.Notebook,     ".ipynb"},
    {.Markup,       ".html;.htm;.xhtml;.svg;.css;.md;.markdown"},
    {.Audio,        ".mp3;.flac;.ogg;.oga;.opus"},
    {.Mp4,          ".m4a;.m4b;.mp4;.m4v;.mov"},
    {.Matroska,     ".mkv;.mka;.mk3d;.webm"},
    {.Gltf,         ".glb;.gltf;.vrm"},
    {.Fbx,          ".fbx"},
    {.Scene,        ".obj;.stl;.usd;.usda;.usdc;.dae;.3ds"},
    {.ScenePackage, ".usdz;.3mf;.zae"},
    {.Package,      ".docx;.docm;.dotx;.dotm;.xlsx;.xlsm;.xltx;.xltm;.pptx;.pptm;.ppsx;.potx;.odt;.ods;.odp;.odg;.ott;.ots;.otp;.otg;.epub;.cbz;.cbr;.cb7;.vsdx;.xps;.oxps"}]

// Returns what `path` can hold, from its name alone: menus ask before any byte is read.
func contentsKind(path: string)->ContentsKind
{
    // A window without a file asks too.
    if not path.count
    {
        return .None
    }

    let name = Path.fileName(path) orelse path
    if Utf8.compare(name, "winmail.dat", .Latin1NoCase) == 0
    {
        return .Message
    }

    let extension = Path.extension(name) orelse ""
    if not extension.count
    {
        return .None
    }

    for ref format in ContentsFormats
    {
        var rest = format.extensions
        while rest.count
        {
            let end = Math.min(Utf8.indexOf(rest, ";"), rest.count)
            if Utf8.compare(rest[0 until end], extension, .Latin1NoCase) == 0
            {
                return format.kind
            }

            rest = end < rest.count ? rest[end + 1 to] : ""
        }
    }

    return .None
}

// What one pass over a file does with the members it meets.
enum ContentsPass
{
    List      // Records every member.
    Read      // Returns the bytes of one member.
    Probe     // Stops at the first member.
}

// Receives the members a reader meets, always in the same order, so the position of a member
// identifies it for the revision that was listed.
//
// A reader asks [[ContentsCollector.wants]] before it decodes anything, and leaves as soon as
// [[ContentsCollector.done]] says so.
struct ContentsCollector
{
    pass:      ContentsPass
    wanted:    u64      // Position of the member to read.
    locator:   u64      // The locator that member was listed with.
    converted: bool     // Whether that member is written on demand.
    count:     u64      // Members met so far.
    found:     bool
    folder:    String     // Folder of the next members, ending in `/`, or empty.
    entries:   Array!{ZipEntry}
    names:     HashSet!{String}     // Lowercase names already given, with their folder.
    bytes:     Array!{u8}
}

impl ContentsCollector
{
    mtd const done()->bool => .found

    // Declares the next member. Returns whether the caller must now give its bytes to
    // [[ContentsCollector.take]]. `locator` is a number the reader can use to find it again.
    mtd wants(name: string, size: u64, locator = 0_u64)->bool
        where ends .entries
    {
        let position = .count
        .count += 1
        switch .pass
        {
        case .Probe:
            .found = true
            return false

        case .Read:
            .found = position == .wanted
            return .found

        case .List:
            var entry: ZipEntry
            entry.path             = .uniquePath(name)
            entry.container        = .Document
            entry.localOffset      = position
            entry.dataOffset       = locator
            entry.uncompressedSize = size
            entry.compressedSize   = size
            .entries.add(#move entry)
            return false
        }
    }

    mtd take(bytes: #move Array!{u8})
    {
        .bytes = #move bytes
    }

    // Declares a member whose bytes are at hand. An empty one is left out.
    mtd offer(name: string, bytes: [..] const u8, locator = 0_u64)
        where ends .entries
    {
        if bytes.count and .wants(name, bytes.count, locator)
        {
            .bytes.add(bytes)
        }
    }

    // Declares object `node` of a scene, which a reader writes to a file of its own on demand.
    // `storage` bounds the size of that file.
    mtd offerObject(node: u32, name: string, storage: u64)
        where ends .entries
    {
        if .wants(name, storage, node)
        {
            return
        }

        .entries.backPtr().converted = true
    }

    // Returns the path of a new folder named `name` in the current one.
    mtd addFolder(name: string)->String
    {
        var result: #returntype = .uniquePath(name)
        result += '/'_u8
        return result
    }

    // Two members of one name in one folder get a number before the extension.
    private mtd uniquePath(name: string)->String
    {
        let clean = Viewers.PdfDocument.safeComponentName(name, "content.bin")
        var result: #returntype = contentsName(.folder, clean)
        var copy  = 1_u32
        while .names.contains(result.toLower())
        {
            copy += 1
            let stem = Path.fileNameWithoutExtension(clean) orelse ""
            let tail = Path.extension(clean) orelse ""
            result = contentsName(.folder, Format.toString("% (%)%", stem, copy, tail))
        }

        .names.add(result.toLower())
        return result
    }
}

// Runs the reader of `kind` over `path`.
private func collectContents(path: string, kind: ContentsKind, collector: *ContentsCollector) fail
{
    switch kind
    {
    case .Executable:     try collectExecutable(path, collector)
    case .Chunks:         try collectChunks(path, collector)
    case .Message:        try collectMessage(path, collector)
    case .Compound:       try collectCompound(path, collector)
    case .Pdf:            try collectPdf(path, collector)
    case .Rtf:            try collectRtf(path, collector)
    case .Notebook:       try collectNotebook(path, collector)
    case .Markup:         try collectMarkup(path, collector)
    case .Audio:          collectAudio(path, collector)
    case .Mp4:            try collectMp4(path, collector)
    case .Matroska:       try collectMatroska(path, collector)
    case .Gltf, .Fbx, .Scene, .ScenePackage: try collectModel(path, kind, collector)
    case .Package, .None: break
    }
}

// Lists what `path` holds: the members of an archive, or the contents of a document. Every place
// that explores a file goes through here.
func loadContents(path: string, pool: maybe *PreviewPool = null)->Zip fail
{
    let kind = contentsKind(path)
    if kind == .None or kind == .Package
    {
        return try Zip.loadForPreview(path, pool)
    }

    // The objects of a packaged scene join the files of the package.
    if kind == .ScenePackage
    {
        var package = try Zip.loadForPreview(path, pool)
        var objects: ContentsCollector
        catch collectModel(path, kind, ref objects)
        try Zip.checkArchiveCancellation()
        for ref entry in objects.entries
        {
            entry.sourceVersion = package.sourceVersion
            package.entries.add(#move deref entry)
        }

        package.sortEntries()
        return package
    }

    // A self-extracting program is first of all the archive it carries.
    if kind == .Executable
    {
        let carried = catch Zip.loadForPreview(path, pool) orelse {}
        if not carried.entries.isEmpty()
        {
            return carried
        }
    }

    let version = try File.version(path)
    var collector: ContentsCollector
    try collectContents(path, kind, ref collector)
    try Zip.checkArchiveVersion(version, try File.version(path))

    var result: #returntype
    result.contents = kind
    for ref entry in collector.entries
    {
        entry.sourceVersion     = version
        result.uncompressedSize += entry.converted ? 0 : entry.uncompressedSize
    }

    result.compressedSize = result.uncompressedSize
    result.sourceVersion  = version
    result.entries        = #move collector.entries
    return result
}

// Reads one member that [[loadContents]] listed, from the revision it was listed in.
func loadContentsMember(path: string, entry: *const ZipEntry, expected: File.Version)->Array!{u8} fail
{
    if entry.uncompressedSize > Zip.previewLimit()
    {
        fail PreviewLimit.Bytes
    }

    let version = try File.version(path)
    try Zip.checkArchiveVersion(entry.sourceVersion, version)
    if expected.sameFile(expected)
    {
        try Zip.checkArchiveVersion(expected, version)
    }

    var collector: ContentsCollector = {pass: .Read, wanted: entry.localOffset, locator: entry.dataOffset, converted: entry.converted}
    try collectContents(path, contentsKind(path), ref collector)
    try Zip.checkArchiveVersion(version, try File.version(path))
    if not collector.found
    {
        fail Errors.InvalidFormatError{texts().err_ArchiveChanged}
    }

    if entry.converted and collector.bytes.count > Zip.previewLimit()
    {
        fail PreviewLimit.Bytes
    }

    return #move collector.bytes
}

// Tells whether exploring `path` would show something, reading no more than it takes to know.
func hasContents(path: string)->bool
{
    let kind = contentsKind(path)
    if kind == .None or kind.isPackage()
    {
        return kind != .None
    }

    var collector: ContentsCollector = {pass: .Probe}
    catch collectContents(path, kind, ref collector)
    return collector.found
}

// Maps a whole file for a reader that follows offsets.
struct ContentsSource
{
    region: File.MappedRegion
}

impl ContentsSource
{
    func open(path: string)->ContentsSource fail
    {
        var file = try File.MappedFile.open(path)
        var result: #returntype
        if try file.size()
        {
            result.region = #move try file.mapAll()
        }

        return #move result
    }

    mtd const bytes()->[..] const u8 => .region.isOpen() ? .region.bytes() : cast([..] const u8, "")
}

func contentsName(stem, extension: string)->String
{
    var result: #returntype = stem
    result += extension
    return result
}

// Reads an unsigned integer of `count` bytes, or zero past the end.
func readContentsNumber(bytes: [..] const u8, at, count: u64, bigEndian = false)->u64
{
    if at > bytes.count or count > bytes.count - at
    {
        return 0
    }

    var result: #returntype = 0_u64
    for index in count
    {
        result = (result << 8) | bytes[at + (bigEndian ? index : count - 1 - index)]
    }

    return result
}

// Returns whether `text` stands at `at`.
func contentsMatch(bytes: [..] const u8, at: u64, text: string)->bool =>
    at <= bytes.count and
    text.count <= bytes.count - at and
    Slice.equals(bytes[at until at + text.count], cast([..] const u8, text))

// The extension a text calls for: a signature, or a media type.
struct ContentsLabel
{
    text:      string
    extension: string
}

private const ContentsSignatures: [18] ContentsLabel = [
    {"GIF8",           ".gif"},
    {"%PDF-",          ".pdf"},
    {"PK\x03\x04",     ".zip"},
    {"MSCF",           ".cab"},
    {"Rar!",           ".rar"},
    {"OggS",           ".ogg"},
    {"ID3",            ".mp3"},
    {"fLaC",           ".flac"},
    {"OTTO",           ".otf"},
    {"<?xml",          ".xml"},
    {"<svg",           ".svg"},
    {"<!DOCTYPE html", ".html"},
    {"<html",          ".html"},
    {"II*\0",          ".tif"},
    {"MM\0*",          ".tif"},
    {"wOFF",           ".woff"},
    {"\0asm",          ".wasm"},
    {"glTF",           ".glb"}]

// Returns the extension the first bytes of a member call for, or `fallback` when they do not tell.
func contentsExtension(bytes: [..] const u8, fallback = ".bin")->string
    where result from fallback
{
    if contentsMatch(bytes, 1, "PNG\r\n")
    {
        return ".png"
    }

    if readContentsNumber(bytes, 0, 3) == 0xFFD8FF
    {
        return ".jpg"
    }

    if contentsMatch(bytes, 0, "7z") and readContentsNumber(bytes, 2, 2) == 0xAFBC
    {
        return ".7z"
    }

    for signature in ContentsSignatures where contentsMatch(bytes, 0, signature.text)
    {
        return signature.extension
    }

    if contentsMatch(bytes, 0, "RIFF")
    {
        switch cast(string, bytes[Math.min(8, bytes.count) until Math.min(12, bytes.count)])
        {
        case "WAVE": return ".wav"
        case "WEBP": return ".webp"
        case "AVI ": return ".avi"
        case "ACON": return ".ani"
        }
    }

    if contentsMatch(bytes, 0, "BM") and
       readContentsNumber(bytes, 2, 4) >= bytes.count and
       readContentsNumber(bytes, 6, 4) == 0
    {
        return ".bmp"
    }

    if contentsMatch(bytes, 0, "\0\x01\0\0") and readContentsNumber(bytes, 4, 2, bigEndian: true) < 64
    {
        return ".ttf"
    }

    if contentsMatch(bytes, 0, "MZ")
    {
        let header  = readContentsNumber(bytes, 60, 4)
        let library = contentsMatch(bytes, header, "PE\0\0") and readContentsNumber(bytes, header + 22, 2) & 0x2000
        return library ? ".dll" : ".exe"
    }

    let icon = readContentsNumber(bytes, 0, 4)
    if (icon == 0x10000 or icon == 0x20000) and
       bytes.count > 22 and
       bytes[4] > 0 and
       bytes[5] == 0 and
       readContentsNumber(bytes, 9, 1) == 0
    {
        return icon == 0x10000 ? ".ico" : ".cur"
    }

    if icon == 0x9AC6CDD7
    {
        return ".wmf"
    }

    if contentsMatch(bytes, 40, " EMF")
    {
        return ".emf"
    }

    if contentsMatch(bytes, 4, "ftyp")
    {
        return ".mp4"
    }

    return fallback
}
