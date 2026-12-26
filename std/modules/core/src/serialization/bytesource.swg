#global public

using Core.Errors

// Presents bytes scattered through a file or a memory block as one contiguous stream.
//
// A container can interleave the packets of several streams and cut one coded unit into many of
// them. A layout maps offsets of one such stream onto the stored bytes, so that a consumer reads
// it through [[Core.ByteSource]] as if it were a file of its own.
//
// Several sources can share a layout, also from different threads: `read` must not change it.
interface IByteLayout
{
    // Returns the size of the presented stream, in bytes.
    mtd const size()->u64

    // Fills `buffer` with the presented bytes starting at `offset`.
    //
    // `stored` gives access to the stored bytes through [[Core.ByteSource.readStored]] only. The
    // range lies within the presented size.
    mtd const read(stored: *ByteSource, offset: u64, buffer: [..] u8) fail
}

// Reads the bytes of a stream held in a file or in memory, through one cursor and one window.
//
// Reads, seeks and peeks have the same cursor contract for both kinds of source.
// A file source keeps one read window alive and nothing else,
// so decoding costs the same memory whether the file holds ten frames or ten hours of them,
// and a read larger than the window goes straight to its destination rather than through it.
//
// A memory source borrows its bytes: they must stay valid and unchanged until the source is
// closed. [[Core.ByteStream]] is the cursor for bytes that are already in memory; this is what a
// codec reads a file of any size through.
//
// A read that runs past the end of the stream fails with [[Core.Errors.InvalidFormatError]],
// because a decoder computing such an offset is reading a truncated stream.
#[Swag.NoCopy]
struct ByteSource
{
    internal
    {
        stream:       File.FileStream             // Open file, when the source reads from a file.
        memory:       maybe [..] const u8         // Borrowed bytes, when the source reads from memory.
        fileName:     String                      // File the source reads, empty for a memory source.
        window:       Array!{u8}                  // Read-ahead storage. Only the first `windowCount` bytes are valid.
        windowStart:  u64                         // Stream offset of the first byte held in the window.
        windowCount:  u64                         // Number of valid bytes in the window.
        filePosition: u64                         // Native cursor, or U64.Max after an incomplete read.
        cursor:       u64                         // Read position in the stream.
        length:       u64                         // Total size of the stream, in bytes.
        layout:       maybe const IByteLayout     // Mapping of the stream onto the stored bytes, when they differ.
        isFile:       bool                        // Whether the source reads from `stream`.
        isMemory:     bool                        // Whether the source reads from `memory`.
    }
}

impl ByteSource
{
    // Size of the read window of a file source, in bytes.
    //
    // It bounds the memory a source of any length uses, and it is the threshold from which a
    // read goes straight to its destination instead of being copied twice.
    const WindowSize = 64 * 1024_u64

    // Opens `fileName` for streaming reads.
    //
    // The file stays open until the source is closed, and it must remain available and
    // unchanged until then. `share` controls access by other handles; allowing a writer does
    // not relax this lifetime rule. Pause it while inspecting a flushed file prefix.
    //
    // With a `layout`, the source reads the stream it presents instead of the file itself. The
    // layout is borrowed and must outlive the source.
    func openFile(fileName: string, share: File.FileShare = .Read, layout: maybe const IByteLayout = null)->ByteSource fail
        where result from layout
    {
        var result: #returntype
        result.stream   = try File.open(fileName, .Open, .Read, share)
        result.length   = try result.stream.size()
        result.fileName = fileName
        result.isFile   = true
        result.present(layout)
        return result
    }

    // Borrows `bytes` as one complete stream.
    func openMemory(bytes: [..] const u8)->ByteSource
    {
        var result: #returntype
        result.memory   = bytes
        result.length   = bytes.count
        result.isMemory = true
        return result
    }

