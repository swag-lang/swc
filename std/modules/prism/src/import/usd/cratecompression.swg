// The two codings a crate wraps its sections and arrays in: LZ4 blocks behind a chunk count, and
// integers stored as deltas of variable width that are then compressed as such a block.
#global namespace Usd

using Core

// The largest input of one LZ4 block. Longer data is cut in chunks of this size.
private const MaxBlockBytes = 0x7E00_0000_u64

// Reading four integers past the end of their bytes stays inside this padding.
private const IntegerPadding = 32_u64

#[Swag.Inline]
private func load!{T}(source: [..] const u8, at: u64)->T => cast([*] const T, source[at until at + #sizeof(T)].buffer)[0]

// Adds up the lengths of the sequences of an LZ4 block, which does not store its decoded size.
private func decodedBlockBytes(block: [..] const u8)->u64 fail
{
    #[Swag.Inline]
    func extendedLength(block: [..] const u8, at: *u64)->u64 fail
    {
        var length = 15_u64
        while deref at < block.count
        {
            let extra = block[deref at]
            deref at += 1
            length   += extra
            if extra < 255
            {
                return length
            }
        }

        fail invalidError("USD crate compressed block ends inside a length")
    }

    var result = 0_u64
    var at     = 0_u64
    while at < block.count
    {
        let token = block[at]
        at += 1
        var literals = cast(u64, token >> 4)
        if literals == 15
        {
            literals = try extendedLength(block, ref at)
        }

        if literals > block.count - at
        {
            fail invalidError("USD crate compressed block ends inside its literals")
        }

        at     += literals
        result += literals
        if at == block.count
        {
            return result
        }

        // The two bytes of the match distance.
        at += 2
        var match = cast(u64, token & 15)
        if match == 15
        {
            match = try extendedLength(block, ref at)
        }

        result += match + 4
    }

    fail invalidError("USD crate compressed block has no final literals")
}

// Decompresses `source`, whose first byte counts its chunks; 0 stands for a single block without
// a size. The result is followed by `padding` zero bytes. More than `maxBytes` decoded bytes is
// an error.
func crateDecompress(source: [..] const u8, maxBytes: u64, padding: u64 = 0)->Array!{u8} fail
{
    if source.count < 2
    {
        fail invalidError("USD crate compressed block is empty")
    }

    var blocks: Array!{#type [..] const u8}
    var sizes:  Array!{u64}
    var total = 0_u64
    if source[0] == 0
    {
        blocks.add(source[1 to])
    }
    else
    {
        var at = 1_u64
        for _ in source[0]
        {
            if source.count - at < 4
            {
                fail invalidError("USD crate compressed block ends inside its chunks")
            }

            let size = cast(u64, load!{u32}(source, at))
            at += 4
            if not size or size > source.count - at
            {
                fail invalidError("USD crate compressed block ends inside its chunks")
            }

            blocks.add(source[at until at + size])
            at += size
        }
    }

    for block in blocks
    {
        let size = try decodedBlockBytes(block)
        if size > maxBytes - total
        {
            fail invalidError("USD crate compressed block decodes to more than the % it can hold", Format.byteSize(maxBytes))
        }

        sizes.add(size)
        total += size
    }

    var result: Array!{u8}
    if total + padding == 0
    {
        return result
    }

    result.reserve(total + padding)
    result.count = total + padding
    Memory.clear(result.storage() + total, padding)

    var written = 0_u64
    for block, index in blocks
    {
        let output = Swag.makeSlice(result.storage() + written, sizes[index])
        catch Compress.Lz4.decompressInto(output, block) as error
        {
            fail invalidError("USD crate compressed block is invalid: %", Errors.message(error))
        }

        written += sizes[index]
    }

    return result
}

// Compresses `source` the way [[crateDecompress]] reads it.
func crateCompress(source: [..] const u8)->Array!{u8} fail
{
    var result: Array!{u8}
    if source.count <= MaxBlockBytes
    {
        let block = try Compress.Lz4.compress(source)
        result.reserve(block.count + 1)
        result.add(0)
        result.add(block.toSlice())
        return result
    }

    let chunks = (source.count + MaxBlockBytes - 1) / MaxBlockBytes
    if chunks > 127
    {
        fail limitError("USD crate cannot compress % in one block", Format.byteSize(source.count))
    }

    result.add(cast(u8, chunks))
    for chunk in chunks
    {
        let start = chunk * MaxBlockBytes
        let block = try Compress.Lz4.compress(source[start until Math.min(start + MaxBlockBytes, source.count)])
        let size  = cast(u32, block.count)
        result.add(Swag.makeSlice(cast([*] const u8, ref size), 4))
        result.add(block.toSlice())
    }

    return result
}

// Bytes `count` integers of `size` bytes need before compression when no delta is short.
private func maxIntegerBytes(count, size: u64)->u64 => size + (count + 3) / 4 + count * size

// Returns the most bytes `count` compressed integers can occupy, so that a reader refuses a block
// that is out of proportion with what it holds.
func maxCompressedIntegerBytes(count, size: u64)->u64
{
    let bytes = maxIntegerBytes(count, size)
    return bytes + bytes / 255 + 64 + 4 * (bytes / MaxBlockBytes)
}

// Decodes as many integers as `output` holds.
//
// The decompressed bytes are the most common delta, a two-bit code for each integer, then the
// deltas the codes call for: none for the common one, or one of three widths. `T` is unsigned:
// the sums wrap, which makes signed values come out right.
func decodeIntegers!{T}(output: [..] T, source: [..] const u8) fail
{
    let count = output.count
    const Size = #sizeof(T)
    if not count
    {
        return
    }

    let bytes       = try crateDecompress(source, maxIntegerBytes(count, Size), IntegerPadding)
    let end         = bytes.count - IntegerPadding
    let headerBytes = Size + (count + 3) / 4
    if end < headerBytes
    {
        fail invalidError("USD crate integers end inside their header")
    }

    let data   = bytes.toSlice()
    let codes  = data[Size until headerBytes]
    let common = load!{T}(data, 0)
    var at     = headerBytes
    var value: T
    for index in count
    {
        // Four deltas are at most as long as the padding, so one test covers a whole code byte.
        if not (index & 3) and at > end
        {
            break
        }

        switch (codes[index >> 2] >> cast(u32, (index & 3) * 2)) & 3
        {
        case 0:
            value = value + #wrap common

        case 1:
            #static if Size == 4
            {
                value = value + #wrap cast #wrap(T, load!{s8}(data, at))
            }
            else
            {
                value = value + #wrap cast #wrap(T, load!{s16}(data, at))
            }

            at += Size / 4

        case 2:
            #static if Size == 4
            {
                value = value + #wrap cast #wrap(T, load!{s16}(data, at))
            }
            else
            {
                value = value + #wrap cast #wrap(T, load!{s32}(data, at))
            }

            at += Size / 2

        default:
            value = value + #wrap load!{T}(data, at)
            at    += Size
        }

        output[index] = value
    }

    if at > end
    {
        fail invalidError("USD crate integers end before the last of % values", count)
    }
}

// Encodes and compresses integers the way [[decodeIntegers]] reads them.
func encodeIntegers!{T}(values: [..] const T)->Array!{u8} fail
{
    let count = values.count
    const Size = #sizeof(T)

    // Finds a delta that occurs often. An exact count of every delta would cost more than the
    // little it saves: each slot keeps one candidate, which the others that share it wear down.
    func commonDelta(values: [..] const T)->T
    {
        const Slots = 1024
        var candidates: [Slots] T
        var scores:     [Slots] u32
        var previous:   T
        for index in values.count
        {
            let delta = values[index] - #wrap previous
            previous = values[index]
            let slot = (cast #wrap(u32, delta) * #wrap 0x9E37_79B1_u32) >> 22
            if candidates[slot] == delta
            {
                scores[slot] += 1
            }
            else if scores[slot]
            {
                scores[slot] -= 1
            }
            else
            {
                candidates[slot] = delta
                scores[slot]     = 1
            }
        }

        var best = 0_u64
        for slot in Slots where scores[slot] > scores[best]
        {
            best = slot
        }

        return candidates[best]
    }

    // Reports whether `delta` survives being cut to `Narrow` and sign-extended.
    #[Swag.Inline]
    func fits!{Narrow}(delta: T)->bool => cast #wrap(T, cast #wrap(Narrow, delta)) == delta

    let common      = commonDelta(values)
    let headerBytes = Size + (count + 3) / 4
    var bytes: Array!{u8}
    bytes.reserve(maxIntegerBytes(count, Size))
    let data = Swag.makeSlice(bytes.storage(), bytes.capacity)
    Memory.clear(data[0 until headerBytes].buffer, headerBytes)
    cast([*] T, data[0 until Size].buffer)[0] = common

    var at = headerBytes
    var previous: T
    for index in count
    {
        let delta = values[index] - #wrap previous
        previous = values[index]
        if delta == common
        {
            continue
        }

        #static if Size == 4
        {
            let code: u8 = fits!{s8}(delta) ? 1 : fits!{s16}(delta) ? 2 : 3
        }
        else
        {
            let code: u8 = fits!{s16}(delta) ? 1 : fits!{s32}(delta) ? 2 : 3
        }

        // The low bytes of a little-endian integer are its narrow form.
        let width = code == 3 ? Size : code == 2 ? Size / 2 : Size / 4
        Memory.copy(data[at until at + width].buffer, cast([*] const u8, ref delta), width)
        data[Size + (index >> 2)] |= code << cast(u32, (index & 3) * 2)
        at += width
    }

    bytes.count = at
    return try crateCompress(bytes.toSlice())
}
