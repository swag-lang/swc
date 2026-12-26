#global public
#global namespace File
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Opaque platform handle of an open file, owned by a [[Core.File.FileStream]].
alias FileHandle         = maybe *const void

internal alias WriteSpan = maybe [..] const u8
internal const WriteSpanBatchSize = 64

// Returns the bytes that `bucket` holds.
internal func bucketBytes(bucket: *const ConcatBufferBucket)->[..] const u8
{
    #[Swag.Trusted("A bucket has storage for its count of bytes")]
    {
        return Swag.makeSlice(bucket.data, bucket.count)
    }
}

// Exposes byte-oriented reading, writing, and seeking over a file.
//
// Ordinary streams own a native handle. [[Core.File.openReadLive]] instead retains a path and
// cursor, opening the file only for individual operations so idle readers do not block saves.
#[Swag.NoCopy]
struct FileStream
{
    // What the stream is and what it can do. All of it is fixed when the file is opened, by the
    // access the caller asked for; reopen the file to change any of it.

    public readonly
    {
        name:     String     // Path the stream was opened with
        canRead:  bool       // Whether the stream supports reading
        canSeek:  bool       // Whether the stream supports seeking
        canWrite: bool       // Whether the stream supports writing
    }

    // Platform handle of the open file, owned by the stream and closed with it.
    internal handle:        FileHandle
    internal liveRead:      bool
    internal livePosition:  u64
    internal memoryBytes:   SharedBytes
    internal memoryVersion: Version
    internal memoryOpen:    bool
}

impl FileStream
{
    // Releases the native file handle still owned by this value.
    mtd opDrop()
        where ends .memoryBytes
    {
        .close()
    }

    // Establishes what an opened stream is and what it can do.
    //
    // The platform opener calls this once, with the access the caller asked for. Everything it
    // sets is fixed for the life of the stream.
    internal mtd open(name: string, handle: FileHandle, canRead, canWrite, canSeek: bool)
        where .handle keeps handle
        where ends .name
    {
        .name     = name
        .handle   = handle
        .canRead  = canRead
        .canWrite = canWrite
        .canSeek  = canSeek
    }

    // Returns whether the stream is open; a live stream's path is checked by its next operation.
    mtd const isOpen()->bool
        where never writes => .handle != null or .liveRead or .isMemory()

    internal mtd const isMemory()->bool
        where never writes => .memoryOpen

    // Reads at most the size of `buffer` and returns the number of bytes read.
    //
    // A short read may mean end of file or a partial read from the host; use `readExact` when
    // every requested byte is required.
    mtd read(buffer: [..] u8)->u64 fail
        where locks Core
            => try .readImpl(buffer, exact: false)

    private mtd const reopenLiveReader()->FileStream fail
        where locks Core
            => try File.open(.name, .Open, .Read, .ReadWrite | .Delete)

    private mtd readImpl(buffer: [..] u8, exact: bool)->u64 fail
        where locks Core
    {
        Swag.assert(.isOpen())
        Swag.assert(.canRead)
        let length = buffer.count
        if not length
        {
            return 0
        }

        if .isMemory()
        {
            let size  = .memoryVersion.size()
            let count = Math.min(length, size - Math.min(size, .livePosition))
            if count
            {
                Slice.copy(buffer[until count], .memoryBytes.toSlice()[.livePosition until .livePosition + count])
                .livePosition += count
            }

            return count
        }

        if .liveRead
        {
            var stream = try .reopenLiveReader()
            try stream.seek(.Begin, .livePosition)
            let count = try stream.readImpl(buffer, exact)
            .livePosition += count
            return count
        }

        var total = 0_u64
        while total < length
        {
            let chunk = Math.min(length - total, cast(u64, Swag.U32.Max))
            let read  = try .readNative(buffer[total until total + chunk])
            total += read
            if not read or (read < chunk and not exact)
            {
                break
            }
        }

        return total
    }

