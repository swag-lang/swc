#global namespace Compress
#global public
#global #[Swag.StrictSafety]

using Core.Errors

// Why an archive is not extracted.
enum ExtractFault
{
    DestinationExists     // The destination is already there.
    UnsafePath            // A member name would leave the destination, or is not a file name.
    Link                  // The archive holds a symbolic or hard link.
    Duplicate             // Two members claim the same file, case ignored.
    TooManyEntries        // The archive holds more members than accepted.
    TooLarge              // The members unpack to more bytes than accepted.
    Truncated             // The archive does not end where its format says.
}

// The refusal of an extraction. `path` names the member concerned, when there is one.
struct ExtractError
{
    public
    {
        using base: Swag.BaseError     // Error state.
        fault:      ExtractFault       // Cause of the refusal.
        path:       string             // Name of the member, or empty.
    }
}

// The limits of an extraction.
struct ExtractOptions
{
    public
    {
        maxEntries:   u64 = 100_000     // Members accepted.
        maxTotalSize: u64 = 1024 * 1024 * 1024     // Bytes accepted once every member is unpacked.
    }
}

func extractFault(fault: ExtractFault, path: string = "")->ExtractError
{
    var message: string
    switch fault
    {
    case .DestinationExists: message = "the destination already exists"
    case .UnsafePath:        message = "a member name leaves the destination or is not a file name"
    case .Link:              message = "links are not extracted"
    case .Duplicate:         message = "two members claim the same file"
    case .TooManyEntries:    message = "the archive holds too many members"
    case .TooLarge:          message = "the members unpack to too many bytes"
    case .Truncated:         message = "the archive is truncated"
    }

    if path.count
    {
        message = unwrap mkString(Format.toString("%: %", message, path))
    }

    return {{message}, fault, unwrap mkString(path)}
}

// One member that an extraction will write.
struct ExtractMember
{
    path:         String     // Contained path, without a trailing separator.
    isDirectory:  bool
    isExecutable: bool
    size:         u64
    source:       u64     // Index of the ZIP entry, or offset of the TAR payload.
}

// The members of one archive, all accepted before anything is written.
struct ExtractPlan
{
    options:   ExtractOptions
    members:   Array!{ExtractMember}
    totalSize: u64
    claimed:   HashTable!{String, bool}     // Lowercase paths, and whether each one is a directory.
}

impl ExtractPlan
{
    // Accepts one member as the archive names it, or refuses the whole archive.
    mtd add(name: string, member: #move ExtractMember) fail
        where ends .claimed
        where ends .members
    {
        var path = name
        while Utf8.startsWith(path, "./")
        {
            path = path[2 to]
        }

        while path.count and path[path.count - 1] == '/'
        {
            path = path[until path.count - 1]
        }

        // The root of the archive is the destination itself.
        if member.isDirectory and (path.count == 0 or path == ".")
        {
            return
        }

        if not Path.isContainedPath(path)
        {
            fail extractFault(.UnsafePath, name)
        }

        if .members.count >= .options.maxEntries
        {
            fail extractFault(.TooManyEntries)
        }

        if member.size > .options.maxTotalSize - .totalSize
        {
            fail extractFault(.TooLarge, name)
        }

        // Every parent is a directory, and only a directory can be named twice.
        var key = String.from(path)
        key.makeLower(.Unicode)
        let lower = key.toString()
        for index in lower.count where lower[index] == '/'
        {
            try .claim(lower[until index], true, name)
        }

        try .claim(lower, member.isDirectory, name)
        .totalSize  += member.size
        member.path = path
        .members.add(#move member)
    }

    private mtd claim(key: string, isDirectory: bool, name: string) fail
    {
        let found = .claimed.tryFind(key)
        if not found
        {
            .claimed.add(String.from(key), isDirectory)
        }
        else if not isDirectory or not found.value
        {
            fail extractFault(.Duplicate, name)
        }
    }

    // Creates `directory`, which must not exist, and writes the members that `content` provides.
    // A failure removes the directory and everything written in it.
    mtd const write(directory: string, content: func||(*const ExtractMember)->Array!{u8} fail) fail
    {
        if Directory.exists(directory) or File.exists(directory)
        {
            fail extractFault(.DestinationExists)
        }

        if let parent = Path.directoryName(directory) where parent.count != 0
        {
            try Directory.create(parent, recurse: true)
        }

        try Directory.create(directory)
        defer #fail discard catch Directory.delete(directory, recurse: true)

        for ref member in .members
        {
            let target = Path.combine(directory, member.path)
            if member.isDirectory
            {
                try Directory.create(target, recurse: true)
                continue
            }

            try Directory.create(unwrap Path.directoryName(target), recurse: true)
            let bytes = try content(member)
            var file  = try File.open(target, .CreateNew, .Write, .Zero)
            try file.writeAll(bytes.toSlice())
            try file.closeChecked()
            if member.isExecutable
            {
                try File.makeExecutable(target)
            }
        }
    }
}
