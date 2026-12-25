//! PIZ compression for OpenEXR: a palette of the values in use, a two-dimensional wavelet, and a
//! run-length Huffman code.
//
#global namespace Exr

using Core, Core.Errors, Core.Math, Swag

struct PizEncodeScratch
{
    order:   Array!{u64}     // Symbols sorted by frequency, with the frequency in the upper bits.
    weights: Array!{u64}     // Frequencies of the leaves, then of the inner nodes.
    parents: Array!{u32}
    codes:   Array!{u64}     // Code of each symbol above its length.
    counts:  Array!{u32}
}

private const CodeLengthBits = 6_u32
private const CodeLengthMask = 63_u64

private struct PizBitWriter
{
    output:   *Array!{u8}
    window:   u64
    buffered: u32
}

private impl PizBitWriter
{
    // Appends up to 58 bits.
    #[Swag.Inline]
    mtd write(value: u64, width: u32)
    {
        if .buffered + width > 64
        {
            .drain()
        }

        .window   = (.window << width) | value
        .buffered += width
    }

    mtd drain()
    {
        while .buffered >= 8
        {
            .buffered -= 8
            .output.add(cast(u8, (.window >> .buffered) & 0xFF))
        }
    }

    // Pads the last byte with zeros.
    mtd finish()
    {
        .drain()
        if .buffered
        {
            .output.add(cast(u8, (.window << (8 - .buffered)) & 0xFF))
            .buffered = 0
        }
    }
}