    // Writes at most the size of `buffer` and returns the number of bytes written.
    //
    // The write is split into host-sized chunks and stops early only when the host accepts no
    // more bytes.
    mtd write(buffer: [..] const u8)->u64 fail
    {
        Swag.assert(.isOpen())
        Swag.assert(.canWrite)
        let length = buffer.count
        if not length
        {
            return 0
        }

        var total = 0_u64
        while total < length
        {
            let chunk   = Math.min(length - total, cast(u64, Swag.U32.Max))
            let written = try .writeNative(buffer[total until total + chunk])
            total += written
            if not written
            {
                break
            }
        }

        return total
    }

    // Closes the stream; repeated calls do nothing.
    mtd close()
        where ends .memoryBytes
    {
        let owned = .takeHandle()
        if owned
        {
            discard .closeNative(owned)
        }
    }

    // Completes a write operation, surfacing a native close failure after releasing the handle.
    internal mtd closeChecked() fail
        where ends .memoryBytes
    {
        let owned = .takeHandle()
        if owned
        {
            try .closeCheckedNative(owned)
        }
    }

    private mtd takeHandle()->FileHandle
    {
        let owned = .handle
        .handle        = null
        .liveRead      = false
        .livePosition  = 0
        .memoryBytes   = {}
        .memoryVersion = {}
        .memoryOpen    = false
        return owned
    }

    // Returns the current file length in bytes.
    mtd size()->u64 fail
        where locks Core
    {
        Swag.assert(.isOpen())
        Swag.assert(.canSeek)
        if .isMemory()
        {
            return .memoryVersion.size()
        }

        if .liveRead
        {
            var stream = try .reopenLiveReader()
            return try stream.size()
        }

        return try .sizeNative()
    }

    // Changes the file length and preserves the current position while it remains in range.
    mtd resize(newSize: u64) fail
        where locks Core
    {
        Swag.assert(.isOpen())
        Swag.assert(.canSeek)
        Swag.assert(.canWrite)

        let oldPosition = try .position()
        try .seek(.Begin, newSize)
        try .resizeNative()
        try .seek(.Begin, Math.min(oldPosition, newSize))
    }

    // Commits buffered file data and metadata to the underlying device.
    mtd flush() fail
        where never locks
    {
        Swag.assert(.isOpen())
        Swag.assert(.canWrite)
        try .flushNative()
    }

    // Returns the current absolute byte position.
    mtd position()->u64 fail
    {
        Swag.assert(.isOpen())
        Swag.assert(.canSeek)
        if .liveRead or .isMemory()
        {
            return .livePosition
        }

        return try .positionNative()
    }

    // Moves by the signed 64-bit interpretation of `offset` from `origin`.
    // Encode a negative offset as `cast #bit (u64, -n!{s64})` to seek backward from `.Current` or `.End`.
    // A seek before the start of the file fails.
    //
    // Fails with [[Core.Errors.BadParameterError]] when `origin` is not a supported seek origin.
    mtd seek(origin: SeekOrigin, offset: u64) fail
        where locks Core
    {
        Swag.assert(.isOpen())
        Swag.assert(.canSeek)
        if origin != .Begin and origin != .Current and origin != .End
        {
            fail Errors.BadParameterError{"invalid file seek origin"}
        }

        if .isMemory()
        {
            let base = origin == .Begin ? 0_u64 : (origin == .Current ? .livePosition : .memoryVersion.size())
            const Limit = Swag.U64.Max >> 1
            if offset > Limit
            {
                let count = 0_u64 - #wrap offset
                if count > base
                {
                    fail Errors.BadParameterError{"seek before the start of the memory file"}
                }

                .livePosition = base - count
            }
            else
            {
                if offset > Limit - base
                {
                    fail Errors.BadParameterError{"memory file seek exceeds the supported range"}
                }

                .livePosition = base + offset
            }

            return
        }

        if .liveRead
        {
            var stream = try .reopenLiveReader()
            if origin == .Current
            {
                try stream.seek(.Begin, .livePosition)
            }

            .livePosition = try stream.seekNative(origin, offset)
            return
        }

        discard try .seekNative(origin, offset)
    }

