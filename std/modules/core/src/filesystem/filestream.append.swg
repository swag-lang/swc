#global public
#global namespace File
#global #[Swag.StrictSafety, Swag.NeverLocks]

impl FileStream
{
    // Reads at most `count` bytes, appends them to `output`, and returns how many were read.
    //
    // A short read may mean end of file or a partial read from the host, as for [[Core.File.FileStream.read]]. The room for
    // `count` bytes is made first, as [[Core.Array.grow]] does it: reserve before to choose the capacity. A read that fails
    // leaves the bytes of `output` as they were.
    mtd appendTo(output: *Array!{u8}, count: u64)->u64 fail
        where ends output
        where locks Core
    {
        let start = output.count
        #[Swag.Trusted("Only the bytes that the read wrote stay in the array, and nothing reads the others before")]
        {
            let room = output.emplaceSlice(count)
            defer #fail output.truncate(start)
            let written = try .read(room)
            output.truncate(start + written)
            return written
        }
    }

    // Reads at most `count` bytes, appends them to `output`, and returns how many were read, as for an array.
    //
    // The bytes are not checked: the caller knows that they are UTF-8, or repairs them.
    mtd appendTo(output: *String, count: u64)->u64 fail
        where ends output
        where locks Core
    {
        let start = output.count
        #[Swag.Trusted("Only the bytes that the read wrote stay in the string, and nothing reads the others before")]
        {
            let room = output.emplaceSlice(count)
            defer #fail output.truncate(start)
            let written = try .read(room)
            output.truncate(start + written)
            return written
        }
    }

    // Reads `count` bytes, appends them to `output`, and returns whether the stream supplied all of them.
    //
    // Short reads are retried until the stream ends. Otherwise, and when the read fails, the bytes of `output` stay as they
    // were, but the position of the stream follows the bytes read.
    mtd appendExactTo(output: *Array!{u8}, count: u64)->bool fail
        where ends output
        where locks Core
    {
        let start = output.count
        #[Swag.Trusted("The bytes stay in the array only when the read wrote all of them, and nothing reads them before")]
        {
            let room = output.emplaceSlice(count)
            defer #fail output.truncate(start)
            if try .readExact(room)
            {
                return true
            }

            output.truncate(start)
            return false
        }
    }
}
