#global public
#global namespace Directory
#global #[Swag.StrictSafety]

// Selects and filters the entries returned by [[Core.Directory.enumerate]].
struct EnumerationOptions
{
    public
    {
        matchExtension: maybe string       // Extension an entry must have, dot included (e.g. ".txt")
        matchFileName:  maybe string       // Exact file name an entry must have
        skipAttributes         = File.FileAttributes.None     // Entries carrying any of these attributes are skipped
        recurse                = false     // Whether to enumerate subdirectories without following reparse points
        wantFiles              = true      // Whether to return files
        wantDirectories        = true      // Whether to return directories
        wantSpecialDirectories = false     // Whether to return the "." and ".." entries

        filter: maybe func(File.FileInfo)->bool     // Keeps only the entries for which it returns true
    }
}

// A snapshot of the capacity reported for the filesystem containing a directory.
struct VolumeSpace
{
    public
    {
        capacity:  u64     // Total bytes reported by the filesystem.
        free:      u64     // Free bytes, including any reserved space.
        available: u64     // Free bytes available to the calling process.
    }
}

// Creates `dirName` after enforcing the process sandbox.
//
// With `recurse`, every missing directory above it is created first and a directory that
// already exists is accepted, so the call states where the directory must be rather than how
// many levels are missing.
func create(dirName: string, recurse = false) fail
{
    if not dirName.count
    {
        fail Errors.BadParameterError{}
    }

    try Env.guardWrite(dirName)
    if not recurse
    {
        try createNative(dirName)
        return
    }

    if exists(dirName)
    {
        return
    }

    let parent = Path.directoryName(dirName)
    if parent != null and parent.count != 0 and parent != dirName
    {
        try create(parent, recurse: true)
    }

    // Another process may create the same directory between the check and the call.
    catch createNative(dirName) as e
    {
        if not exists(dirName)
        {
            fail e
        }
    }
}

// Deletes `dirName`, optionally deleting its complete contents first.
//
// Recursive deletion is not atomic: entries removed before a later failure stay removed.
// Directory reparse points, including the requested root, are removed without traversing their targets.
func delete(dirName: string, recurse = false) fail
{
    if not dirName.count
    {
        fail Errors.BadParameterError{}
    }

    // A trailing slash or '/.' makes a native no-follow query resolve a link's target.
    // Strip only these directory suffixes before inspecting or removing the named entry;
    // keep '..' and every intermediate component for the filesystem to resolve.
    var path = dirName
    let root = cast(u64, Path.rootLength(path))
    while path.count > root
    {
        if Path.isDirectorySeparator(path[path.count - 1])
        {
            path = path[until path.count - 1]
        }
        else if path.count >= root + 2 and
                path[path.count - 1] == '.' and
                Path.isDirectorySeparator(path[path.count - 2])
        {
            path = path[until path.count - 1]
        }
        else
        {
            break
        }
    }

    try Env.guardWrite(path, followFinalEntry: false)

    if recurse
    {
        if (try File.attributes(path)).has(File.FileAttributes.ReparsePoint)
        {
            try deleteEmptyNative(path)
            return
        }

        let entries = try enumerate(path, {})
        for entry in entries
        {
            if entry.isDirectory()
            {
                if entry.attributes.has(File.FileAttributes.ReparsePoint)
                {
                    try deleteEmptyNative(entry.fullName)
                }
                else
                {
                    try delete(entry.fullName, recurse: true)
                }
            }
            else
            {
                try File.delete(entry.fullName)
            }
        }
    }

    try deleteEmptyNative(path)
}

// Returns the entries of `dirName` selected by `options`, or an empty array when `dirName` is null.
// A missing directory or a native enumeration failure reports an error. An entry or a subdirectory that another
// program deletes meanwhile is left out.
//
// When both `matchExtension` and `matchFileName` are set, an entry matching either one is kept.
func enumerate(dirName: maybe string, options: EnumerationOptions)->Array!{File.FileInfo} fail
{
    var result: #returntype
    if dirName == null
    {
        return result
    }

    if not dirName.count
    {
        fail Errors.BadParameterError{}
    }

    var stack: Array!{String}
    stack.add(dirName)
    var isRoot = true
    while not stack.isEmpty()
    {
        var toScan = stack.popBack()
        if Path.VolumeSeparator != 0 and toScan.back() == Path.VolumeSeparator
        {
            toScan += Path.DirectorySeparator
        }

        var entries = catch enumerateOneNative(toScan) as error
        {
            if not isRoot and error is Errors.FileNotFoundError
            {
                continue
            }

            fail error
        }

        isRoot = false
        for ref entry in entries
        {
            let fileName = Path.fileName(entry.fullName) orelse ""
            let special  = fileName == "." or fileName == ".."
            let isDir    = entry.isDirectory()

            if isDir and
               not special and
               options.recurse and
               not entry.attributes.has(File.FileAttributes.ReparsePoint)
            {
                stack.add(entry.fullName)
            }

            var wanted: bool
            if special
            {
                wanted = options.wantSpecialDirectories
            }
            else if isDir
            {
                wanted = options.wantDirectories
            }
            else
            {
                wanted = options.wantFiles
            }

            if not wanted or entry.attributes & options.skipAttributes
            {
                continue
            }

            if options.matchExtension or options.matchFileName
            {
                let matchesExtension = options.matchExtension and
                                       Path.hasExtension(entry.fullName, options.matchExtension orelse "")
                let matchesFileName = options.matchFileName and fileName == options.matchFileName
                if not matchesExtension and not matchesFileName
                {
                    continue
                }
            }

            if options.filter and not options.filter(entry)
            {
                continue
            }

            result.add(#move deref entry)
        }
    }

    return result
}

// Returns the files of `dirName`, optionally restricted to one extension and extended to its subdirectories.
func enumerateFiles(dirName: string, matchExtension: maybe string = null, recurse = false)->Array!{File.FileInfo} fail
{
    return try enumerate(dirName, {matchExtension: matchExtension, wantDirectories: false, recurse: recurse})
}

// Returns the paths of direct nondirectory entries, without requesting full file metadata.
// A resolvable symbolic link to a directory is excluded, as with [[enumerateFiles]].
func enumerateFilePaths(dirName: string)->Array!{String} fail
{
    #static if #os == Swag.TargetOs.Linux
    {
        if not dirName.count
        {
            fail Errors.BadParameterError{}
        }

        return try enumerateFilePathsNative(dirName)
    }
    else
    {
        var result: #returntype
        var files = try enumerateFiles(dirName)
        result.reserve(files.count)
        for ref file in files
        {
            result.add(#move file.fullName)
        }

        return result
    }
}

// Returns the subdirectories of `dirName`, optionally restricted to one extension and extended to their own subdirectories.
func enumerateDirectories(dirName: string, matchExtension: maybe string = null, recurse = false)->Array!{File.FileInfo} fail
{
    return try enumerate(dirName, {matchExtension: matchExtension, wantFiles: false, recurse: recurse})
}
