#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

// Reads the decoded bytes of a payload in order and decompresses only the blocks it touches.
//
// Skipped arrays cost nothing, so the counts of a mesh of several gigabytes take a few blocks.
// A slice returned by `read` stays valid until the next read.
struct PayloadReader
{
    cancelled:   maybe *const Swag.AtomicFlag
    offset:      u64     // Position in the decoded bytes.
    size:        u64     // Decoded bytes.
    stored:      [..] const u8 = []
    method:      u8     // 0 for plain bytes.
    blockSize:   u64
    starts:      Array!{u64}     // Start of each block in `stored`, then the end of the last.
    window:      Array!{u8}      // Decoded blocks, from `windowStart`.
    windowStart: u64
    library:     NativeLibrary
}

func checkPayloadCancellation(cancelled: maybe *const Swag.AtomicFlag) fail
{
    if cancelled and cancelled.isRaised()
    {
        fail Prism.ImportCancelledError{"Unreal payload read cancelled."}
    }

    try checkCancellation()
}

impl PayloadReader
{
    // Bytes to read at a time from a long array, so that its blocks are decoded together.
    const ReadBytes = 8 * 1024 * 1024_u64

    // Reads bytes that are already decoded.
    func plain(bytes: [..] const u8)->PayloadReader => {size: bytes.count, stored: bytes}

    // Opens an Unreal compressed buffer that holds `expectedSize` decoded bytes.
    func open(bytes: [..] const u8, expectedSize: u64)->PayloadReader fail
    {
        var reader = Archive{bytes: bytes}
        let header = try reader.read(64)
        if Math.readBigEndian!{u32}(header, 0) != CompressedBufferMagic
        {
            fail InvalidFormatError{"Invalid Unreal compressed buffer signature."}
        }

        let method = header[8]
        let stored = Math.readBigEndian!{u64}(header, 24)
        if Math.readBigEndian!{u64}(header, 16) != expectedSize or
           not expectedSize or
           stored < 64 or
           stored > bytes.count
        {
            fail InvalidFormatError{"Invalid Unreal compressed buffer size."}
        }

        if method == 0
        {
            if stored - 64 != expectedSize
            {
                fail InvalidFormatError{"Invalid size for an uncompressed Unreal payload."}
            }

            return plain(bytes[64 until stored])
        }

        if (method != 3 and method != 4) or header[11] > 28
        {
            fail UnsupportedFormatError{"Unsupported Unreal bulk compression method."}
        }

        let blockSize = 1_u64 << header[11]
        let count     = cast(u64, Math.readBigEndian!{u32}(header, 12))
        if count != (expectedSize - 1) / blockSize + 1 or count > stored / 4
        {
            fail InvalidFormatError{"Invalid Unreal compression block count."}
        }

        var result = PayloadReader{size: expectedSize, stored: bytes[until stored], method: method, blockSize: blockSize}
        let sizes  = try reader.read(count * 4)
        var at     = reader.offset
        result.starts.reserve(count + 1)
        for index in count
        {
            result.starts.add(at)
            at += Math.readBigEndian!{u32}(sizes, index * 4)
        }

        result.starts.add(at)
        if at != stored
        {
            fail InvalidFormatError{"Unreal compression blocks do not fill their buffer."}
        }

        return #move result
    }

    mtd read(count: u64)->[..] const u8 fail
    {
        if .offset > .size or count > .size - .offset
        {
            fail InvalidFormatError{"Truncated Unreal payload."}
        }

        let start = .offset
        .offset += count
        if .method == 0 or not count
        {
            return count ? .stored[start until start + count] : []
        }

        let end = start + count
        if start < .windowStart or end > .windowStart + .window.count
        {
            try .fill(start / .blockSize, (end - 1) / .blockSize)
        }

        let at = start - .windowStart
        return .window.toSlice()[at until at + count]
    }

    mtd skip(count: u64) fail
    {
        if .offset > .size or count > .size - .offset
        {
            fail InvalidFormatError{"Truncated Unreal payload."}
        }

        .offset += count
    }

    // Returns where the blocks stored with the bytes of the block before them stop, no further than
    // `end`. The caller has read every byte from `start` to `offset`.
    //
    // Equal stored blocks decode to equal bytes: a long array that repeats one value is known from
    // the first of its blocks, without decoding the others. Returns `offset` when nothing repeats.
    mtd const repeatedUntil(start, end: u64)->u64
    {
        if .method == 0 or .offset < .blockSize
        {
            return .offset
        }

        let known = .offset / .blockSize - 1
        if known * .blockSize < start
        {
            return .offset
        }

        let stored = .storedBlock(known)
        var next   = known + 1
        while (next + 1) * .blockSize <= end and Slice.equals(.storedBlock(next), stored)
        {
            next += 1
        }

        return Math.max(.offset, next * .blockSize)
    }

    private mtd const storedBlock(index: u64)->[..] const u8 => .stored[.starts[index] until .starts[index + 1]]

