#global if #os == Swag.TargetOs.Linux
#global namespace File
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Encode fd + 1 so descriptor zero is distinct from the closed handle sentinel.
internal func nativeFileHandle(descriptor: s32)->FileHandle
{
    #[Swag.Trusted("The address is a number, and nothing reads what it shows")]
    {
        return cast(FileHandle, cast(u64, cast(s64, descriptor) + 1))
    }
}

internal func nativeFileDescriptor(handle: FileHandle)->s32
    where never locks
{
    return cast(s32, cast(s64, handle) - 1)
}

// Shows `bytes` to a call that only reads them, such as `writev`.
private func vectorOf(bytes: [..] const u8)->Linux.iovec
{
    #[Swag.Trusted("The C type also serves 'readv', but 'writeDescriptorVectors' only reads what it shows")]
    {
        return {iov_base: cast #unconst(maybe [*] void, bytes.buffer), iov_len: bytes.count}
    }
}

// Writes what `vectors` show, each made by `vectorOf`, and gives the native result.
private func writeDescriptorVectors(descriptor: s32, vectors: [..] const Linux.iovec)->s64
{
    #[Swag.Trusted("The system reads this count of vectors, and in each one the bytes of a slice")]
    {
        return Linux.writev(descriptor, vectors.buffer, cast(s32, vectors.count))
    }
}

// Leaves out the first `count` bytes of `vector`, which has more.
private func skipVectorBytes(vector: *Linux.iovec, count: u64)
{
    #[Swag.Trusted("The caller leaves at least one byte of the vector")]
    {
        vector.iov_base = cast([*] u8, unwrap vector.iov_base) + count
    }

    vector.iov_len -= count
}

// Changes the size of the file, and gives the native result.
private func resizeDescriptor(descriptor: s32, size: u64)->s32
{
    #[Swag.Trusted("The call only takes numbers")]
    {
        return Linux.ftruncate(descriptor, cast(s64, size))
    }
}

// Writes the data of the file to its device, and gives the native result.
internal func flushDescriptor(descriptor: s32)->s32
{
    #[Swag.Trusted("The call only takes a number")]
    {
        return Linux.fsync(descriptor)
    }
}

// Moves the position of the file, and gives the new one or a negative number.
private func seekDescriptor(descriptor: s32, offset: s64, whence: s32)->s64
{
    #[Swag.Trusted("The call only takes numbers")]
    {
        return Linux.lseek(descriptor, offset, whence)
    }
}

public impl FileStream
{
    // Borrows the Linux descriptor of an ordinary open stream.
    //
    // The descriptor remains owned by this stream and is valid until it closes or reopens.
    // Do not close it, or change its offset or status flags behind the stream. A closed stream
    // or a live-read stream has no persistent descriptor and fails with a bad-parameter error.
    mtd const nativeFileDescriptor()->s32 fail
    {
        if not .handle or .liveRead
        {
            fail Errors.BadParameterError{"a persistent file descriptor requires an ordinary open stream"}
        }

        return File.nativeFileDescriptor(.handle)
    }
}

internal impl FileStream
{
    mtd writePrefixed(prefix, body: [..] const u8) fail
    {
        var vectors: [2] Linux.iovec = [vectorOf(prefix), vectorOf(body)]
        try .writeVectors(vectors)
    }

    // Writes the borrowed bucket chain in bounded groups without flattening it.
    mtd writeBuckets(buffer: *const ConcatBuffer) fail
    {
        Swag.assert(.isOpen() and .canWrite)
        var vectors: [WriteSpanBatchSize] Linux.iovec
        var count = 0_u64
        for chunk in buffer where chunk.count
        {
            vectors[count] = vectorOf(bucketBytes(chunk))
            count += 1
            if count == vectors.count
            {
                try .writeVectors(vectors)
                count = 0
            }
        }

        if count
        {
            try .writeVectors(vectors[until count])
        }
    }

    // Writes a bounded batch of borrowed byte spans in order.
    mtd writeSpans(spans: [..] const WriteSpan) fail
    {
        Swag.assert(.isOpen() and .canWrite and spans.count <= WriteSpanBatchSize)
        if spans.count == 1
        {
            if spans[0].count
            {
                try .writeAll(unwrap spans[0])
            }

            return
        }

        var vectors: [WriteSpanBatchSize] Linux.iovec
        var count = 0_u64
        for span in spans where span.count
        {
            vectors[count] = vectorOf(unwrap span)
            count += 1
        }

        if count
        {
            try .writeVectors(vectors[until count])
        }
    }

    private mtd writeVectors(vectors: [..] Linux.iovec) fail
    {
        let descriptor = nativeFileDescriptor(.handle)
        var first      = 0_u64
        while first < vectors.count
        {
            let written = try Errors.callLinux(.name, writeDescriptorVectors(descriptor, vectors[first until]))
            if not written
            {
                fail Swag.SystemError{"file write stopped before all bytes were written"}
            }

            // A partial write can stop inside a bucket.
            var consumed = cast(u64, written)
            while first < vectors.count and consumed >= vectors[first].iov_len
            {
                consumed -= vectors[first].iov_len
                first    += 1
            }

            if consumed
            {
                skipVectorBytes(ref vectors[first], consumed)
            }
        }
    }

    mtd readNative(buffer: [..] u8)->u32 fail
    {
        let count = try Errors.callLinux(.name, Posix.read(nativeFileDescriptor(.handle), buffer))
        return cast(u32, count)
    }

    mtd writeNative(buffer: [..] const u8)->u32 fail
    {
        let count = try Errors.callLinux(.name, Posix.write(nativeFileDescriptor(.handle), buffer))
        return cast(u32, count)
    }

    // A native positional transfer uses signed offsets measured from the start of the file.
    private func checkFileRange(offset, count: u64) fail
    {
        const MaxOffset = cast(u64, Swag.S64.Max)
        if offset > MaxOffset or count > MaxOffset - offset
        {
            fail Errors.BadParameterError{"file transfer exceeds the supported offset range"}
        }
    }

    // Reads a range on an ordinary open handle. The caller does not use the stream's cursor.
    mtd readFileRange(offset: u64, buffer: [..] u8)->bool fail
    {
        try checkFileRange(offset, buffer.count)
        let descriptor = nativeFileDescriptor(.handle)
        var total      = 0_u64
        while total < buffer.count
        {
            let count = try Errors.callLinux(.name, Posix.readAt(descriptor, buffer[total until], offset + total))
            if count == 0
            {
                return false
            }

            total += cast(u64, count)
        }

        return true
    }

    // A discontinuous read can leave the actual native cursor where it was.
    mtd readFileRangeTrackingPosition(offset: u64, buffer: [..] u8, position: *u64)->bool fail
        where locks Core
    {
        if deref position == offset
        {
            return try .readExactFromTrackedPosition(offset, buffer, position)
        }

        return try .readFileRange(offset, buffer)
    }

    // Leaves a zero-filled hole between writes to a new regular file.
    mtd padNewFile(start, end: u64, final: bool) fail
        where locks Core
    {
        let count = end - start
        if count < 4096
        {
            try .writeZeroBytes(count)
            return
        }

        try checkFileRange(start, count)
        try .seek(.Begin, end)
        if final
        {
            // Seeking alone does not extend the file when no payload follows.
            try .resizeNative()
        }
    }

    // Rewrites a file range without disturbing the caller's known append position.
    mtd writeAllAtKeepingPosition(offset: u64, buffer: [..] const u8, _: u64) fail
    {
        try checkFileRange(offset, buffer.count)

        let descriptor = nativeFileDescriptor(.handle)
        var total      = 0_u64
        while total < buffer.count
        {
            let written = try Errors.callLinux(.name, Posix.writeAt(descriptor, buffer[total until], offset + total))
            if written == 0
            {
                fail Swag.SystemError{"file write stopped before all bytes were written"}
            }

            total += cast(u64, written)
        }
    }

    mtd closeNative(handle: FileHandle)->bool
    {
        // Linux releases the descriptor even when close reports EINTR. Retrying could close
        // an unrelated descriptor another thread has just acquired under the reused number.
        return Posix.close(nativeFileDescriptor(handle)) == 0
    }

    mtd closeCheckedNative(handle: FileHandle) fail
    {
        if not .closeNative(handle)
        {
            try Errors.failLinuxError(Linux.errno(), .name)
        }
    }

    mtd sizeNative()->u64 fail
    {
        let info = try nativeDescriptorInfo(nativeFileDescriptor(.handle), .name)
        return cast(u64, info.st_size)
    }

    mtd resizeNative() fail
    {
        let position = try .positionNative()
        try Errors.callLinux(.name, resizeDescriptor(nativeFileDescriptor(.handle), position))
    }

    mtd flushNative() fail
    {
        try Errors.callLinux(.name, flushDescriptor(nativeFileDescriptor(.handle)))
    }

    mtd positionNative()->u64 fail
    {
        let position = try Errors.callLinux(.name, seekDescriptor(nativeFileDescriptor(.handle), 0, Linux.SEEK_CUR))
        return cast(u64, position)
    }

    mtd seekNative(origin: SeekOrigin, offset: u64)->u64 fail
    {
        var whence: s32
        switch #complete origin
        {
        case .Begin:   whence = Linux.SEEK_SET
        case .Current: whence = Linux.SEEK_CUR
        case .End:     whence = Linux.SEEK_END
        }

        // Relative seeks retain the existing API's signed interpretation of the u64 bits.
        let position = try Errors.callLinux(.name, seekDescriptor(nativeFileDescriptor(.handle), cast #bit (s64, offset), whence))
        return cast(u64, position)
    }
}
