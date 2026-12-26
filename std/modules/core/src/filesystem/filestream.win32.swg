#global if WINDOWS
#global public
#global namespace File
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Win32

internal impl FileStream
{
    mtd writePrefixed(prefix, body: [..] const u8) fail
    {
        try .writeAll(prefix)
        try .writeAll(body)
    }

    // Writes each borrowed bucket completely using the ordinary file handle.
    mtd writeBuckets(buffer: *const ConcatBuffer) fail
    {
        for chunk in buffer where chunk.count
        {
            try .writeAll(bucketBytes(chunk))
        }
    }

    // Writes a bounded batch of borrowed byte spans in order.
    mtd writeSpans(spans: [..] const WriteSpan) fail
    {
        Swag.assert(.isOpen() and .canWrite and spans.count <= WriteSpanBatchSize)
        for span in spans where span.count
        {
            try .writeAll(unwrap span)
        }
    }

    // Reads up to the size of `buffer` and returns the number of bytes read.
    mtd readNative(buffer: [..] u8)->u32 fail
    {
        var read: DWORD
        #[Swag.Trusted("The system writes no more than the count of the slice")]
        {
            if ReadFile(.handle, buffer.buffer, cast(u32, buffer.count), ref read, null)
            {
                return read
            }
        }

        try WinApi.failLastError()
        return 0
    }

    // Writes up to the size of `buffer` and returns the number of bytes written.
    mtd writeNative(buffer: [..] const u8)->u32 fail
    {
        var written: DWORD
        #[Swag.Trusted("The system reads no more than the count of the slice")]
        {
            catch { discard try WriteFile(.handle, buffer.buffer, cast(u32, buffer.count), ref written, null) } as e
            {
                try Errors.transformWinErrors(e)
            }
        }

        return written
    }

    // Reads a range on an ordinary open handle. The caller does not use the stream's cursor.
    mtd readFileRange(offset: u64, buffer: [..] u8)->bool fail
        where locks Core
    {
        return try .readExactAt(offset, buffer)
    }

    // Preserve the sequential path for an ordinary handle without overlapped I/O.
    mtd readFileRangeTrackingPosition(offset: u64, buffer: [..] u8, position: *u64)->bool fail
        where locks Core
    {
        return try .readExactFromTrackedPosition(offset, buffer, position)
    }

    // Materializes padding on an ordinary file handle with explicit zero bytes.
    mtd padNewFile(start, end: u64, final: bool) fail
    {
        discard final
        try .writeZeroBytes(end - start)
    }

    // Rewrites a file range and returns to the caller's known append position.
    mtd writeAllAtKeepingPosition(offset: u64, buffer: [..] const u8, resume: u64) fail
        where locks Core
    {
        try .writeAllAt(offset, buffer)
        if offset + buffer.count != resume
        {
            try .seek(.Begin, resume)
        }
    }

    // Closes the underlying Windows handle; the caller must not reuse that handle.
    mtd closeNative(handle: FileHandle)->bool => WinApi.closeHandle(handle)

    mtd closeCheckedNative(handle: FileHandle) fail
    {
        if not .closeNative(handle)
        {
            try WinApi.failLastError()
        }
    }

    // Returns the current file size in bytes.
    mtd sizeNative()->u64 fail
    {
        var result: LARGE_INTEGER
        #[Swag.Trusted("The stream has its handle open, and the system writes one number")]
        {
            catch GetFileSizeEx(cast(HANDLE, .handle), ref result) as e { try Errors.transformWinErrors(e, .name) }
        }

        return cast(u64, result)
    }

    // Truncates or extends the file at the current stream position.
    mtd resizeNative() fail
    {
        #[Swag.Trusted("The stream has its handle open")]
        {
            catch SetEndOfFile(cast(HANDLE, .handle)) as e { try Errors.transformWinErrors(e, .name) }
        }
    }

    // Flushes buffered file data through the Windows file handle.
    mtd flushNative() fail
    {
        #[Swag.Trusted("The stream has its handle open")]
        {
            catch FlushFileBuffers(cast(HANDLE, .handle)) as e { try Errors.transformWinErrors(e, .name) }
        }
    }

    // Returns the current byte offset from the beginning of the file.
    mtd positionNative()->u64 fail => try .movePosition(0, FILE_CURRENT)

    // Moves the position by the signed `distance` from `seekMode` and returns the new one.
    //
    // `SetFilePointerEx` takes the whole distance as one signed 64-bit value; the split `SetFilePointer` form truncates every offset with
    // bit 31 set, so a file of 2 GB or more cannot be addressed through it at all.
    private mtd movePosition(distance: LARGE_INTEGER, seekMode: DWORD)->u64 fail
    {
        var position: LARGE_INTEGER
        #[Swag.Trusted("The stream has its handle open, and the system writes one number")]
        {
            catch SetFilePointerEx(cast(HANDLE, .handle), distance, ref position, seekMode) as e { try Errors.transformWinErrors(e, .name) }
        }

        return cast(u64, position)
    }

    // Moves the position by the signed 64-bit interpretation of `offset` relative to `origin`.
    mtd seekNative(origin: SeekOrigin, offset: u64)->u64 fail
    {
        var seekMode: DWORD
        switch origin
        {
        case .Begin:   seekMode = FILE_BEGIN
        case .Current: seekMode = FILE_CURRENT
        case .End:     seekMode = FILE_END
        }

        return try .movePosition(cast #bit (LARGE_INTEGER, offset), seekMode)
    }
}