    // Opens the bytes this source stores again, presented through `layout`.
    //
    // The result has its own cursor and window. A file is opened a second time and must still be
    // the one this source holds; the bytes of a memory source stay borrowed. `share` applies to
    // the new file handle. The layout is borrowed and must outlive the result. A closed source
    // fails with [[Core.Errors.BadParameterError]].
    mtd const openLayout(layout: const IByteLayout, share: File.FileShare = .Read)->ByteSource fail
        where result from me or layout
    {
        var result: #returntype
        if .isFile
        {
            result = try openFile(.fileName, share, layout)
            if not (try result.fileVersion()).sameFile(try .fileVersion())
            {
                fail InvalidFormatError{"byte source file was replaced while it was open"}
            }

            return result
        }

        if not .isMemory
        {
            fail BadParameterError{"byte source has no open stream"}
        }

        result = openMemory(.borrowedBytes())
        result.present(layout)
        return result
    }

    // Returns the bytes of a memory source. A stream of no bytes can have no storage at all.
    private mtd const borrowedBytes()->[..] const u8
    {
        return .memory orelse []
    }

    private mtd present(layout: maybe const IByteLayout)
    {
        .layout = layout
        if layout
        {
            .length = layout.size()
        }
    }

    // Releases the file or the borrowed bytes and leaves an empty source; repeated calls do nothing.
    //
    // A source that leaves scope closes itself; calling this earlier is how a reader releases a
    // file before its own value goes away.
    mtd close()
        where ends me
    {
        Swag.drop(me, 1)
        Swag.init(me, 1)
    }

    // Reports whether the source still has a stream to read.
    mtd const isOpen()->bool => .isFile ? .stream.isOpen() : .isMemory

    // Returns the file this source reads, or an empty string for a memory source.
    mtd const path()->string => .fileName

    // Observes the version of the regular file held by this source.
    //
    // The query uses the open file handle and leaves the cursor and read window unchanged.
    // Memory and closed sources fail with [[Core.Errors.BadParameterError]].
    mtd const fileVersion()->File.Version fail => try .stream.version()

    // Maps the file source as one read-only region.
    //
    // The region covers the length recorded at open and leaves the cursor and read window
    // unchanged. It owns its file resources and remains valid after this source is closed.
    // Memory and closed sources, and sources with a layout, fail with
    // [[Core.Errors.BadParameterError]].
    mtd mapFile()->File.MappedRegion fail
        where result from nothing
    {
        if not .isFile or .layout
        {
            fail BadParameterError{}
        }

        return try File.mapStream(ref .stream, 0, .length, .Read)
    }

    // Returns the total size of the stream, in bytes.
    mtd const size()->u64 => .length

    // Returns the read position, in bytes from the start of the stream.
    mtd const position()->u64 => .cursor

    // Returns the number of bytes between the read position and the end of the stream.
    mtd const remaining()->u64 => .length - .cursor

    // Reports whether the read position reached the end of the stream.
    mtd const isAtEnd()->bool => .cursor >= .length

    // Moves the read position to `offset` bytes from the start of the stream.
    //
    // Seeking to the end of the stream is valid; seeking past it fails.
    mtd seek(offset: u64) fail
    {
        if offset > .length
        {
            fail InvalidFormatError{"byte source offset runs past the end of the stream"}
        }

        .cursor = offset
    }

    // Advances the read position by `count` bytes.
    mtd skip(count: u64) fail
    {
        if count > .remaining()
        {
            fail InvalidFormatError{"byte source ends before the skipped bytes"}
        }

        .cursor += count
    }

