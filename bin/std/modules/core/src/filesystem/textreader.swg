#global namespace File

using Core.Errors

private func validateUtf8(value: const *String) fail
{
    if not Utf8.isValid(value[].toSlice())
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
        checkPreamble: bool           // Whether the next refill is the first one, which may start with a byte-order mark.
    }
}

impl TextReader
{
    // Refills the buffer from the stream and skips a byte-order mark on the first refill.
    mtd readBuffer() fail
    {
        .byteSeek     = 0
        .buffer.count = try .stream.read(unwrap .buffer.buffer, .buffer.capacity)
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
                break
            }

            .buffer.count += count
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
    {
        Swag.assert(not .stream.isOpen())
        var stream = try openRead(fullName)

        // Small files are read in one refill; large ones through a 64 KiB window.
        let capacity = Math.clamp(try stream.size(), 16_u64, 64 * 1024_u64)
        .buffer.clear()
        .buffer.reserve(capacity)
        .stream        = #move stream
        .byteSeek      = 0
        .checkPreamble = true
    }

    // Closes the reader and its stream.
    mtd close()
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
    {
        result.clear()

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
                Memory.copy(cast([*] void, &word), cast(const [*] void, cursor), #sizeof(word))
                if Math.hasByte(word, '\r') or Math.hasByte(word, '\n')
                {
                    break
                }

                cursor += 8
            }

            while cursor != bufferEnd and cursor[] != '\r' and cursor[] != '\n'
            {
                cursor += 1
            }

            let segmentBytes = cast(u64, (cursor - segmentBegin))
            result[] += Swag.makeString(segmentBegin, segmentBytes)

            // The line continues in the next refill; at end of file it ends here.
            if cursor == bufferEnd
            {
                try .readBuffer()
                if .buffer.isEmpty()
                {
                    try validateUtf8(result)
                    return true
                }

                continue
            }

            // Consume the line ending too.
            .byteSeek += segmentBytes + 1

            // A '\r' followed by '\n' is one line ending, even when a refill separates them.
            if cursor[] == '\r'
            {
                if cursor + 1_u64 < bufferEnd
                {
                    if (cursor + 1)[] == '\n'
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

        try validateUtf8(result)
        return true
    }

    // Reads and validates the remaining file text from the current position.
    //
    // Invalid UTF-8 fails with [[Core.Errors.InvalidFormatError]].
    mtd readToEnd()->String fail
    {
        var result: #returntype
        if .byteSeek == .buffer.count
        {
            try .readBuffer()
        }

        while .byteSeek < .buffer.count
        {
            let remainingBytes = .buffer.count - .byteSeek
            result.append(Swag.makeString(.buffer.storage() + .byteSeek, remainingBytes))
            try .readBuffer()
        }

        try validateUtf8(&result)
        return result
    }
}