#[Swag.Inline]
private func waveletPair!{SIGNED: bool}(first, second: *u16)
{
    #static if SIGNED
    {
        // Values below 2^14 leave room for the differences of every level.
        let x = cast(s32, cast #bit(s16, deref first))
        let y = cast(s32, cast #bit(s16, deref second))
        deref first  = cast #bit(u16, cast(s16, (x + y) >> 1))
        deref second = cast #wrap(u16, cast #bit(u32, x - y))
    }
    else
    {
        // The modular form carries the sign of the difference in the top bit of the mean.
        let b          = cast(s32, deref second)
        let shifted    = (cast(s32, deref first) + 0x8000) & 0xFFFF
        let difference = shifted - b
        let mean       = (shifted + b) >> 1
        deref first  = cast(u16, (difference < 0 ? mean + 0x8000 : mean) & 0xFFFF)
        deref second = cast(u16, difference & 0xFFFF)
    }
}

// Transforms one plane of words, from single pixels to blocks as large as its smaller side.
private func applyPizWavelet!{SIGNED: bool}(plane: [*] u16, width, rows, step: u64)
{
    let stride = width * step
    let extent = Math.min(width, rows)
    var half   = 1_u64
    while half * 2 <= extent
    {
        let right = half * step
        let below = half * stride
        let next  = half * 2
        var y: u64
        while y + next <= rows
        {
            var x: u64
            while x + next <= width
            {
                let corner = plane + y * stride + x * step
                waveletPair!{SIGNED}(ref corner[0], ref corner[right])
                waveletPair!{SIGNED}(ref corner[below], ref corner[below + right])
                waveletPair!{SIGNED}(ref corner[0], ref corner[below])
                waveletPair!{SIGNED}(ref corner[right], ref corner[below + right])
                x += next
            }

            // A remaining column pairs vertically only.
            if width & half
            {
                let corner = plane + y * stride + x * step
                waveletPair!{SIGNED}(ref corner[0], ref corner[below])
            }

            y += next
        }

        if rows & half
        {
            var x: u64
            while x + next <= width
            {
                let corner = plane + y * stride + x * step
                waveletPair!{SIGNED}(ref corner[0], ref corner[right])
                x += next
            }
        }

        half = next
    }
}

// Assigns an optimal code to every symbol with a nonzero count. `counts` ends with the repeat symbol.
private func buildPizCodes(scratch: *PizEncodeScratch, firstSymbol, repeatSymbol: u32)
{
    scratch.order.clear()
    for symbol in firstSymbol to repeatSymbol
    {
        let count = scratch.counts[symbol]
        if count
        {
            scratch.order.add((cast(u64, count) << 17) | symbol)
        }
    }

    // Merge the two lightest nodes repeatedly. Inner nodes appear in increasing weight, so two sorted
    // queues replace a heap.
    scratch.order.sort()
    let leaves = scratch.order.count
    let nodes  = leaves * 2 - 1
    scratch.weights.resize(nodes)
    scratch.parents.resize(nodes)
    for index in leaves
    {
        scratch.weights[index] = scratch.order[index] >> 17
    }

    var leaf: u64
    var inner = leaves
    for node in leaves until nodes
    {
        var weight: u64
        for 2
        {
            var child: u64
            if leaf < leaves and (inner == node or scratch.weights[leaf] <= scratch.weights[inner])
            {
                child = leaf
                leaf  += 1
            }
            else
            {
                child = inner
                inner += 1
            }

            weight += scratch.weights[child]
            scratch.parents[child] = cast(u32, node)
        }

        scratch.weights[node] = weight
    }

    // Replace weights with depths, from the root down.
    var widths: [64] u64
    scratch.weights[nodes - 1] = 0
    for node in rangeTo(0_u64, nodes - 2).reversed()
    {
        scratch.weights[node] = scratch.weights[scratch.parents[node]] + 1
        if node < leaves
        {
            widths[scratch.weights[node]] += 1
        }
    }

    // Longer codes take the numerically smaller prefixes, and symbols of one length are ascending.
    var next: [64] u64
    var code: u64
    for width in rangeTo(1_u64, 58_u64).reversed()
    {
        next[width] = code
        code        = (code + widths[width]) >> 1
    }

    scratch.codes.resize(cast(u64, repeatSymbol) + 1)
    Memory.clear(scratch.codes.storage(), scratch.codes.count * 8)
    for index in leaves
    {
        scratch.codes[scratch.order[index] & 0x1_FFFF] = scratch.weights[index]
    }

    for symbol in firstSymbol to repeatSymbol
    {
        let width = scratch.codes[symbol]
        if width
        {
            scratch.codes[symbol] = (next[width] << CodeLengthBits) | width
            next[width] += 1
        }
    }
}

#[Swag.Inline]
private func writePizRun(bits: *PizBitWriter, code, repeatCode: u64, repeats: u64)
{
    let width       = cast(u32, code & CodeLengthMask)
    let repeatWidth = cast(u32, repeatCode & CodeLengthMask)
    if width + repeatWidth + 8 < width * repeats
    {
        bits.write(code >> CodeLengthBits, width)
        bits.write(repeatCode >> CodeLengthBits, repeatWidth)
        bits.write(repeats, 8)
        return
    }

    for repeats + 1
    {
        bits.write(code >> CodeLengthBits, width)
    }
}

private func patchU32(output: *Array!{u8}, offset: u64, value: u32)
{
    let bytes = Math.nativeToLittleEndian(value)
    Memory.copy(output.storage() + offset, ref bytes, 4)
}

// Appends the code lengths and the coded words. This is the inverse of `decodePizHuffman`.
func encodePizHuffman(words: [..] const u16, scratch: *PizEncodeScratch, output: *Array!{u8})
    where ends scratch.counts
{
    scratch.counts.resize(65537)
    Memory.clear(scratch.counts.storage(), scratch.counts.count * 4)
    for word in words
    {
        scratch.counts[word] += 1
    }

    var firstSymbol: u32
    while not scratch.counts[firstSymbol]
    {
        firstSymbol += 1
    }

    var repeatSymbol = 65536_u32
    while not scratch.counts[repeatSymbol - 1]
    {
        repeatSymbol -= 1
    }

    // The symbol past the largest word announces a repeat count.
    scratch.counts[repeatSymbol] = 1
    buildPizCodes(scratch, firstSymbol, repeatSymbol)
    let header = output.count
    output.resize(header + 20)
    Memory.clear(output.storage() + header, 20)

    // Code lengths take 6 bits. Longer tags stand for runs of unused symbols.
    var bits: PizBitWriter = {output: output}
    var symbol = firstSymbol
    while symbol <= repeatSymbol
    {
        let width = scratch.codes[symbol] & CodeLengthMask
        symbol += 1
        if width
        {
            bits.write(width, CodeLengthBits)
            continue
        }

        var zeros = 1_u64
        while zeros < 261 and not scratch.codes[symbol]
        {
            symbol += 1
            zeros  += 1
        }

        if zeros >= 6
        {
            bits.write(63, CodeLengthBits)
            bits.write(zeros - 6, 8)
        }
        else
        {
            bits.write(zeros == 1 ? 0 : 57 + zeros, CodeLengthBits)
        }
    }

    bits.finish()
    let tableEnd   = output.count
    let repeatCode = scratch.codes[repeatSymbol]
    var index:       u64
    var payloadBits: u64
    while index < words.count
    {
        let word = words[index]
        var run  = 1_u64
        while index + run < words.count and run < 256 and words[index + run] == word
        {
            run += 1
        }

        let code = scratch.codes[word]
        writePizRun(ref bits, code, repeatCode, run - 1)
        index += run
    }

    bits.drain()
    payloadBits = (output.count - tableEnd) * 8 + bits.buffered
    bits.finish()
    patchU32(output, header, firstSymbol)
    patchU32(output, header + 4, repeatSymbol)
    patchU32(output, header + 8, cast(u32, tableEnd - header - 20))
    patchU32(output, header + 12, cast(u32, payloadBits))
}

func encodePiz(source: [..] const u8, planes: [..] const ChunkPlane, rows: u64, scratch: *CompressScratch)
    where ends scratch.huffman.counts
    where ends scratch.words
{
    // Gather each channel as one plane of 16-bit words and mark the values in use.
    scratch.words.resize(source.count / 2)
    let words:  [..] u16 = scratch.words.toSlice()
    var used:   [1024] u64
    var offset: u64
    for ref plane in planes
    {
        let rowWords = plane.width * plane.sampleBytes / 2
        for row in rows
        {
            let input = cast([*] const u16, source.buffer + plane.offset + row * plane.stride)
            for index in rowWords
            {
                let word = Math.littleEndianToNative(input[index])
                words[offset + index] = word
                used[word >> 6]       |= 1_u64 << (word & 63)
            }

            offset += rowWords
        }
    }

    // Zero is always in the palette, and the bitmap leaves it out.
    var palette: Array!{u16}
    palette.resize(65536)
    var entries = 1_u32
    var first   = 8191_u32
    var last: u32
    used[0]    &= ~1_u64
    palette[0] = 0
    for value in 1_u32 until 65536
    {
        if used[value >> 6] & (1_u64 << (value & 63))
        {
            palette[value] = cast(u16, entries)
            entries        += 1
            first          = Math.min(first, value >> 3)
            last           = value >> 3
        }
    }

    for index in words.count
    {
        words[index] = palette[words[index]]
    }

    let output = ref scratch.bytes
    output.clear()
    output.reserve(source.count)
    output.add([cast(u8, first & 0xFF), cast(u8, first >> 8), cast(u8, last & 0xFF), cast(u8, last >> 8)])
    if first <= last
    {
        for byte in first to last
        {
            output.add(cast(u8, (used[byte >> 3] >> ((byte & 7) * 8)) & 0xFF))
        }
    }

    offset = 0
    for ref plane in planes
    {
        let step = plane.sampleBytes / 2
        for word in step
        {
            if entries > 16384
            {
                applyPizWavelet!{false}(scratch.words.storage() + offset + word, plane.width, rows, step)
            }
            else
            {
                applyPizWavelet!{true}(scratch.words.storage() + offset + word, plane.width, rows, step)
            }
        }

        offset += plane.width * step * rows
    }

    let lengthOffset = output.count
    output.resize(lengthOffset + 4)
    encodePizHuffman(words, ref scratch.huffman, output)
    patchU32(output, lengthOffset, cast(u32, output.count - lengthOffset - 4))
}