    // Reads at most as many bytes as `buffer` holds and returns how many were read.
    //
    // The count is smaller than the buffer only when the stream ends first, and zero once the
    // read position is at the end. Fails when the file turns out shorter than it was when the
    // source opened it.
    mtd read(buffer: [..] u8)->u64 fail
        where ends .window
    {
        let wanted = Math.min(buffer.count, .remaining())
        if not wanted
        {
            return 0
        }

        if not .isWindowed()
        {
            Slice.copy(buffer[until wanted], .borrowedBytes()[.cursor until .cursor + wanted])
            .cursor += wanted
            return wanted
        }

        var done = 0_u64
        while done < wanted
        {
            let missing = wanted - done
            if .hasWindowBytes(1)
            {
                let available = Math.min(missing, .windowStart + .windowCount - .cursor)
                let offset    = .cursor - .windowStart
                Slice.copy(buffer[done until done + available], .window.toSlice()[offset until offset + available])
                done    += available
                .cursor += available
                continue
            }

            // A payload larger than the window is read once, so buffering it would copy every
            // byte twice and evict a window the header parser still uses.
            if wanted >= WindowSize
            {
                try .fetch(buffer[done until done + missing])
                .cursor += missing
                return wanted
            }

            try .fillWindow(missing)
        }

        return wanted
    }

    // Reads exactly as many bytes as `buffer` holds.
    //
    // Fails when the stream ends first, and leaves the read position unspecified in that case: a
    // decoder that hits the end of a stream reopens or seeks rather than resuming.
    mtd readExact(buffer: [..] u8) fail
        where ends .window
    {
        if buffer.count > .remaining()
        {
            fail InvalidFormatError{"byte source ends before the requested bytes"}
        }

        discard try .read(buffer)
    }

    // Reads one byte.
    mtd readByte()->u8 fail
        where ends .window => try .readNative!{u8}()

