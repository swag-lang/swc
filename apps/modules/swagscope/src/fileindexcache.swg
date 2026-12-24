#global internal

using Core

// Scope stores only indexes for locations whose mount permits persistent records.
struct FileIndexCache {}

impl FileIndexCache
{
    func load(index: *FileIndex.Index, fileName: string, checkpoint: maybe FileIndex.Checkpoint = null) fail
    {
        var file   = try File.MappedFile.open(fileName, share: .Read | .Delete)
        let region = try file.mapAll()
        try index.loadSnapshot(region.bytes(), checkpoint)
    }

    func loadForSearch(index: *FileIndex.Index, root: string, preferNames: bool, checkpoint: maybe FileIndex.Checkpoint = null)->bool
    {
        let metadata = catch FileIndexCache.path(root) orelse String{}
        let names    = catch FileIndexCache.path(root, namesOnly: true) orelse String{}
        let progress = preferNames ? (catch FileIndexCache.diskProgressPath(root) orelse String{}) : String{}
        let folders  = preferNames ? (catch FileIndexCache.folderSearchPath(root) orelse String{}) : String{}
        let paths    = [preferNames ? names : metadata, preferNames ? metadata : names, folders, progress]
        for path in paths where path.count
        {
            catch
            {
                try FileIndexCache.load(index, path.toString(), checkpoint)
                if index.count() and Path.equals(index.path(0), root)
                {
                    return true
                }
            }
        }

        return false
    }

    func loadForSizes(index: *FileIndex.Index, root: string, checkpoint: FileIndex.Checkpoint)->bool
    {
        let metadata = catch FileIndexCache.path(root) orelse String{}
        let folders  = catch FileIndexCache.folderSearchPath(root) orelse String{}
        let progress = catch FileIndexCache.diskProgressPath(root) orelse String{}
        for path in [metadata, folders, progress] where path.count
        {
            catch
            {
                try FileIndexCache.load(index, path.toString(), checkpoint)
                if index.count() and not index.isNamesOnly() and Path.equals(index.path(0), root)
                {
                    return true
                }
            }
        }

        return false
    }

    func path(root: string, namesOnly = false)->String fail
    {
        var privacy = File.MountPrivacy.query(root)
        discard privacy.refresh()
        if privacy.privateMode
        {
            return {}
        }

        let absolute = try Path.absolute(root)
        let digest   = Hash.Sha256.compute(cast([..] const u8, absolute.toString()))
        var name: String
        for word in digest
        {
            name += Format.toString("%{X08}", word)
        }

        name += namesOnly ? ".names.index" : ".index"
        return Path.combine(Env.getSpecialDirectory(.UserAppData), "Swag", "scope", "file-index", name)
    }

    func save(index: *const FileIndex.Index, root: string, checkpoint: maybe FileIndex.Checkpoint = null) fail
    {
        if not canPersistFileIndex()
        {
            return
        }

        let fileName = try FileIndexCache.path(root, namesOnly: index.isNamesOnly())
        if fileName.isEmpty()
        {
            return
        }

        try Directory.create(Path.directoryName(fileName) orelse "", recurse: true)
        try index.save(fileName, checkpoint)
    }

    func diskProgressPath(root: string, mft = false)->String fail
    {
        if not canPersistFileIndex()
        {
            return {}
        }

        var fileName = try FileIndexCache.path(root)
        if fileName.isEmpty()
        {
            return {}
        }

        fileName += mft ? ".disk-mft-progress" : ".disk-scan-progress"
        return fileName
    }

    func volumeProgressPath(root: string)->String fail
    {
        if not canPersistFileIndex()
        {
            return {}
        }

        let fileName = try FileIndexCache.path(root)
        return fileName.count ? Format.toString("%.mft-progress", fileName) : String{}
    }

    func folderSearchPath(root: string)->String fail
    {
        let fileName = try FileIndexCache.path(root)
        return fileName.count ? Format.toString("%.folder-search", fileName) : String{}
    }

