#global public
#global namespace File
#global #[Swag.StrictSafety]

// Owns named memory files that can resolve relative references inside a common root.
//
// The root has no directory on disk. Readers of an individual file use the Core file APIs.
// Closing the folder or removing an entry invalidates its name but leaves existing readers open.
#[Swag.Opaque, Swag.NoCopy]
struct MemoryFolder
{
    private root:  String
    private files: Array!{MemoryFile}
}

impl MemoryFolder
{
    // Creates an empty process-local folder with a unique root.
    func create()->MemoryFolder fail => MemoryFolder{root: try memoryRootPath()}

    // Returns the path against which clients resolve relative names.
    mtd const path()->string => .root

    // Takes ownership of immutable bytes for a relative file path.
    //
    // Every component must be a basename. Dot segments, rooted paths and duplicate entries fail
    // with [[Core.Errors.BadParameterError]]. The caller serializes changes to this owner.
    mtd add(relative: string, bytes: #move Array!{u8}) fail
        where ends .files
    {
        var file = try MemoryFile.publish(try .entryPath(relative), #move bytes)
        .files.add(#move file)
    }

    // Removes the named entry. A missing entry has no effect. Existing streams and mappings
    // remain valid.
    mtd remove(relative: string) fail
        where ends .files
    {
        let path = try .entryPath(relative)
        for ref file, index in .files where file.path() == path
        {
            .files.removeAtOrdered(index)
            return
        }
    }

    // Releases all entries and the root name. Repeated calls are harmless.
    mtd close()
        where ends .files
    {
        .files = {}
        .root.clear()
    }

    private mtd const entryPath(relative: string)->String fail
    {
        if .root.isEmpty() or not relative.count or Path.isRooted(relative)
        {
            fail Errors.BadParameterError{"memory folder requires a relative file name"}
        }

        var normalized = String.from(relative)
        Path.normalize(ref normalized)
        for part in Tokenize.split(normalized.toString(), '/'_u8)
        {
            if not Path.isValidFileName(part)
            {
                fail Errors.BadParameterError{"invalid memory folder path component"}
            }
        }

        return Path.combine(.root, normalized)
    }
}
