#global public
#global #[Swag.StrictSafety]

using Core.Errors

// Writes the bytes of a stream to a file or to memory, through one cursor and one window.
//
// An encoder receives one of these and appends to it piece by piece. A file sink holds one
// small write window and never accumulates the stream, so writing a long one costs the memory
// of one piece rather than the memory of the result; a piece larger than the window goes
// straight to the file.
//
// A memory sink borrows its destination buffer: keep it valid and write to it only through the
// sink until closing it. It holds the whole stream, which only a bounded result should ask for.
#[Swag.NoCopy]
struct ByteSink
{
    internal
    {
        stream: File.FileStream      // Open file, when the sink writes to a file.
        #[Swag.View]
        buffer:       maybe *ConcatBuffer     // Borrowed destination, when the sink writes to memory.
        origin:       u64            // Count of bytes that the borrowed buffer held when the sink took it.
        fileName:     String         // File the sink writes, empty for a memory sink.
        pending:      Array!{u8}     // Window of the bytes not yet handed to the file, whole from the first write on.
        pendingCount: u64            // Number of valid bytes in the write window.
        written:      u64            // Total number of bytes accepted by this sink.
        isFile:       bool           // Whether the sink writes to `stream`.
        failed:       bool           // Whether a file operation failed after I/O began.
    }
}

impl ByteSink
{
    // Size of the write window of a file sink, in bytes.
    //
    // Markers and headers are a few bytes each and would otherwise be one write call apiece; a
    // piece of at least this size goes straight to the file instead.
    const WindowSize = 64 * 1024_u64

    // Creates `fileName`, replacing any existing file.
    //
    // `share` controls access by other handles; the default keeps exclusive ownership.
    func createFile(fileName: string, share: File.FileShare = .Zero)->ByteSink fail
        where result from nothing
    {
        with var result: #returntype
        {
            .stream   = try File.open(fileName, .Create, .Write, share)
            .fileName = fileName
            .isFile   = true
        }

        return result
    }

    // Opens an existing file for continued writing at its current end.
    //
    // `position` and `patch` use absolute file offsets, including the bytes already present.
    // The file is left untouched until a write or patch succeeds; a missing file is an error.
    // `share` controls access by other handles; the default keeps exclusive ownership.
    func openAppendFile(fileName: string, share: File.FileShare = .Zero)->ByteSink fail
        where result from nothing
    {
        with var result: #returntype
        {
            .stream  = try File.open(fileName, .Open, .ReadWrite, share)
            .written = try .stream.size()
            try .stream.seek(.Begin, .written)
            .fileName = fileName
            .isFile   = true
        }

        return result
    }

    // Appends the stream to `buffer`.
    //
    // Whatever `buffer` already holds stays untouched, and stream offsets remain relative to the
    // first byte this sink writes, so a codec computes them the same way on both backings.
    // The buffer's cursor moves to its end before the sink starts writing.
    func createMemory(buffer: *ConcatBuffer)->ByteSink
    {
        buffer.advance(buffer.count() - ConcatBuffer.offsetOf(buffer.position()))
        with var result: #returntype
        {
            .buffer = buffer
            .origin = buffer.count()
        }

        return result
    }

    // Returns the file this sink writes, or an empty string for a memory sink.
    mtd const path()->string => .fileName

    // Returns the logical offset after all bytes accepted by this sink.
    //
    // For a file sink this is not a guarantee that the destination contains that many bytes:
    // after an I/O failure, the destination may contain a partial write and the sink is unusable.
    mtd const position()->u64 => .written

    // Appends `bytes` to the stream.
    //
    // Fails with [[Core.Errors.OverflowError]] before appending if the stream position would
    // exceed U64.Max. A file I/O failure can leave a partial destination; after one, this sink
    // is closed and later writes, patches, and flushes fail with [[Core.Errors.BadParameterError]].
    mtd write(bytes: [..] const u8) fail
        where ends .buffer
        where ends .pending
        where ends .stream
    {
        let count = bytes.count
        try .requireWritable(count)
        if not count
        {
            return
        }

        if not .isFile
        {
            .buffer!.addBytes(bytes, contiguous: false)
            .written += count
            return
        }

        // Large payloads go straight to the file. Pending bytes can share the same transfer.
        if count >= WindowSize
        {
            let prefix = .pendingCount ? .pendingBytes() : null
            try .writeFileAll(bytes, prefix)
            .pendingCount = 0
            .written      += count
            return
        }

        try .prepareFileWrite(count)
        Slice.copy(.nextBytes(count), bytes)
        .pendingCount += count
        .written      += count
    }