    // Decodes the whole payload.
    mtd readAll()->Array!{u8} fail
    {
        var result: #returntype
        if .method == 0
        {
            result.add(.stored)
            return #move result
        }

        result.resizeUninitialized(.size)
        try .decodeBlocks(0, .starts.count - 1, result.toSlice())
        return #move result
    }

    // Returns how many bytes a scan that looks for repeated blocks reads at a time: a whole block at
    // least, wherever the read starts.
    mtd const scanBytes()->u64 => .method == 0 ? ReadBytes : .blockSize * 2

    mtd number!{T}()->T fail => Math.readLittleEndian!{T}(try .read(#sizeof(T)), 0)

    mtd count(maximum: u32)->u32 fail
    {
        let value = try .number!{u32}()
        if value > maximum
        {
            fail InvalidFormatError{"Unreal payload count exceeds the supported range."}
        }

        return value
    }

    mtd text()->String fail
    {
        let length = cast(s64, try .number!{s32}())
        let bytes  = length < 0 ? cast(u64, -length) * 2 : cast(u64, length)
        .offset -= 4
        var archive = Archive{bytes: try .read(4 + bytes)}
        return try archive.text()
    }

    // Reads `count` values into `target` a few blocks at a time.
    mtd array!{T}(target: *Array!{T}, count: u64) fail
    {
        const Step = ReadBytes / #sizeof(T)
        if .offset > .size or count > (.size - .offset) / #sizeof(T)
        {
            fail InvalidFormatError{"Truncated Unreal payload."}
        }

        target.resizeUninitialized(count)
        var done = 0_u64
        while done < count
        {
            try checkPayloadCancellation(.cancelled)
            let part  = Math.min(Step, count - done)
            let bytes = try .read(part * #sizeof(T))
            Memory.copy(target.storage() + done, bytes.buffer, bytes.count)
            done += part
        }
    }

    // Decodes blocks `first` to `last` into the window, and keeps those it already holds.
    private mtd fill(first, last: u64) fail
    {
        let start   = first * .blockSize
        let end     = Math.min((last + 1) * .blockSize, .size)
        var decoded = first
        if .window.count and start >= .windowStart and start < .windowStart + .window.count
        {
            let held = .windowStart + .window.count
            Memory.copyOverlapping(.window.storage(), .window.storage() + (start - .windowStart), held - start)
            decoded = (held - 1) / .blockSize + 1
        }

        // A failed block must not leave a window that looks decoded.
        .windowStart = Swag.U64.Max
        .window.resizeUninitialized(end - start)
        if decoded <= last
        {
            try .decodeBlocks(decoded, last + 1, .window.toSlice()[decoded * .blockSize - start to])
        }

        .windowStart = start
    }

    // Decodes blocks `first` until `end` into `output`, on the workers when there are several.
    private mtd decodeBlocks(first, end: u64, output: [..] u8) fail
    {
        const Batch = 64_u64
        let size   = .blockSize
        let method = .method
        let stored = .stored
        let starts = .starts.toSlice()
        for round in (end - first + Batch - 1) / Batch
        {
            try checkPayloadCancellation(.cancelled)
            let base  = first + round * Batch
            let count = Math.min(Batch, end - base)
            var native: [Batch] bool
            var errors: [Batch] Swag.Error
            let plan  = {stored: stored, starts: starts[base until base + count + 1], output: output[(base - first) * size to], size: size, method: method}
            parallel for |const plan, ref native, ref errors| index in count
            {
                let at = index * plan.size
                catch
                {
                    let input  = plan.stored[plan.starts[index] until plan.starts[index + 1]]
                    let target = plan.output[at until Math.min(at + plan.size, plan.output.count)]
                    native[index] = not (try decodeBlock(input, target, plan.method))
                } as error
                {
                    errors[index].capture(error)
                }
            }

            for index in count
            {
                try errors[index].raise()
                if not native[index]
                {
                    continue
                }

                if not .library.isOpen()
                {
                    .library = #move try loadOodleLibrary()
                }

                let block = base + index
                let at    = (block - first) * size
                try decompressOodle(ref .library, stored[starts[block] until starts[block + 1]], output[at until Math.min(at + size, output.count)])
            }
        }
    }
}

// Decodes one block, or returns false when only the native Oodle library reads it.
private func decodeBlock(input: [..] const u8, output: [..] u8, method: u8)->bool fail
{
    if input.count == output.count
    {
        Memory.copy(output.buffer, input.buffer, output.count)
        return true
    }

    if not input.count or input.count > output.count
    {
        fail InvalidFormatError{"Invalid Unreal compression block."}
    }

    if method == 4
    {
        try Compress.Lz4.decompressInto(output, input)
        return true
    }

    // Editor packages normally contain independent Kraken blocks.
    // Keep the native decoder for other codecs and coding modes.
    if input.count >= 2 and input[1] == 6 and output.count <= 262144
    {
        catch
        {
            try Compress.Kraken.decompressInto(output, input)
            return true
        } as error
        {
            if not (error is UnsupportedFormatError)
            {
                fail error
            }
        }
    }

    return false
}
