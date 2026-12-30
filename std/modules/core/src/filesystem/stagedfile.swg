#global public
#global namespace File
#global #[Swag.StrictSafety]

using Core.Errors

// Start of the name of every file that [[Core.File.stage]] writes beside its target.
const StagedFilePrefix = ".swag-stage-"

// A new version of a file, written beside it and put in place with one rename.
//
// Write the whole content to `path`, with any writer that takes a file name, then call `commit`.
// Readers see the previous file or the new one, never a part of either, and a failure or a power
// loss leaves the previous file whole. A value dropped without a commit deletes what was written.
//
// The new file takes the place of the directory entry: a link at `target` is replaced, not followed.
// On Linux it receives the permissions of the file it replaces.
//
// ```swag
// var staged = File.stage("settings.txt")
// try File.writeAllText(staged.path, "theme = paper")
// try staged.commit()
// ```
#[Swag.NoCopy]
struct StagedFile
{
    public readonly
    {
        target: String     // File that the commit creates or replaces.
        path:   String     // File to write, in the directory of the target.
    }

    private pending: bool
}

impl StagedFile
{
    // Deletes the written file when it was not committed.
    mtd opDrop()
    {
        if .pending
        {
            discard catch delete(.path.toString())
        }
    }

    // Writes the staged file to the disk, then renames it over the target.
    //
    // When `replace` is false, an existing target makes the commit fail and is preserved. Pass
    // `durable` as false only for data that can be produced again, such as a cache: the rename
    // still hides a partial write from readers, but a power loss can leave the new file incomplete.
    // After a failure the value still owns the staged file, so the call can be made again.
    mtd commit(replace = true, durable = true) fail
    {
        if not .pending
        {
            fail BadParameterError{"the staged file is already committed"}
        }

        if durable
        {
            var stream = try open(.path.toString(), .Open, .Write, .Read)
            try stream.flush()
            try stream.closeChecked()
        }

        if replace
        {
            try keepPermissions(.target.toString(), .path.toString())
        }

        try move(.target.toString(), .path.toString(), replace)
        .pending = false
    }
}

// Prepares a new version of `target`. No file is created before the caller writes `path`.
//
// The staged name ends in `.tmp`, so that code listing a directory by extension does not take it
// for a finished file. Pass `keepExtension` for a writer that chooses its format from the name.
func stage(target: string, keepExtension = false)->StagedFile
{
    var name = String.from(StagedFilePrefix)
    name.appendFormat("%", Guid128.random())
    name.append(keepExtension ? Path.extension(target) orelse "" : ".tmp")
    var result: #returntype
    result.target.append(target)
    result.path    = Path.combine(Path.directoryName(target), name.toString())
    result.pending = true
    return result
}

// Returns whether the name of `path` is the one of a file that a commit has not put in place yet.
func isStagedPath(path: string)->bool => Utf8.startsWith(Path.fileName(path) orelse "", StagedFilePrefix)

// Replaces `fullName` with all of `buffer` in one step, as [[Core.File.StagedFile]] describes.
func writeAllBytesAtomic(fullName: string, buffer: [..] const u8, replace = true) fail
{
    var staged = stage(fullName)
    try writeAllBytes(staged.path.toString(), buffer)
    try staged.commit(replace)
}

// Replaces `fullName` with every chunk of `buffer`, in order, in one step.
func writeAllBytesAtomic(fullName: string, buffer: ConcatBuffer, replace = true) fail
{
    var staged = stage(fullName)
    try writeAllBytes(staged.path.toString(), buffer)
    try staged.commit(replace)
}

// Replaces `fullName` with the UTF-8 bytes of `text` in one step.
func writeAllTextAtomic(fullName: string, text: string, replace = true)->void fail =>
    try writeAllBytesAtomic(fullName, cast([..] const u8, text), replace)
