#global namespace File

using Core.Errors

private func validateUtf8(value: *const String) fail
{
    if not Utf8.isValid(value.toSlice())
    {
        fail Errors.InvalidFormatError{"file content is not valid UTF-8"}
    }
}

// Reads and validates a UTF-8 text file through an owned, buffered [[Core.File.FileStream]].
//
// A byte-order mark at the start of the file is skipped. Invalid UTF-8 fails with
// [[Core.Errors.InvalidFormatError]].
public struct TextReader
{
    internal
    {
        stream:        FileStream     // Owned file stream.
        buffer:        Array!{u8}     // Bytes read from the stream and not yet consumed.
        byteSeek:      u64            // Offset of the first unconsumed byte in `buffer`.
        sizeHint:      u64            // Reported bytes beyond the current buffered data.
        checkPreamble: bool           // Whether the next refill is the first one, which may start with a byte-order mark.
    }
}

impl TextReader
{
    // Refills the buffer from the stream and skips a byte-order mark on the first refill.
    mtd readBuffer() fail
        where ends .buffer
    {
        .byteSeek = 0
        .buffer.clear()
        .buffer.count = try .stream.read(unwrap .buffer.buffer, .buffer.capacity)
        .sizeHint     = .buffer.count ? .sizeHint - Math.min(.sizeHint, .buffer.count) : 0
        if not .checkPreamble
        {
            return
        }

        // A short transfer can split the mark across refills.
        const Bom = "\uFEFF"
        while .buffer.count and
              .buffer.count < Bom.count and
              Slice.equals(.buffer.toSlice(), Bom[until .buffer.count])
        {
            let count = try .stream.read(.buffer.storage() + .buffer.count, Bom.count - .buffer.count)
            if not count
            {
                .sizeHint = 0
                break
            }

            .buffer.count += count
            .sizeHint     -= Math.min(.sizeHint, count)
        }

        .checkPreamble = false
        if Text.hasBom(.buffer.toSlice(), .Utf8)
        {
            .byteSeek = Bom.count
            if .byteSeek == .buffer.count
            {
                try .readBuffer()
            }
        }
    }
}

public impl TextReader
{
    // Opens `fullName` for reading and resets the reader to the start of the file.
    //
    // The reader must be closed. A leading UTF-8 byte-order mark is skipped.
    mtd open(fullName: string) fail
        where ends .buffer
        where ends .stream
    {
        Swag.assert(not .stream.isOpen())
        var stream = try openRead(fullName)

        // Small files are read in one refill; large ones through a 64 KiB window.
        let size = try stream.size()
        .buffer.clear()
        .buffer.reserve(Math.clamp(size, 16_u64, 64 * 1024_u64))
        .stream        = #move stream
        .byteSeek      = 0
        .sizeHint      = size
        .checkPreamble = true
    }

    // Closes the reader and its stream.
    mtd close()
        where ends .stream
    {
        .stream.close()
    }

    // Reads one line into `result` and returns false at end of file.
    //
    // Line-ending bytes are consumed but not included in the result. Empty lines return true
    // with an empty string. Invalid UTF-8 in the line fails with
    // [[Core.Errors.InvalidFormatError]].
    #[Swag.Safety(.BoundCheck | .Overflow, false)]
    mtd readLine(result: *String)->bool fail
        where ends .buffer
        where ends result
    {
        result.clear()
        const HighBytes = 0x8080_8080_8080_8080_u64
        var seen = 0_u64

        if .byteSeek == .buffer.count
        {
            try .readBuffer()
            if .buffer.isEmpty()
            {
                return false
            }
        }

        for
        {
            Swag.assert(.buffer.buffer != null)
            var cursor       = .buffer.buffer + .byteSeek
            let segmentBegin = cursor
            let bufferEnd    = .buffer.buffer + .buffer.count

            // Scan eight bytes at a time for a line ending, then finish byte by byte.
            while cast(u64, (bufferEnd - cursor)) >= 8
            {
                var word: u64
                Memory.copy(cast([*] void, ref word), cast([*] const void, cursor), #sizeof(word))
                const Ones = 0x0101_0101_0101_0101_u64
                word = Math.nativeToLittleEndian(word)
                let cr = word ^ 0x0D0D_0D0D_0D0D_0D0D_u64
                let lf = word ^ 0x0A0A_0A0A_0A0A_0A0A_u64

                // A borrow can only affect bytes after the first matching lane.
                let lineEnds = (((cr - Ones) & ~cr) | ((lf - Ones) & ~lf)) & HighBytes
                if lineEnds
                {
                    let prefix = Swag.trailingZeros(lineEnds) / 8
                    seen   |= word & ((1_u64 << (prefix * 8)) - 1)
                    cursor += prefix
                    break
                }

                seen   |= word
                cursor += 8
            }

            while cursor != bufferEnd
            {
                let byte = deref cursor
                if byte == '\r' or byte == '\n'
                {
                    break
                }

                seen   |= byte
                cursor += 1
            }

            let segmentBytes = cast(u64, (cursor - segmentBegin))
            deref result += Swag.makeString(segmentBegin, segmentBytes)

            // The line continues in the next refill; at end of file it ends here.
            if cursor == bufferEnd
            {
                try .readBuffer()
                if .buffer.isEmpty()
                {
                    break
                }

                continue
            }

            // Consume the line ending too.
            .byteSeek += segmentBytes + 1

            // A '\r' followed by '\n' is one line ending, even when a refill separates them.
            if deref cursor == '\r'
            {
                if cursor + 1_u64 < bufferEnd
                {
                    if deref (cursor + 1) == '\n'
                    {
                        .byteSeek += 1
                    }
                }
                else
                {
                    try .readBuffer()
                    if .byteSeek < .buffer.count and .buffer[.byteSeek] == '\n'
                    {
                        .byteSeek += 1
                    }
                }
            }

            break
        }

        if seen & HighBytes
        {
            try validateUtf8(result)
        }

        return true
    }

    // Reads and validates the remaining file text from the current position.
    //
    // Invalid UTF-8 fails with [[Core.Errors.InvalidFormatError]].
    mtd readToEnd()->String fail
        where ends .buffer
    {
        if .checkPreamble
        {
            try .readBuffer()
        }

        // The size seen at open may be stale. Let actual reads drive further growth.
        let hint   = Math.min(.sizeHint, 64 * 1024 * 1024_u64)
        let prefix = Swag.makeSlice(.buffer.storage() + .byteSeek, .buffer.count - .byteSeek)
        .sizeHint = 0
        defer
        {
            .byteSeek = 0
            .buffer.clear()
        }

        var result: #returntype
        try readRemainingFile(ref .stream, ref result, ref result.length, prefix, hint, Swag.U64.Max)
        try validateUtf8(ref result)
        return result
    }
}
