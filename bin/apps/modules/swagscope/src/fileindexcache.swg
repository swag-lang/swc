#global internal

using Core

// Scope stores only indexes for locations whose mount permits persistent records.
struct FileIndexCache {}

impl FileIndexCache
{
    func path(root: string)->String fail
    {
        var privacy = File.MountPrivacy.query(root)
        discard privacy.refresh()
        if privacy.privateMode
        {
            return {}
        }

        let absolute = try Path.absolute(root)
        let digest = Hash.Sha256.compute(cast([..] const u8, absolute.toString()))
        var name: String
        for word in digest
        {
            name += Format.toString("%{X08}", word)
        }
        name += ".index"
        return Path.combine(Env.getSpecialDirectory(.UserAppData), "Swag", "scope", "file-index", name)
    }

    func save(index: *const FileIndex.Index, root: string) fail
    {
        let fileName = try FileIndexCache.path(root)
        if fileName.isEmpty()
        {
            return
        }
        try Directory.create(Path.directoryName(fileName) orelse "", recurse: true)
        try index.save(fileName)
    }
}

private var g_FileIndexLock: Swag.Mutex
private var g_FileIndexTask: Swag.Task!{bool}
private var g_FileIndex: FileIndex.Index
private var g_FileIndexRoot: String
private var g_FileIndexPending: String
private var g_FileIndexError: String
private var g_FileIndexRunning: bool
private var g_FileIndexSnapshot: bool

private struct IndexOptions
{
    root: String
    refresh: bool
}

private struct SearchOptions
{
    text: String
    limit: u64
}

struct IndexStatus
{
    root: String
    pending: String
    error: String
    running: bool
    entries: u64
    failedDirectories: u64
    snapshot: bool
    namesOnly: bool
}

struct SearchResults
{
    count: u64
    paths: Array!{String}
}

private func searchIndexedFiles(text: string, limit: u64)->SearchResults fail
{
    g_FileIndexLock.lock()
    defer g_FileIndexLock.unlock()
    if not g_FileIndex.count()
    {
        fail Errors.BadParameterError{"Index a folder first"}
    }

    var ids: Array!{u32}
    var result = SearchResults{count: g_FileIndex.search(text, ref ids, limit)}
    for id in ids
    {
        result.paths.add(g_FileIndex.path(id))
    }
    return result
}

private func startFileIndex(root: string, refresh: bool) fail
{
    let absolute = try Path.absolute(root)
    if not Directory.exists(absolute)
    {
        fail Errors.BadParameterError{}
    }

    g_FileIndexLock.lock()
    defer g_FileIndexLock.unlock()
    if g_FileIndexRunning or g_FileIndexTask.isPending()
    {
        fail Errors.BadParameterError{"A file index is already being built"}
    }

    g_FileIndexRunning = true
    g_FileIndexPending = absolute
    g_FileIndexError = {}
    g_FileIndexTask.submit(func|refresh|()->bool
    {
        var path = g_FileIndexPending
        var index: FileIndex.Index
        var failure: Swag.Error
        var loaded: bool
        catch
        {
            let cache = catch FileIndexCache.path(path) orelse String{}
            if not refresh and cache.count
            {
                catch
                {
                    try index.load(cache)
                    loaded = index.count() != 0 and Path.equals(index.path(0), path)
                }
            }
            if loaded and index.freshness() != .Current
            {
                // Serve the saved names while the filesystem is checked in the background.
                g_FileIndexLock.lock()
                g_FileIndex = #move index
                g_FileIndexRoot = path
                g_FileIndexSnapshot = true
                g_FileIndexLock.unlock()
                loaded = false
            }
            if not loaded
            {
                if not index.tryVolumeNames(path)
                {
                    try index.begin(path)
                }
                var mounts: HashSet!{String}
                let drives = catch Directory.drives() orelse {}
                for ref drive in drives where drive.count > 1
                {
                    mounts.add(String.from(drive.toString()[until drive.count - 1]))
                }
                let visit = func|ref mounts, ref path|(folder: string) => Path.equals(folder, path) or not mounts.contains(String.from(folder))
                while index.scanning() and index.advanceBatch(visit) and not Swag.isCancelled()
                {
                }
                if not Swag.isCancelled() and not index.failures()
                {
                    catch FileIndexCache.save(ref index, path) {}
                }
            }
        } into failure

        g_FileIndexLock.lock()
        defer g_FileIndexLock.unlock()
        if failure.isEmpty() and not Swag.isCancelled()
        {
            g_FileIndex = #move index
            g_FileIndexRoot = path
            g_FileIndexSnapshot = loaded
        }
        else if not failure.isEmpty()
        {
            g_FileIndexError = Errors.message(failure)
        }
        g_FileIndexPending = {}
        g_FileIndexRunning = false
        return failure.isEmpty()
    }, priority: .Background)
}

func registerFileIndexCommands(catalog: *Commands.Catalog) fail
{
    let index = Commands.Binding{spec: {name: "scope.files.index",
                                         title: "Index Files",
                                         description: "Open or build a file index for a folder or volume in the background.",
                                         argumentHelp: "Use --root with a folder path and --refresh to rebuild a saved index.",
                                         argumentType: IndexOptions,
                                         argumentRequired: true},
                                  invoke: func(_, arguments, _) fail
                                  {
                                      var options: IndexOptions
                                      discard try CommandLine.parse(ref options, arguments)
                                      try startFileIndex(options.root, options.refresh)
                                  }}
    let status = Commands.Binding{spec: {name: "scope.files.indexStatus",
                                          title: "File Index Status",
                                          description: "Read the current index location and background indexing state."},
                                   invoke: func(_, arguments, receive) fail
                                   {
                                       if arguments.count { fail Errors.BadParameterError{} }
                                       g_FileIndexLock.lock()
                                       defer g_FileIndexLock.unlock()
                                       if receive
                                       {
                                           try receive(IndexStatus{g_FileIndexRoot, g_FileIndexPending,
                                                                   g_FileIndexError, g_FileIndexRunning,
                                                                   g_FileIndex.count(), g_FileIndex.failures(),
                                                                   g_FileIndexSnapshot, g_FileIndex.isNamesOnly()})
                                       }
                                   }}
    let search = Commands.Binding{spec: {name: "scope.files.search",
                                          title: "Search Indexed Files",
                                          description: "Find names in the currently loaded file index.",
                                          argumentHelp: "Use --text with a name fragment and optionally --limit for the maximum paths.",
                                          argumentType: SearchOptions,
                                          argumentRequired: true},
                                   invoke: func(_, arguments, receive) fail
                                   {
                                       var options: SearchOptions
                                       discard try CommandLine.parse(ref options, arguments)
                                       let result = try searchIndexedFiles(options.text, options.limit ? Math.min(options.limit, 1000) : 200)
                                       if receive
                                       {
                                           try receive(result)
                                       }
                                   }}
    try catalog.join("scope.files", "File Index", [index, status, search])
}
