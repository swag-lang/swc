#global if #os == Swag.TargetOs.Linux
#global namespace File

// Encode fd + 1 so descriptor zero is distinct from the closed handle sentinel.
internal func nativeFileHandle(descriptor: s32)->FileHandle => cast(FileHandle, cast(u64, cast(s64, descriptor) + 1))
internal func nativeFileDescriptor(handle: FileHandle)->s32 => cast(s32, cast(s64, handle) - 1)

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
        // The C iovec type also serves readv. writev only reads the buffers.
        var vectors: [2] Linux.iovec = [{iov_base: cast #unconst(maybe [*] void, prefix.buffer), iov_len: prefix.count},
                                        {iov_base: cast #unconst(maybe [*] void, body.buffer), iov_len: body.count}]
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
            vectors[count] = {iov_base: chunk.data, iov_len: chunk.count}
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

        // The C iovec type also serves readv. writev only reads the buffers.
        var vectors: [WriteSpanBatchSize] Linux.iovec
        var count = 0_u64
        for span in spans where span.count
        {
            vectors[count] = {iov_base: cast #unconst(maybe [*] void, span.buffer), iov_len: span.count}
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
        var current    = vectors.buffer
        var remaining  = vectors.count
        while remaining
        {
            let written = Linux.writev(descriptor, current, cast(s32, remaining))
            if written < 0
            {
                let error = Linux.errno()
                if error != Linux.EINTR
                {
                    try Errors.failLinuxError(error, .name)
                }

                continue
            }

            if not written
            {
                fail Swag.SystemError{"file write stopped before all bytes were written"}
            }

            // A partial write can stop inside a bucket.
            var consumed = cast(u64, written)
            while remaining and consumed >= current.iov_len
            {
                consumed  -= current.iov_len
                current   += 1
                remaining -= 1
            }

            if consumed
            {
                current.iov_base = cast([*] u8, unwrap current.iov_base) + consumed
                current.iov_len  -= consumed
            }
        }
    }

    mtd readNative(buffer: *void, length: u32)->u32 fail
    {
        for
        {
            let count = Linux.read(nativeFileDescriptor(.handle), buffer, length)
            if count >= 0
            {
                return cast(u32, count)
            }

            let error = Linux.errno()
            if error != Linux.EINTR
            {
                try Errors.failLinuxError(error, .name)
            }
        }
    }

    mtd writeNative(buffer: *const void, length: u32)->u32 fail
    {
        for
        {
            let count = Linux.write(nativeFileDescriptor(.handle), buffer, length)
            if count >= 0
            {
                return cast(u32, count)
            }

            let error = Linux.errno()
            if error != Linux.EINTR
            {
                try Errors.failLinuxError(error, .name)
            }
        }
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
            let count = Linux.pread(descriptor, buffer.buffer + total, buffer.count - total, cast(s64, offset + total))
            if count == 0
            {
                return false
            }

            if count < 0
            {
                let error = Linux.errno()
                if error != Linux.EINTR
                {
                    try Errors.failLinuxError(error, .name)
                }

                continue
            }

            total += cast(u64, count)
        }

        return true
    }

    // A discontinuous read can leave the actual native cursor where it was.
    mtd readFileRangeTrackingPosition(offset: u64, buffer: [..] u8, position: *u64)->bool fail
    {
        if deref position == offset
        {
            return try .readExactFromTrackedPosition(offset, buffer, position)
        }

        return try .readFileRange(offset, buffer)
    }

    // Leaves a zero-filled hole between writes to a new regular file.
    mtd padNewFile(start, end: u64, final: bool) fail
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
            let written = Linux.pwrite(descriptor, buffer.buffer + total, buffer.count - total, cast(s64, offset + total))
            if written == 0
            {
                fail Swag.SystemError{"file write stopped before all bytes were written"}
            }

            if written < 0
            {
                let error = Linux.errno()
                if error != Linux.EINTR
                {
                    try Errors.failLinuxError(error, .name)
                }

                continue
            }

            total += cast(u64, written)
        }
    }

    mtd closeNative(handle: FileHandle)->bool
    {
        // Linux releases the descriptor even when close reports EINTR. Retrying could close
        // an unrelated descriptor another thread has just acquired under the reused number.
        return Linux.close(nativeFileDescriptor(handle)) == 0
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
        for
        {
            if Linux.ftruncate(nativeFileDescriptor(.handle), cast(s64, position)) == 0
            {
                return
            }

            let error = Linux.errno()
            if error != Linux.EINTR
            {
                try Errors.failLinuxError(error, .name)
            }
        }
    }

    mtd flushNative() fail
    {
        for
        {
            if Linux.fsync(nativeFileDescriptor(.handle)) == 0
            {
                return
            }

            let error = Linux.errno()
            if error != Linux.EINTR
            {
                try Errors.failLinuxError(error, .name)
            }
        }
    }

    mtd positionNative()->u64 fail
    {
        let position = Linux.lseek(nativeFileDescriptor(.handle), 0, Linux.SEEK_CUR)
        if position < 0
        {
            try Errors.failLinuxError(Linux.errno(), .name)
        }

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
        let position = Linux.lseek(nativeFileDescriptor(.handle), cast #bit (s64, offset), whence)
        if position < 0
        {
            try Errors.failLinuxError(Linux.errno(), .name)
        }

        return cast(u64, position)
    }
}