    // Reads one value of type `T` laid out as the host stores it.
    //
    // This is the read for a binary layout declared as a struct, or for an integer whose byte
    // order is the host's. Use [[Core.ByteSource.readLittleEndian]] or
    // [[Core.ByteSource.readBigEndian]] for a persisted or transmitted integer.
    // Fails with [[Core.Errors.BadParameterError]] for any other type than a number or a struct of
    // numbers: chosen bytes would make an address, or a value that the type does not have.
    // If the value cannot be read, the logical position stays at its start.
    mtd readNative!{T}()->T fail
        where ends .window
    {
        #static if not Slice.isRecordValue(T)
        {
            fail BadParameterError{"byte source native reads require a number or a struct of numbers"}
        }
        else if not #sizeof(T)
        {
            return {}
        }
        else
        {
            let cached = try .readCached(#sizeof(T))
            if cached
            {
                return Slice.loadAt!{T}(cached)
            }

            let start = .cursor
            defer #fail .cursor = start
            var bytes: [#sizeof(T)] u8
            try .readExact(bytes)
            return Slice.loadAt!{T}(bytes)
        }
    }

    // Consumes a contiguous value already in memory, or leaves the cursor for the slow path.
    #[Swag.Inline]
    private mtd readCached(count: u64)->maybe [..] const u8 fail
    {
        if count > .remaining()
        {
            fail InvalidFormatError{"byte source ends before the requested bytes"}
        }

        let start = .cursor
        let end   = start + count
        if not .isWindowed()
        {
            .cursor = end
            return .borrowedBytes()[start until end]
        }

        if .hasWindowBytes(count)
        {
            .cursor = end
            return .window.toSlice()[start - .windowStart until end - .windowStart]
        }

        return null
    }

    // Reads a little-endian integer of type `T`.
    mtd readLittleEndian!{T}()->T fail
        where ends .window => Math.littleEndianToNative(try .readNative!{T}())

    // Reads a big-endian integer of type `T`.
    mtd readBigEndian!{T}()->T fail
        where ends .window => Math.bigEndianToNative(try .readNative!{T}())

    // Reads bytes up to the next line feed and returns the line without its terminator.
    //
    // A trailing carriage return is removed, so a stream written with either end-of-line
    // convention parses the same. `maxBytes` limits bytes before the line feed, including a
    // trailing carriage return. Fails when that count exceeds `maxBytes` or the stream ends
    // before the terminator, which is how a text header of a binary stream stays bounded.
    mtd readLine(maxBytes: u64)->String fail
        where ends .window
    {
        var result: #returntype
        var consumed = 0_u64
        while true
        {
            let bytes   = try .peek(1)
            let allowed = maxBytes - consumed
            let span    = allowed < bytes.count ? allowed + 1 : bytes.count
            let newline = Slice.findLinear(bytes[until span], '\n'_u8)
            if newline != Swag.U64.Max
            {
                result.append(cast(string, bytes[until newline]))
                .cursor += newline + 1
                if not result.isEmpty() and result.back() == '\r'
                {
                    result.removeBack()
                }

                return result
            }

            .cursor += span
            if span > allowed
            {
                fail InvalidFormatError{"byte source line exceeds its maximum length"}
            }

            result.append(cast(string, bytes[until span]))
            consumed += span
        }
    }

    // Returns the bytes at the read position without consuming them.
    //
    // The slice holds at least `count` bytes, and every further byte the source already holds
    // after them: a memory source returns everything up to the end of the stream, a file source
    // whatever its window covers. A scanner that walks frame headers therefore asks for the
    // header it needs and reads ahead as far as the window goes at no cost. Fails when fewer
    // than `count` bytes remain.
    //
    // The slice borrows the source's own storage and stays valid until the next read, seek,
    // skip, or peek on it. A file source grows its window to hold `count` bytes when they do not
    // fit, so a caller bounds `count` to bound its memory.
    mtd peek(count: u64)->[..] const u8 fail
        where ends .window
    {
        if count > .remaining()
        {
            fail InvalidFormatError{"byte source ends before the requested bytes"}
        }

        if .isAtEnd()
        {
            return []
        }

        if not .isWindowed()
        {
            return .borrowedBytes()[.cursor until .length]
        }

        let needed = Math.max(1_u64, count)
        if not .hasWindowBytes(needed)
        {
            try .fillWindow(needed)
        }

        let offset = .cursor - .windowStart
        return .window.toSlice()[offset until .windowCount]
    }

    // The requested count is already bounded by the bytes remaining in the source.
    #[Swag.Inline]
    private mtd const hasWindowBytes(count: u64)->bool
    {
        return .cursor >= .windowStart and .cursor + count <= .windowStart + .windowCount
    }

    // Refills the window from the read position, with at least `wanted` bytes when they remain.
    private mtd fillWindow(wanted: u64) fail
        where ends .window
    {
        let count = Math.min(Math.max(WindowSize, wanted), .remaining())
        .window.reserve(count)
        .window.clear()
        .windowCount = 0
        try .fetch(.window.emplaceSlice(count))
        .windowStart = .cursor
        .windowCount = count
    }

    // Fills `buffer` with stored bytes starting at `offset`, whatever layout presents them.
    //
    // The cursor and the read window do not change. This is how a [[Core.IByteLayout]] reads; the
    // offset is one of the file or of the memory block. Fails when the range runs past the end.
    mtd readStored(offset: u64, buffer: [..] u8) fail
    {
        if .isMemory
        {
            let bytes = .borrowedBytes()
            if offset > bytes.count or buffer.count > bytes.count - offset
            {
                fail InvalidFormatError{"byte source ends before the requested bytes"}
            }

            Slice.copy(buffer, bytes[offset until offset + buffer.count])
            return
        }

        if not (try .stream.readFileRangeTrackingPosition(offset, buffer, ref .filePosition))
        {
            fail InvalidFormatError{"byte source ends before the requested bytes"}
        }
    }

    // Only plain memory is read in place: a file and a layout both go through the window.
    #[Swag.Inline]
    private mtd const isWindowed()->bool => .isFile or .layout != null

    // Reads presented bytes at the cursor, past the window.
    private mtd fetch(buffer: [..] u8) fail
    {
        if .layout
        {
            try .layout.read(me, .cursor, buffer)
            return
        }

        try .readStored(.cursor, buffer)
    }
}