    // Advances by `count` bytes from the current position.
    //
    // Fails when `count` cannot be represented as a positive signed file offset.
    mtd skip(count: u64) fail
        where locks Core
    {
        if count > (Swag.U64.Max >> 1)
        {
            fail Errors.BadParameterError{"file skip distance exceeds the supported range"}
        }

        try .seek(.Current, count)
    }

    // Reads one native value and returns whether all of its bytes were available.
    //
    // `T` is a number, an array or a struct of them without a private field: a file can hold any bytes, which
    // would make no valid `bool`, enum or private state.
    mtd readValue!{T}(value: *T)->bool fail
        where Slice.isRecordValue(T)
        where locks Core
    {
        #[Swag.Trusted("The value has the bytes of its type, and any bytes make a valid one")]
        {
            return try .readExact(Swag.makeSlice(cast([*] u8, value), #sizeof(T)))
        }
    }

    // Reads the next bounded UTF-8 segment without splitting an encoded rune.
    //
    // The stream position advances by the returned byte count. `maxBytes` needs at least four
    // bytes, so every UTF-8 rune can make progress. A malformed sequence at the current position
    // leaves that position unchanged and reports [[Core.Errors.InvalidFormatError]]. An empty
    // result means end of file.
    mtd readUtf8Chunk(maxBytes: u64)->String fail
        where locks Core
    {
        if maxBytes < 4
        {
            fail Errors.BadParameterError{"UTF-8 chunk size needs at least four bytes"}
        }

        if .liveRead
        {
            var stream = try .reopenLiveReader()
            let result = try stream.readUtf8ChunkAt(maxBytes, .livePosition, reposition: true)
            .livePosition += result.length
            return result
        }

        let start = try .position()
        return try .readUtf8ChunkAt(maxBytes, start)
    }

    #[Swag.Inline]
    private mtd readUtf8ChunkAt(maxBytes, start: u64, reposition = false)->String fail
        where locks Core
    {
        let fileSize = try .size()
        if start >= fileSize
        {
            return {}
        }

        if reposition
        {
            try .seek(.Begin, start)
        }

        let target = Math.min(maxBytes, fileSize - start)
        var result: #returntype
        result.reserve(target + 1)
        while result.length < target
        {
            if not try .appendTo(ref result, target - result.length)
            {
                break
            }
        }

        let count = result.length
        if not count
        {
            return {}
        }

        let accepted = Utf8.validPrefixLength(result.toSlice())
        if not accepted or count - accepted > 3
        {
            try .seek(.Begin, start)
            fail Errors.InvalidFormatError{"file content is not valid UTF-8"}
        }

        // The last one to three bytes can be the start of the next rune.
        if accepted != count
        {
            try .seek(.Begin, start + accepted)
        }

        result.truncate(accepted)
        return result
    }

    // Reads the next bounded segment of text in `encoding` and returns it as UTF-8.
    //
    // The stream position advances by the bytes consumed, which is what the caller counts in: a
    // segment of UTF-16 returns roughly half as many UTF-8 bytes as it consumed, so the returned
    // length is never an offset. `maxBytes` needs at least four bytes so every character can make
    // progress. An empty result means end of file.
    //
    // No character is ever split across two calls: a UTF-8 sequence, a surrogate pair, or a wide
    // unit cut by `maxBytes` is left for the next one. A malformed sequence is decoded to the
    // replacement character rather than reported, except under [[Core.Text.Encoding.Utf8]] where
    // [[Core.File.FileStream.readUtf8Chunk]] answers and keeps its stricter contract.
    mtd readTextChunk(maxBytes: u64, encoding: Text.Encoding)->String fail
        where locks Core
    {
        if encoding == .Utf8
        {
            return try .readUtf8Chunk(maxBytes)
        }

        if maxBytes < 4
        {
            fail Errors.BadParameterError{"text chunk size needs at least four bytes"}
        }

        var consumed: u64
        if .liveRead
        {
            var stream = try .reopenLiveReader()
            let result = try stream.readTextChunkAt(maxBytes, encoding, .livePosition, ref consumed, reposition: true)
            .livePosition += consumed
            return result
        }

        let start = try .position()
        return try .readTextChunkAt(maxBytes, encoding, start, ref consumed)
    }

    #[Swag.Inline]
    private mtd readTextChunkAt(maxBytes: u64, encoding: Text.Encoding, start: u64, consumed: *u64, reposition = false)->String fail
        where locks Core
    {
        let fileSize = try .size()
        if start >= fileSize
        {
            return {}
        }

        if reposition
        {
            try .seek(.Begin, start)
        }

        let unit   = Text.unitSize(encoding)
        var target = Math.min(maxBytes, fileSize - start)
        target -= target % unit
        if not target
        {
            target = fileSize - start
        }

        var bytes: Array!{u8}

        let count         = try .readImpl(bytes.emplaceSlice(target), exact: true)
        let completeCount = count - count % unit
        if not count
        {
            return {}
        }

        // Only complete units from the bytes actually read are passed to the decoder.
        bytes.resizeUninitialized(completeCount)

        // A high surrogate at the very end spells a character whose second half is in the next
        // segment. Leaving it there costs two bytes and keeps every segment self-contained. When
        // the file ends in a partial unit, that high surrogate is malformed instead.
        if unit == 2 and count == completeCount and bytes.count >= 2
        {
            let littleEndian = Math.make16(bytes[bytes.count - 1], bytes[bytes.count - 2])
            let lastUnit     = cast(u32, encoding == .Utf16Le ? littleEndian : Math.byteSwap(littleEndian))
            if lastUnit >= Utf16.Surr1 and lastUnit < Utf16.Surr2 and bytes.count > 2
            {
                bytes.resizeUninitialized(bytes.count - 2)
            }
        }

        deref consumed = count
        if bytes.count != completeCount
        {
            try .seek(.Begin, start + bytes.count)
            deref consumed = bytes.count
        }

        var decoded = Text.decode(bytes.toSlice(), encoding)
        if count != completeCount
        {
            decoded += "\uFFFD"
        }

        return decoded
    }

    // Reads `buffer` and returns whether the read supplied every byte it holds.
    //
    // Short reads are retried until the buffer is full or the stream ends. The position
    // advances by the number of bytes read.
    mtd readExact(buffer: [..] u8)->bool fail
        where locks Core
            => try .readImpl(buffer, exact: true) == buffer.count

    // Moves to `offset`, reads `buffer`, and returns whether the read supplied every byte it holds.
    //
    // The resulting stream position follows the bytes read.
    mtd readExactAt(offset: u64, buffer: [..] u8)->bool fail
        where locks Core
    {
        if .liveRead
        {
            var stream = try .reopenLiveReader()
            .livePosition = try stream.seekNative(.Begin, offset)
            let count = try stream.readImpl(buffer, exact: true)
            .livePosition += count
            return count == buffer.count
        }

        try .seek(.Begin, offset)
        return try .readExact(buffer)
    }

    // Reads exactly from a cursor tracked by the caller and invalidates it on an incomplete read.
    internal mtd readExactFromTrackedPosition(offset: u64, buffer: [..] u8, position: *u64)->bool fail
        where locks Core
    {
        let needsSeek = deref position != offset
        deref position = Swag.U64.Max
        if needsSeek
        {
            try .seek(.Begin, offset)
        }

        if not (try .readExact(buffer))
        {
            return false
        }

        deref position = offset + buffer.count
        return true
    }

    // Writes the complete `buffer` or fails if the stream stops accepting bytes.
    mtd writeAll(buffer: [..] const u8) fail
    {
        if try .write(buffer) != buffer.count
        {
            fail Swag.SystemError{"file write stopped before all bytes were written"}
        }
    }

    // Writes physical zeros from the current position, including on hosts without sparse padding.
    internal mtd writeZeroBytes(count: u64) fail
    {
        var zero: [4096] u8
        var remaining = count
        while remaining
        {
            let length = Math.min(remaining, zero.count)
            try .writeAll(zero[until length])
            remaining -= length
        }
    }

    // Moves to `offset` and writes the complete `buffer`.
    //
    // The resulting stream position follows the bytes written.
    mtd writeAllAt(offset: u64, buffer: [..] const u8) fail
        where locks Core
    {
        try .seek(.Begin, offset)
        try .writeAll(buffer)
    }
}