    // Appends three borrowed spans in order as separate writes.
    //
    // The spans must remain valid and apart from the sink's storage until the call returns.
    // An empty span checks whether the sink is open and leaves the position unchanged.
    // If a write fails, the logical position still counts the spans already accepted.
    mtd write(first, second, third: [..] const u8) fail
        where ends .buffer
        where ends .pending
        where ends .stream
        where .buffer apart from first, second, third
        where .pending apart from first, second, third
        where .stream apart from first, second, third
    {
        try .write(first)
        try .write(second)
        try .write(third)
    }

    // Returns the bytes that the file does not have yet.
    private mtd pendingBytes()->[..] u8 => .pending.toSlice()[until .pendingCount]

    // Returns the next `count` bytes of the window, which 'prepareFileWrite' made ready.
    #[Swag.Inline]
    private mtd nextBytes(count: u64)->[..] u8 => .pending.toSlice()[.pendingCount until .pendingCount + count]

    // Makes room for `count` bytes in the window, which is written first when it has none.
    #[Swag.Inline]
    private mtd prepareFileWrite(count: u64) fail
        where ends .pending
        where ends .stream
    {
        if .pendingCount + count > WindowSize
        {
            try .flush()
        }

        if .pending.count < WindowSize
        {
            .pending.resize(WindowSize)
        }
    }

    // Appends space for `count` bytes and returns it in a memory sink.
    //
    // The destination buffer owns the returned bytes. Fill them before the next sink operation
    // or before reading the destination. A successful reservation advances `position` by `count`.
    // An open file sink and a zero-byte reservation return null and preserve the position.
    // An overflowing memory reservation fails with [[Core.Errors.OverflowError]] before appending.
    mtd reserveMemory(count: u64)->maybe [..] u8 fail
        where result from .buffer
    {
        try .requireOpen()
        if .isFile or not count
        {
            return null
        }

        let buffer = unwrap .buffer
        if count > Swag.U64.Max - .written or count > Swag.U64.Max - buffer.count()
        {
            fail OverflowError{"byte sink reservation exceeds the memory position limit"}
        }

        // A memory sink keeps the cursor at the end, including after a patch.
        let reserved = buffer.reserveAtEnd(count)
        .written += count
        return reserved
    }

    // Appends the bytes of `text` to the stream.
    mtd writeText(text: string) fail
        where ends .pending
        where ends .stream
        where ends .buffer
    {
        try .write(cast([..] const u8, text))
    }

    // Appends one byte.
    mtd writeByte(value: u8) fail
        where ends .pending
        where ends .stream
        where ends .buffer
    {
        try .writeNative(value)
    }

