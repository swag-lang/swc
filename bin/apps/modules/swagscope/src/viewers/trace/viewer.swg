#global internal
#global namespace Viewers.Trace

using Core, Core.Errors, Gui, Pixel

const ViewerKey         = "trace"
const ProbeLimit        = 64 * 1024_u64
private const FileLimit = 768 * 1024 * 1024_u64

func canTryFile(fileName: string)->bool
{
    let name = String.toLower(fileName)
    return Utf8.endsWith(name, ".json") or Utf8.endsWith(name, ".json.gz")
}

private func isGzip(bytes: [..] const u8)->bool => bytes.count >= 2 and bytes[0] == 0x1F and bytes[1] == 0x8B

func recognizes(head: [..] const u8)->bool
{
    if isGzip(head)
    {
        var gzip: Compress.Gzip
        let prefix = catch gzip.peekMember(head, ProbeLimit) { return false }
        return isTraceJson(prefix.toSlice())
    }

    return isTraceJson(head)
}

func loadDocument(fileName: string)->Document fail
{
    try checkCancelled()
    if isPerfettoPath(fileName)
    {
        return try loadPerfetto(fileName)
    }

    var file    = try File.openReadRegular(fileName)
    let version = try file.version()
    let size    = try file.size()
    if size > FileLimit
    {
        fail UnsupportedFormatError{texts().err_TooLarge}
    }

    var content: Array!{u8}
    content.resize(size)
    var offset: u64
    while offset < size
    {
        try checkCancelled()
        let end = Math.min(size, offset + 1024 * 1024)
        if not (try file.readExact(content[offset until end]))
        {
            fail InvalidFormatError{texts().err_Invalid}
        }

        offset = end
    }

    if not version.sameVersion(try file.version())
    {
        fail InvalidFormatError{texts().err_Invalid}
    }

    let bytes = content.toSlice()
    if isGzip(bytes)
    {
        var gzip:    Compress.Gzip
        var decoded: Array!{u8}
        try gzip.decompress(ref decoded, bytes, maxOutputSize: FileLimit)
        return try loadChrome(decoded.toSlice())
    }

    return try loadChrome(bytes)
}

func viewerPlugin()->Viewer.Plugin
{
    with var plugin: #returntype
    {
        .key          = ViewerKey
        .resolveName  = func()->string => texts().ui_Name
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Trace)
        .create       = ref createViewer
        .probe        = func(content) => recognizes(content.head)
        .smokeFixture = "trace/render.json"
        .addSelectors(".perfetto-trace;.pftrace")
    }

    return plugin
}

private func createViewer(host: Viewer.Host)
{
    let view = Panel.create(host)
    host.attachView(view)
    host.setLensSource(func|view|(entries) { view.describeLens(entries) })
    host.setCommandSource(func|view|(catalog, label) fail { try view.registerCommands(catalog, label) })
    host.setSearch(view.searchApi())
    host.setLifecycle(Viewer.loadLifecycle(view))
}
