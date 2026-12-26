#global namespace Compress.Tar
#global public
#global #[Swag.StrictSafety]

using Core.Errors

// Unpacks every member of the TAR archive held in `bytes` into `directory`, which must not exist
// yet. Decompress a compressed archive first.
//
// The whole archive is checked before the first write: a name that would leave the directory, a
// link, two members for one file, a missing end marker or a size beyond `options` refuse it with
// [[Core.Compress.ExtractError]]. Damaged headers fail with [[Core.Compress.Tar.TarError]]. A
// failure removes the directory. Members with an execute permission stay executable.
func extract(bytes: [..] const u8, directory: string, options: Compress.ExtractOptions = {}) fail
{
    var plan   = Compress.ExtractPlan{options: options}
    var reader = Reader.create(bytes)
    var entry: Entry
    while try reader.next(ref entry)
    {
        if entry.kind == .HardLink or entry.kind == .SymbolicLink
        {
            fail Compress.extractFault(.Link, entry.path)
        }

        try plan.add(entry.path, {isDirectory: entry.kind == .Directory,
                                  isExecutable: entry.hasMode and (entry.mode & 0x49) != 0,
                                  size: entry.size, source: entry.dataOffset})
    }

    if not reader.isTerminated()
    {
        fail Compress.extractFault(.Truncated)
    }

    let content = func|bytes|(member: *const Compress.ExtractMember)->Array!{u8} fail
    {
        var result: #returntype
        result.add(bytes[member.source until member.source + member.size])
        return result
    }

    try plan.write(directory, content)
}