    // Appends one value of type `T` laid out as the host stores it.
    //
    // This is the write for a binary layout declared as a struct, or for an integer whose byte
    // order is the host's. Use [[Core.ByteSink.writeLittleEndian]] or
    // [[Core.ByteSink.writeBigEndian]] for a persisted or transmitted integer.
    // Fails with [[Core.Errors.BadParameterError]] for any other type than a number or a struct of
    // numbers, which another program could not read back.
    mtd writeNative!{T}(value: T) fail
        where ends .pending
        where ends .buffer
        where ends .stream
    {
        #static if not Slice.isRecordValue(T)
        {
            fail BadParameterError{"byte sink native writes require a number or a struct of numbers"}
        }
        else if #sizeof(T) and #sizeof(T) <= 8
        {
            const Size = #sizeof(T)
            try .requireWritable(Size)

            if .isFile
            {
                try .prepareFileWrite(Size)
                Slice.storeAt(.nextBytes(Size), 0, value)
                .pendingCount += Size
            }
            else
            {
                .buffer!.addNative(value)
            }

            .written += Size
        }
        else
        {
            var stored: [#sizeof(T)] u8
            Slice.storeAt(stored, 0, value)
            try .write(stored)
        }
    }

    // Appends an integer of type `T` in little-endian byte order.
    mtd writeLittleEndian!{T}(value: T) fail
        where ends .pending
        where ends .buffer
        where ends .stream
    {
        try .writeNative(Math.nativeToLittleEndian(value))
    }

    // Appends an integer of type `T` in big-endian byte order.
    mtd writeBigEndian!{T}(value: T) fail
        where ends .pending
        where ends .buffer
        where ends .stream
    {
        try .writeNative(Math.nativeToBigEndian(value))
    }

    // Rewrites bytes this sink already accepted, at `offset` bytes from the start of its stream.
    //
    // A container header carries totals a codec only learns once the last piece is written: a
    // file size, a frame count, the size of the chunk holding the frames. Patching is how those
    // fields are filled without holding the stream: the encoder writes a placeholder in the
    // header, remembers where it went, and overwrites it here.
    //
    // The patched range must lie entirely inside what the sink already wrote; a range reaching
    // past the end fails rather than extending the stream. The write position is unchanged, so
    // appending resumes exactly where it stopped. A file I/O failure can leave partial output;
    // the sink is closed and later mutations fail with [[Core.Errors.BadParameterError]].
    mtd patch(offset: u64, bytes: [..] const u8) fail
        where ends .buffer
        where ends .stream
    {
        try .requireOpen()

        let count = bytes.count
        if not count
        {
            return
        }

        if offset > .written or count > .written - offset
        {
            fail BadParameterError{"byte sink patch runs past the end of the written stream"}
        }

        if not .isFile
        {
            let target = unwrap .buffer
            let resume = target.position()
            target.setPosition({})
            target.advance(.origin + offset)
            target.addBytes(bytes, contiguous: false)
            #[Swag.Trusted("The patch stays inside the bytes that the buffer has, so that no storage of it moved")]
            {
                target.setPosition(resume)
            }

            return
        }

        let pendingStart = .written - .pendingCount
        var committed    = 0_u64
        if offset < pendingStart
        {
            // Only the prefix already in the file needs I/O. Keep the append position
            // at the start of the pending window so it can still be written as one batch.
            committed = Math.min(count, pendingStart - offset)
            try .writeFileAllAt(offset, bytes[until committed], pendingStart)
        }

        if committed < count
        {
            let start = offset + committed - pendingStart
            Slice.copy(.pendingBytes()[start until start + count - committed], bytes[committed until])
        }
    }

    // Hands every buffered byte to the file; a memory sink has nothing to flush.
    //
    // A file I/O failure can leave a partial destination. The sink closes itself, and later
    // writes, patches, and flushes fail with [[Core.Errors.BadParameterError]].
    mtd flush() fail
        where ends .pending
        where ends .stream
    {
        try .requireOpen()

        if not .pendingCount
        {
            return
        }

        try .writeFileAll(.pendingBytes())
        .pendingCount = 0
    }

    private mtd writeFileAll(bytes: [..] const u8, prefix: maybe [..] const u8 = null) fail
    {
        var failure: Swag.Error
        if prefix
        {
            catch .stream.writePrefixed(prefix, bytes) into failure
        }
        else
        {
            catch .stream.writeAll(bytes) into failure
        }

        if not failure.isEmpty()
        {
            try .failFileIo(ref failure)
        }
    }

    private mtd writeFileAllAt(offset: u64, bytes: [..] const u8, resume: u64) fail
    {
        var failure: Swag.Error
        catch .stream.writeAllAtKeepingPosition(offset, bytes, resume) into failure
        if not failure.isEmpty()
        {
            try .failFileIo(ref failure)
        }
    }

    // Closes an unusable stream without replacing the error that made it unusable.
    private mtd failFileIo(error: *Swag.Error) fail
    {
        .failed = true
        .stream.close()
        try error.raise()
    }

    #[Swag.Inline]
    private mtd requireWritable(count: u64) fail
    {
        try .requireOpen()
        if count > Swag.U64.Max - .written
        {
            fail OverflowError{"byte sink write exceeds the stream position limit"}
        }
    }

    private mtd requireOpen() fail
    {
        if .isFile
        {
            if .failed
            {
                fail BadParameterError{"byte sink cannot be used after a file I/O failure"}
            }

            if not .stream.isOpen()
            {
                fail BadParameterError{"byte sink is closed"}
            }
        }
        else if not .buffer
        {
            fail BadParameterError{"byte sink is closed"}
        }
    }

    // Flushes the stream and closes the sink; reports a write or close failure.
    //
    // This is the operation whose failure decides whether the stream is complete, so an
    // encoder calls it explicitly rather than leaving it to destruction: a sink that leaves
    // scope unclosed drops whatever its window still holds. Further writes, patches, and flushes
    // fail with [[Core.Errors.BadParameterError]]. If a file I/O operation failed, close only
    // releases the already-poisoned stream: pending bytes are abandoned and the destination may
    // contain a partial stream. Repeated calls do nothing.
    mtd close() fail
        where ends .pending
        where ends .stream
    {
        if .isFile
        {
            if .failed
            {
                if .stream.isOpen()
                {
                    .stream.close()
                }

                return
            }

            if not .stream.isOpen()
            {
                return
            }

            try .flush()
            try .stream.closeChecked()
        }
        else
        {
            if not .buffer
            {
                return
            }

            .buffer = null
        }
    }
}
