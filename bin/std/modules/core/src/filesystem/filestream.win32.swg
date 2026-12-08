#global #[Swag.Proven(.BoundCheck | .Overflow)]
#global if WINDOWS
#global public
#global namespace File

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
            try .writeAll(Swag.makeSlice(unwrap chunk.data, chunk.count))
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

    // Reads up to `length` bytes into caller-owned writable storage and returns the number read.
    mtd readNative(buffer: *void, length: u32)->u32 fail
    {
        var read: DWORD
        if not ReadFile(.handle, buffer, length, ref read, null)
        {
            try failWinError(GetLastError())
        }

        return read
    }

    // Writes up to `length` bytes from borrowed storage and returns the number written.
    mtd writeNative(buffer: *const void, length: u32)->u32 fail
    {
        var written: DWORD
        catch { discard try WriteFile(.handle, buffer, length, ref written, null) } as e { try Errors.transformWinErrors(e) }
        return written
    }

    // Reads a range on an ordinary open handle. The caller does not use the stream's cursor.
    mtd readFileRange(offset: u64, buffer: [..] u8)->bool fail => try .readExactAt(offset, buffer)

    // Preserve the sequential path for an ordinary handle without overlapped I/O.
    mtd readFileRangeTrackingPosition(offset: u64, buffer: [..] u8, position: *u64)->bool fail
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
    {
        try .writeAllAt(offset, buffer)
        if offset + buffer.count != resume
        {
            try .seek(.Begin, resume)
        }
    }

    // Closes the underlying Windows handle; the caller must not reuse that handle.
    mtd closeNative(handle: FileHandle)->bool => CloseHandle(handle) != 0

    mtd closeCheckedNative(handle: FileHandle) fail
    {
        if not .closeNative(handle)
        {
            try failWinError(GetLastError())
        }
    }

    // Returns the current file size in bytes.
    mtd sizeNative()->u64 fail
    {
        var result: LARGE_INTEGER
        catch GetFileSizeEx(cast(HANDLE, .handle), ref result) as e { try Errors.transformWinErrors(e, .name) }
        return cast(u64, result)
    }

    // Truncates or extends the file at the current stream position.
    mtd resizeNative() fail
    {
        catch SetEndOfFile(cast(HANDLE, .handle)) as e { try Errors.transformWinErrors(e, .name) }
    }

    // Flushes buffered file data through the Windows file handle.
    mtd flushNative() fail
    {
        catch FlushFileBuffers(cast(HANDLE, .handle)) as e { try Errors.transformWinErrors(e, .name) }
    }

    // Returns the current byte offset from the beginning of the file.
    mtd positionNative()->u64 fail
    {
        var result: LARGE_INTEGER
        catch SetFilePointerEx(cast(HANDLE, .handle), 0, ref result, FILE_CURRENT) as e { try Errors.transformWinErrors(e, .name) }
        return cast(u64, result)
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

        // `SetFilePointerEx` takes the whole distance as one signed 64-bit value; the split
        // `SetFilePointer` form truncates every offset with bit 31 set, so a file of 2 GB or more
        // cannot be addressed through it at all.
        var position: LARGE_INTEGER
        catch SetFilePointerEx(cast(HANDLE, .handle), cast #bit (LARGE_INTEGER, offset), ref position, seekMode) as e { try Errors.transformWinErrors(e, .name) }
        return cast(u64, position)
    }
}
