#global internal
#global namespace FileIndex

private const ProgressMagic = 0x3154464D47415753_u64

// Each frame contains a complete native reply, including its continuation cursor.
struct VolumeProgress
{
    stream: File.FileStream
    stamp:  JournalStamp
}

impl VolumeProgress
{
    mtd open(path: string, journal: JournalStamp, firstUsn: s64) fail
        where ends .stream
    {
        .stream = try File.open(path, .OpenOrCreate, .ReadWrite, .Zero)
        var header: [3] u64
        let bytes = Swag.makeSlice(cast([*] u8, ref header[0]), #sizeof(header))
        if (try .stream.readExact(bytes)) and header[0] == ProgressMagic and header[1] == journal.id
        {
            let next = cast(s64, header[2])
            if next >= firstUsn and next <= journal.next
            {
                .stamp = {journal.id, next}
                return
            }
        }

        try .reset(journal)
    }

    mtd reset(journal: JournalStamp) fail
    {
        try .stream.resize(0)
        let header = [ProgressMagic, journal.id, cast(u64, journal.next)]
        try .stream.writeAll(Swag.makeSlice(cast([*] const u8, ref header[0]), #sizeof(header)))
        .stamp = journal
    }

    mtd read(buffer: [..] u8)->u32 fail
    {
        let start = try .stream.position()
        var length: u32
        if not (try .stream.readValue(ref length))
        {
            if (try .stream.position()) != start
            {
                try .stream.resize(start)
            }

            return 0
        }

        if length < 8 or length > buffer.count
        {
            fail Errors.BadParameterError{"The NTFS checkpoint has an invalid batch length"}
        }

        if not (try .stream.readExact(buffer[until length]))
        {
            try .stream.resize(start)
            return 0
        }

        return length
    }

    mtd append(bytes: [..] const u8) fail
    {
        let length = cast(u32, bytes.count)
        try .stream.writeAll(Swag.makeSlice(cast([*] const u8, ref length), #sizeof(length)))
        try .stream.writeAll(bytes)
    }
}