    func saveFolderSearch(index: *const FileIndex.Index, fileName: string, checkpoint: FileIndex.Checkpoint) fail
    {
        if not fileName.count or not canPersistFileIndex()
        {
            return
        }

        try Directory.create(Path.directoryName(fileName) orelse "", recurse: true)
        try index.saveProgress(fileName, checkpoint)
    }

    func saveDiskProgress(index: *const FileIndex.Index, root: string) fail
    {
        let fileName = try FileIndexCache.diskProgressPath(root)
        if fileName.count
        {
            try Directory.create(Path.directoryName(fileName) orelse "", recurse: true)
            try index.saveProgress(fileName)
        }
    }

    func clearDiskProgress(root: string)
    {
        let directories = catch FileIndexCache.diskProgressPath(root) orelse String{}
        let packets     = catch FileIndexCache.diskProgressPath(root, mft: true) orelse String{}
        if directories.count
        {
            discard catch File.delete(directories)
        }

        if packets.count
        {
            discard catch File.delete(packets)
        }
    }
}

private struct IndexOptions
{
    #[CommandLine.ArgParams(help: "Folder or volume to index.")]
    root: String

    #[CommandLine.ArgParams(help: "Rebuild an index that is already saved.")]
    refresh: bool
}

private struct IndexStatusOptions
{
    #[CommandLine.ArgParams(help: "Indexed folder or volume to inspect. Without it, every index is listed.")]
    root: String
}

private struct SearchOptions
{
    #[CommandLine.ArgParams(help: "Name to find, or a folder path and the start of a name. End it with a slash to list the folder.")]
    text: String

    #[CommandLine.ArgParams(help: "Most paths to return.")]
    limit: u64

    #[CommandLine.ArgParams(help: "Index to search.")]
    root: String
}

func registerFileIndexCommands(catalog: *Commands.Catalog) fail
    where ends catalog
{
    let index = Commands.Binding{spec: {name: "scope.files.index",
                                        title: "Index Files",
                                        description: "Open or build a file index for a folder or volume in the background.",
                                        argumentHelp: "Use root: with a folder path and refresh: to rebuild a saved index.",
                                        argumentType: IndexOptions,
                                        argumentRequired: true},
                                 invoke: func(_, arguments, _) fail
                                 {
                                     var options: IndexOptions
                                     discard try Commands.parse(ref options, arguments)
                                     try startFileIndex(options.root, options.refresh)
                                 }}
    let status = Commands.Binding{spec: {name: "scope.files.indexStatus",
                                         title: "File Index Status",
                                         description: "Read the file index state, including whether realtime viewers have paused work.",
                                         argumentHelp: "Use root: to inspect a particular indexed folder or volume.",
                                         argumentType: IndexStatusOptions},
                                  invoke: func(_, arguments, receive) fail
                                  {
                                      var options: IndexStatusOptions
                                      discard try Commands.parse(ref options, arguments)
                                      let root = options.root.isEmpty() ? String{} : try Path.absolute(options.root)
                                      if receive
                                      {
                                          try receive(fileIndexStatus(root))
                                      }
                                  }}
    let search = Commands.Binding{spec: {name: "scope.files.search",
                                         title: "Search Indexed Files",
                                         description: "Find files and folders in a published index.",
                                         argumentHelp: "Use text: with a name or a folder path followed by a name fragment. End the text with a slash to list the folder and everything indexed under it. Use limit: for the maximum paths and root: to select an index.",
                                         argumentType: SearchOptions,
                                         argumentRequired: true},
                                  invoke: func(_, arguments, receive) fail
                                  {
                                      var options: SearchOptions
                                      discard try Commands.parse(ref options, arguments)
                                      let root   = options.root.isEmpty() ? String{} : try Path.absolute(options.root)
                                      let result = try searchIndexedFiles(options.text, options.limit ? Math.min(options.limit, 1000) : 200, root)
                                      if receive
                                      {
                                          try receive(result)
                                      }
                                  }}
    try catalog.join("scope.files", "File Index", [index, status, search])
}
