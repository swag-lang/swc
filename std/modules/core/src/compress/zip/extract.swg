#global namespace Compress.Zip
#global public
#global #[Swag.StrictSafety]

using Core.Errors

// Unpacks every entry of `reader` into `directory`, which must not exist yet.
//
// The whole archive is checked before the first write: a name that would leave the directory, a
// link, two entries for one file or a size beyond `options` refuse it with
// [[Core.Compress.ExtractError]]. Damaged entries fail with [[Core.Compress.Zip.ZipError]]. A
// failure removes the directory. Entries that a Unix host marked executable stay executable.
//
// ```swag
// var reader = try Compress.Zip.Reader.openFile("package.zip")
// try Compress.Zip.extract(ref reader, "staging")
// ```
func extract(reader: *Reader, directory: string, options: Compress.ExtractOptions = {}) fail
{
    var plan = Compress.ExtractPlan{options: options}
    for ref entry, index in reader.entries
    {
        let name = reader.name(index)

        // Creators 3 and 19, Unix and macOS, keep the POSIX mode in the high word.
        let unixMode = entry.creator == 3 or entry.creator == 19 ? entry.externalAttributes >> 16 : 0_u32
        if (unixMode & 0xF000) == 0xA000
        {
            fail Compress.extractFault(.Link, name)
        }

        try plan.add(name, {isDirectory: Utf8.endsWith(name, "/"), isExecutable: (unixMode & 0x49) != 0,
                            size: entry.uncompressedSize, source: index})
    }

    let content = func|reader|(member: *const Compress.ExtractMember)->Array!{u8} fail
    {
        return try reader.unpack(member.source, member.size)
    }

    try plan.write(directory, content)
}
