//! Format: Vorbis I audio decoder.
//! Supported: The identification and setup headers, codebooks with every lookup type, floor types 0 and 1, residue types 0, 1, and 2, channel coupling, both block sizes with every window shape, one to eight channels delivered in WAVE order, packets handed over raw or inside runs of Ogg pages, and the trimming of the first and last pages their granule positions ask for.
//! Not supported: The comment header, which is skipped, and chained streams beyond their first link.
//! Role: This file owns Vorbis packet syntax, spectral reconstruction, lapping, and PCM output.
//
#global #[Swag.StrictSafety]
#global namespace Vorbis

using Core, Core.Errors, Core.Math

internal const MaxChannels    = 8_u32
private const MinBlockSize    = 64_u32
private const MaxBlockSize    = 8192_u32
private const MaxCodewordBits = 32_u32

// Workers that the packets of one page can keep busy, with eight packets each.
private const PageWorkerCount = cast(u64, Ogg.MaxSegments) / 8 - 1

// Vorbis transmits a codeword's first bit in the low bit of the packet window.
private const PrefixBits  = 8_u32
private const PrefixCount = 1_u32 << PrefixBits
private const PrefixMask  = PrefixCount - 1
private const LeafBits    = 4_u32
private const LeafMask    = (1 << LeafBits) - 1

// Speaker masks for the channel counts the format defines, in WAVE order.
private const SpeakerMasks: [9] u32 = [0, 0x0004, 0x0003, 0x0007, 0x0033, 0x0037, 0x003F, 0x070F, 0x063F]

// Where each Vorbis channel of a stream lands in the WAVE order of the same speakers.
//
// Vorbis orders a stream as left, center, right, then the surrounds, then the low-frequency
// channel; WAVE puts the center third, the low-frequency channel fourth, and the sides last.
private const ChannelSlots: [9, 8] u32 = [
    [0, 0, 0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0, 0, 0],
    [0, 1, 0, 0, 0, 0, 0, 0],
    [0, 2, 1, 0, 0, 0, 0, 0],
    [0, 1, 2, 3, 0, 0, 0, 0],
    [0, 2, 1, 3, 4, 0, 0, 0],
    [0, 2, 1, 4, 5, 3, 0, 0],
    [0, 2, 1, 5, 6, 4, 3, 0],
    [0, 2, 1, 6, 7, 4, 5, 3]]

// Returns the WAVE speaker mask of a stream of `channels` channels.
internal func speakerMask(channels: u32)->u32 => channels <= 8 ? SpeakerMasks[channels] : 0

// Returns where channel `channel` of a stream of `channels` channels lands in WAVE order.
internal func channelSlot(channels, channel: u32)->u32 => ChannelSlots[channels, channel]

// Unpacks the 32-bit floating-point representation the format uses for codebook scales.
private func unpackFloat(raw: u32)->f32
{
    let mantissa = cast(f64, raw & 0x1FFFFF)
    let exponent = cast(u64, (raw >> 21) & 0x3FF) + (1023 - 788)
    let value    = mantissa * cast #bit(f64, exponent << 52)
    return cast(f32, (raw & 0x80000000 ? -value : value))
}

// Reads the bits of a Vorbis packet, least significant bit first.
//
// Reading past the end returns zeros and records the overrun; the format treats running out of
// data inside the audio of a packet as a normal event, so the decoder checks the flag where it
// matters rather than failing on the spot.
internal struct BitReader
{
    #[Swag.View]
    data:    [..] const u8
    size:    u64
    bitPos:  u64
    overran: bool
}

private impl BitReader
{
    func create(payload: [..] const u8)->BitReader => BitReader{payload, payload.count, 0, false}

    mtd const remainingBits()->u64 => .size * 8 - .bitPos

    // Reads `count` bits, at most 32, as an unsigned value.
    mtd read(count: u32)->u32
    {
        if not count
        {
            return 0
        }

        if .bitPos + count > .size * 8
        {
            .overran = true
            .bitPos  = .size * 8
            return 0
        }

        var result = 0_u32
        var got    = 0_u32
        while got < count
        {
            let bitOffset = cast(u32, (.bitPos & 7))
            let available = 8 - bitOffset
            let take      = Math.min(available, count - got)
            let value     = (cast(u32, .data[.bitPos >> 3]) >> bitOffset) & ((1_u32 << take) - 1)
            result  |= value << got
            got     += take
            .bitPos += take
        }

        return result
    }

    mtd readFlag()->bool => .read(1) != 0
}

// One codebook of the setup header: a prefix code over its entries, and the vectors the entries
// may name.
private struct Codebook
{
    dimensions:  u32
    entries:     u32
    usedEntries: u32
    lookupType:  u32
    lengths:     Array!{u8}
    children:    Array!{s32}           // Two per node; a positive value names a node, a negative one a leaf holding entry `-value - 1`, zero is unassigned.
    values:      Array!{f32}           // Lookup vectors, `dimensions` values per entry, empty without a lookup.
    prefixes:    [PrefixCount] s32     // Continuation nodes, packed leaves, or zero for unassigned.
}

private impl Codebook
{
    // Returns the largest count whose `dimensions`-th power fits the entries: the size of the
    // value list a lookup of type 1 spreads over every dimension.
    mtd const lookup1Values()->u32
    {
        if not .entries
        {
            return 0
        }

        var count = cast(u32, Math.floor(Math.pow(cast(f64, .entries), 1.0 / cast(f64, .dimensions))))
        if not count
        {
            count = 1
        }

        while count > 1 and not .powerFits(count)
        {
            count -= 1
        }

        while .powerFits(count + 1)
        {
            count += 1
        }

        return count
    }

    mtd const powerFits(base: u32)->bool
    {
        var product = 1_u64
        for _ in .dimensions
        {
            product *= base
            if product > .entries
            {
                return false
            }
        }

        return true
    }

    // Adds the leaf of `entry`, starting at an ancestor that the build has
    // already visited. The path records node indices for the next codeword.
    mtd insert(codeword, length, entry, common: u32, path: *[33] u32) fail
    {
        var node = (deref path)[common]
        var bit  = length - common
        while bit
        {
            bit -= 1
            let slot  = cast(u64, node) * 2 + ((codeword >> bit) & 1)
            let child = .children[slot]
            if not bit
            {
                if child
                {
                    fail InvalidFormatError{"Vorbis codebook assigns one codeword twice"}
                }

                .children[slot] = -cast(s32, entry) - 1
                return
            }

            if child < 0
            {
                fail InvalidFormatError{"Vorbis codebook prefixes one codeword with another"}
            }

            if not child
            {
                .children.add(0)
                .children.add(0)
                let created = cast(s32, (.children.count / 2 - 1))
                .children[slot] = created
                node = cast(u32, created)
            }
            else
            {
                node = cast(u32, child)
            }

            (deref path)[length - bit] = node
        }
    }

    // Assigns every used entry the lowest codeword of its length that no earlier entry took or
    // prefixes, the way clause 3.2.1 of the specification lays out the tree.
    mtd buildTree() fail
    {
        .children.clear()
        .children.add(0)
        .children.add(0)
        .usedEntries = 0

        var marker, path: [33] u32
        var previousCodeword = 0_u32
        var previousDepth    = 0_u32
        for length, index in .lengths where length
        {
            let bits  = cast(u32, length)
            var entry = marker[bits]
            if bits < 32 and (entry >> bits)
            {
                fail InvalidFormatError{"Vorbis codebook lengths overpopulate the tree"}
            }

            let aligned = entry << (32 - bits)
            let shared  = cast(u32, Swag.leadingZeros(previousCodeword ^ aligned))
            let common  = Math.min(shared, previousDepth, bits - 1)
            try .insert(entry, bits, cast(u32, index), common, ref path)
            previousCodeword = aligned
            previousDepth    = bits - 1
            .usedEntries     += 1

            // Advance the marker of this length, carrying into the shorter ones that shared the branch.
            var level = bits
            while level
            {
                if marker[level] & 1
                {
                    if level == 1
                    {
                        marker[1] += 1
                    }
                    else
                    {
                        marker[level] = marker[level - 1] << 1
                    }

                    break
                }

                marker[level] += 1
                level         -= 1
            }

            // The longer markers that hung from the node just taken now hang from the next one.
            var longer = bits + 1
            while longer < 33
            {
                if (marker[longer] >> 1) != entry
                {
                    break
                }

                entry          = marker[longer]
                marker[longer] = marker[longer - 1] << 1
                longer         += 1
            }
        }

        // A single codeword of length one is the one tree the format allows to stay incomplete.
        if .usedEntries == 1 and marker[2] == 2
        {
            return
        }

        for level in 1_u32 until 33
        {
            if marker[level] & (0xFFFFFFFF_u32 >> (32 - level))
            {
                fail InvalidFormatError{"Vorbis codebook lengths underpopulate the tree"}
            }
        }
    }

    // Resolves short codewords and the starting nodes of longer ones in a single lookup.
    // A negative leaf packs the entry index above the four bits that hold its length.
    mtd buildPrefixes()
    {
        #[Swag.Inline]
        func pack(child: s32, depth: u32)->s32
            => child < 0 ? -(((-child - 1) << LeafBits) | cast(s32, depth)) : child

        let children = .children.toSlice()
        .prefixes[0] = pack(children[0], 1)
        .prefixes[1] = pack(children[1], 1)

        // Each new bit either descends to a child or repeats a resolved short
        // codeword. Expanding by depth reuses each resolved prefix for both new slots.
        for depth in 2_u32 until PrefixBits + 1
        {
            let width = 1_u32 << (depth - 1)
            for prefix in width
            {
                let child = .prefixes[prefix]
                if child <= 0
                {
                    .prefixes[prefix + width] = child
                    continue
                }

                let node = cast(u64, child) * 2
                .prefixes[prefix]         = pack(children[node], depth)
                .prefixes[prefix + width] = pack(children[node + 1], depth)
            }
        }
    }

    // Reads a common codeword from its prefix, falling back to the tree for longer ones.
    #[Swag.Inline]
    mtd const decode(reader: *BitReader)->s32
    {
        let position = reader.bitPos
        let offset   = position >> 3
        if reader.size - offset >= 2
        {
            let window = Math.readLittleEndian!{u16}(reader.data, offset)
            let prefix = (cast(u32, window) >> cast(u32, position & 7)) & PrefixMask
            let child  = .prefixes[prefix]
            if child < 0
            {
                let leaf = -child
                reader.bitPos = position + cast(u64, leaf & LeafMask)
                return leaf >> LeafBits
            }

            if child
            {
                reader.bitPos = position + PrefixBits
                return .decodeTree(reader, cast(u32, child), PrefixBits)
            }
        }

        return .decodeTree(reader, 0, 0)
    }

    mtd const decodeTree(reader: *BitReader, startNode, depth: u32)->s32
    {
        if not .usedEntries
        {
            return -1
        }

        let children = .children.toSlice()
        var node     = startNode
        let position = reader.bitPos
        let byteAt   = position >> 3
        if depth >= PrefixBits and not reader.overran and reader.size - byteAt >= 4
        {
            // Past the prefix, all remaining tree bits fit in one unaligned word.
            var bits = Math.readLittleEndian!{u32}(reader.data, byteAt) >> cast(u32, position & 7)
            for step in depth until MaxCodewordBits
            {
                let child = children[cast(u64, node) * 2 + (bits & 1)]
                if child <= 0
                {
                    reader.bitPos = position + step - depth + 1
                    return child < 0 ? -child - 1 : -1
                }

                node = cast(u32, child)
                bits >>= 1
            }

            reader.bitPos = position + MaxCodewordBits - depth
            return -1
        }

        for _ in depth until MaxCodewordBits
        {
            let bit = reader.read(1)
            if reader.overran
            {
                return -1
            }

            let child = children[cast(u64, node) * 2 + bit]
            if child < 0
            {
                return -child - 1
            }

            if not child
            {
                return -1
            }

            node = cast(u32, child)
        }

        return -1
    }

    // The stereo residue path consumes a ninth bit before a longer tree walk.
    #[Swag.Inline]
    mtd const decodeStereo(reader: *BitReader)->s32
    {
        let position = reader.bitPos
        let offset   = position >> 3
        if reader.size - offset >= 2
        {
            let window = Math.readLittleEndian!{u16}(reader.data, offset)
            let bits   = cast(u32, window) >> cast(u32, position & 7)
            let child  = .prefixes[bits & PrefixMask]
            if child < 0
            {
                let leaf = -child
                reader.bitPos = position + cast(u64, leaf & LeafMask)
                return leaf >> LeafBits
            }

            if child
            {
                // The two-byte window already contains a ninth bit at every alignment.
                let next = .children[cast(u64, child) * 2 + ((bits >> PrefixBits) & 1)]
                reader.bitPos = position + PrefixBits + 1
                if next <= 0
                {
                    return next < 0 ? -next - 1 : -1
                }

                return .decodeTree(reader, cast(u32, next), PrefixBits + 1)
            }
        }

        return .decodeTree(reader, 0, 0)
    }

    mtd parse(reader: *BitReader, prepareSamples: bool) fail
    {
        if reader.read(24) != 0x564342
        {
            fail InvalidFormatError{"Vorbis codebook has no synchronization pattern"}
        }

        .dimensions = reader.read(16)
        .entries    = reader.read(24)
        if not .dimensions
        {
            fail InvalidFormatError{"Vorbis codebook has no dimensions"}
        }

        .lengths.resize(.entries)

        if not reader.readFlag()
        {
            let sparse = reader.readFlag()
            for index in .entries
            {
                if sparse and not reader.readFlag()
                {
                    .lengths[index] = 0
                }
                else
                {
                    .lengths[index] = cast(u8, (reader.read(5) + 1))
                }
            }
        }
        else
        {
            var current = reader.read(5) + 1
            var index   = 0_u32
            while index < .entries
            {
                let count = reader.read(Math.bitWidth(.entries - index))
                if count > .entries - index
                {
                    fail InvalidFormatError{"Vorbis codebook length runs exceed its entries"}
                }

                for _ in count
                {
                    .lengths[index] = cast(u8, current)
                    index += 1
                }

                current += 1
                if current > MaxCodewordBits
                {
                    fail InvalidFormatError{"Vorbis codebook length exceeds thirty-two bits"}
                }
            }
        }

        if reader.overran
        {
            fail InvalidFormatError{"Vorbis setup header is truncated"}
        }

        try .buildTree()
        if prepareSamples
        {
            .buildPrefixes()
        }

        .lookupType = reader.read(4)
        if not .lookupType
        {
            return
        }

        if .lookupType > 2
        {
            fail InvalidFormatError{"Vorbis codebook uses a reserved lookup type"}
        }

        let minimum   = unpackFloat(reader.read(32))
        let delta     = unpackFloat(reader.read(32))
        let valueBits = reader.read(4) + 1
        let sequence  = reader.readFlag()
        let quantized = .lookupType == 1 ? cast(u64, .lookup1Values()) :
                        cast(u64, .entries) * cast(u64, .dimensions)
        let quantizedBits = quantized * cast(u64, valueBits)
        if quantizedBits > reader.remainingBits()
        {
            fail InvalidFormatError{"Vorbis codebook lookup values are truncated"}
        }

        if not prepareSamples
        {
            // Framing still validates the lookup length but only reads modes from packets.
            if reader.overran
            {
                fail InvalidFormatError{"Vorbis setup header is truncated"}
            }

            reader.bitPos += quantizedBits
            return
        }

        var quant: Array!{f32}
        quant.resize(quantized)
        for index in quantized
        {
            quant[index] = cast(f32, reader.read(valueBits))
        }

        if reader.overran
        {
            fail InvalidFormatError{"Vorbis setup header is truncated"}
        }

        let valueCount = cast(u64, .entries) * cast(u64, .dimensions)
        .values.resize(valueCount)
        for entry in .entries
        {
            var last   = 0.0_f32
            var digits = entry
            for dimension in .dimensions
            {
                var index: u64
                if .lookupType == 1
                {
                    let digitBase = cast(u32, quantized)
                    let remaining = digits / digitBase
                    index  = digits - remaining * digitBase
                    digits = remaining
                }
                else
                {
                    index = cast(u64, entry) * cast(u64, .dimensions) + dimension
                }

                let value = quant[index] * delta + minimum + last
                if sequence
                {
                    last = value
                }

                .values[cast(u64, entry) * cast(u64, .dimensions) + dimension] = value
            }
        }
    }
}

// A consecutive run of lines sharing one Floor 0 Bark bin.
private struct BarkBand
{
    end:    u32
    cosine: f64
}

// One floor of the setup header, of type 0 or 1.
private struct Floor
{
    kind: u32

    // Type 0: a linear predictive envelope over a bark-scaled map.
    order:           u32
    rate:            u32
    barkMapSize:     u32
    amplitudeBits:   u32
    amplitudeOffset: u32
    books:           Array!{u32}
    barkBands:       [2] Array!{BarkBand}     // Contiguous Bark bands for each block size.

    // Type 1: a piecewise linear curve through posts on a fixed grid.
    partitions:      u32
    partitionClass:  [32] u32
    classDimensions: [16] u32
    classSubclasses: [16] u32
    classMasterbook: [16] u32
    subclassBooks:   [16, 8] s32
    multiplier:      u32
    posts:           Array!{u32}     // X position of every post, in the order the packet states them.
    sortedPosts:     Array!{u32}     // Post indices in increasing X.
    lowNeighbor:     Array!{u32}     // For every post, the nearest lower earlier post.
    highNeighbor:    Array!{u32}     // For every post, the nearest higher earlier post.
}

private impl Floor
{
    mtd parse(reader: *BitReader, codebooks: u32) fail
    {
        .kind = reader.read(16)
        if .kind == 0
        {
            try .parseType0(reader, codebooks)
        }
        else if .kind == 1
        {
            try .parseType1(reader, codebooks)
        }
        else
        {
            fail InvalidFormatError{"Vorbis floor uses a reserved type"}
        }
    }

    mtd parseType0(reader: *BitReader, codebooks: u32) fail
    {
        .order           = reader.read(8)
        .rate            = reader.read(16)
        .barkMapSize     = reader.read(16)
        .amplitudeBits   = reader.read(6)
        .amplitudeOffset = reader.read(8)
        let count = reader.read(4) + 1
        for _ in count
        {
            let book = reader.read(8)
            if book >= codebooks
            {
                fail InvalidFormatError{"Vorbis floor names a codebook that does not exist"}
            }

            .books.add(book)
        }

        if not .order or not .rate or not .barkMapSize
        {
            fail InvalidFormatError{"Vorbis floor 0 states an empty configuration"}
        }
    }

    mtd parseType1(reader: *BitReader, codebooks: u32) fail
    {
        .partitions = reader.read(5)
        var maxClass = 0_u32
        for index in .partitions
        {
            .partitionClass[index] = reader.read(4)
            maxClass = Math.max(maxClass, .partitionClass[index] + 1)
        }

        for cls in maxClass
        {
            .classDimensions[cls] = reader.read(3) + 1
            .classSubclasses[cls] = reader.read(2)
            if .classSubclasses[cls]
            {
                .classMasterbook[cls] = reader.read(8)
                if .classMasterbook[cls] >= codebooks
                {
                    fail InvalidFormatError{"Vorbis floor names a codebook that does not exist"}
                }
            }

            for sub in 1_u32 << .classSubclasses[cls]
            {
                let book = cast(s32, reader.read(8)) - 1
                if book >= cast(s32, codebooks)
                {
                    fail InvalidFormatError{"Vorbis floor names a codebook that does not exist"}
                }

                .subclassBooks[cls, sub] = book
            }
        }

        .multiplier = reader.read(2) + 1
        let rangeBits = reader.read(4)
        .posts.add(0)
        .posts.add(1_u32 << rangeBits)
        for index in .partitions
        {
            let cls = .partitionClass[index]
            for _ in .classDimensions[cls]
            {
                .posts.add(reader.read(rangeBits))
            }
        }

        if reader.overran
        {
            fail InvalidFormatError{"Vorbis setup header is truncated"}
        }

        // The posts are rendered in increasing X, and every post after the first two predicts
        // itself from the nearest earlier posts on either side.
        let count = cast(u32, .posts.count)
        .sortedPosts.resize(count)
        for index in count
        {
            .sortedPosts[index] = index
        }

        for first in count
        {
            for second in first + 1 until count
            {
                if .posts[.sortedPosts[second]] < .posts[.sortedPosts[first]]
                {
                    let swap = .sortedPosts[first]
                    .sortedPosts[first]  = .sortedPosts[second]
                    .sortedPosts[second] = swap
                }
            }
        }

        for index in 1_u32 until count
        {
            if .posts[.sortedPosts[index]] == .posts[.sortedPosts[index - 1]]
            {
                fail InvalidFormatError{"Vorbis floor places two posts at the same position"}
            }
        }

        .lowNeighbor.resize(count)
        .highNeighbor.resize(count)
        for index in 2_u32 until count
        {
            var low  = 0_u32
            var high = 1_u32
            for earlier in index
            {
                if .posts[earlier] < .posts[index] and .posts[earlier] >= .posts[low]
                {
                    low = earlier
                }

                if .posts[earlier] > .posts[index] and .posts[earlier] <= .posts[high]
                {
                    high = earlier
                }
            }

            .lowNeighbor[index]  = low
            .highNeighbor[index] = high
        }
    }

    // Builds the runs of spectral lines sharing a Bark bin, including its cosine.
    mtd buildBarkBands(which: u32, half: u32)
    {
        func bark(frequency: f64)->f64 => 13.1 * Math.atan(0.00074 * frequency) + 2.24 * Math.atan(1.85e-8 * frequency * frequency) + 1e-4 * frequency

        let bands = ref .barkBands[which]
        bands.clear()
        let nyquist  = cast(f64, .rate) / 2.0
        let scale    = cast(f64, .barkMapSize) / bark(nyquist)
        let step     = nyquist / cast(f64, half)
        let lastBin  = cast(s64, .barkMapSize) - 1
        var previous = -1_s64
        for line in half
        {
            let raw = cast(s64, Math.floor(bark(step * cast(f64, line)) * scale))
            let bin = Math.clamp(raw, 0_s64, lastBin)
            if bin == previous
            {
                (deref bands)[bands.count - 1].end = line + 1
            }
            else
            {
                let omega = Math.ConstF64.Pi * cast(f64, bin) / cast(f64, .barkMapSize)
                bands.add(BarkBand{line + 1, Math.cos(omega)})
                previous = bin
            }
        }
    }
}

// One residue of the setup header, of type 0, 1, or 2.
private struct Residue
{
    kind:            u32
    begin:           u32
    end:             u32
    partitionSize:   u32
    classifications: u32
    classbook:       u32
    stages:          u32     // Passes the cascade of any class needs.
    partitionValues: u64
    classDigits:     Array!{u8}
    books:           [64, 8] s32
}

private impl Residue
{
    // Returns the largest number of partition classes that a block of this size needs, with `wordSize` in each codeword.
    mtd const classCount(half: u32, channels: u32, wordSize: u64)->u64
    {
        let size       = cast(u64, half) * (.kind == 2 ? channels : 1)
        let partitions = (Math.min(cast(u64, .end), size) - Math.min(cast(u64, .begin), size)) / .partitionSize
        let words      = (partitions + wordSize - 1) / wordSize
        return words * wordSize * (.kind == 2 ? 1 : channels)
    }

    mtd parse(reader: *BitReader, codebooks: [..] const Codebook) fail
    {
        .kind = reader.read(16)
        if .kind > 2
        {
            fail InvalidFormatError{"Vorbis residue uses a reserved type"}
        }

        .begin           = reader.read(24)
        .end             = reader.read(24)
        .partitionSize   = reader.read(24) + 1
        .classifications = reader.read(6) + 1
        .classbook       = reader.read(8)
        if .classbook >= codebooks.count
        {
            fail InvalidFormatError{"Vorbis residue names a codebook that does not exist"}
        }

        var cascade: [64] u32
        for cls in .classifications
        {
            var bits = reader.read(3)
            if reader.readFlag()
            {
                bits |= reader.read(5) << 3
            }

            cascade[cls] = bits
            .stages      = Math.max(.stages, Math.bitWidth(bits))
        }

        for cls in .classifications
        {
            for stage in 8
            {
                .books[cls, stage] = -1
                if cascade[cls] & (1_u32 << stage)
                {
                    let book = reader.read(8)
                    if book >= codebooks.count
                    {
                        fail InvalidFormatError{"Vorbis residue names a codebook that does not exist"}
                    }

                    if not codebooks[book].lookupType
                    {
                        fail InvalidFormatError{"Vorbis residue names a codebook that carries no vectors"}
                    }

                    .books[cls, stage] = cast(s32, book)
                }
            }
        }

        if reader.overran
        {
            fail InvalidFormatError{"Vorbis setup header is truncated"}
        }

        let book = ref codebooks[.classbook]
        .partitionValues = 1
        for _ in book.dimensions
        {
            if .partitionValues > Swag.U32.Max
            {
                break
            }

            .partitionValues *= .classifications
        }

        // Decode small classification words once. Large sparse books use the same base
        // conversion while reading the packet, keeping setup allocation bounded.
        let entries = Math.min(cast(u64, book.entries), .partitionValues)
        let count   = entries * book.dimensions
        if count <= 4096
        {
            .classDigits.resize(count)
            for entry in entries
            {
                var value   = entry
                var divisor = .partitionValues / .classifications
                for digit in book.dimensions
                {
                    .classDigits[entry * book.dimensions + digit] = cast(u8, value / divisor)
                    value   %= divisor
                    divisor = Math.max(1_u64, divisor / .classifications)
                }
            }
        }
    }
}

// One mapping of the setup header: which floor and residue each channel uses, and the coupling.
private struct Mapping
{
    submaps:       u32
    couplingSteps: u32
    magnitude:     Array!{u32}
    angle:         Array!{u32}
    mux:           [MaxChannels] u32
    submapFloor:   [16] u32
    submapResidue: [16] u32
}

private impl Mapping
{
    mtd parse(reader: *BitReader, channels, floors, residues: u32) fail
    {
        if reader.read(16) != 0
        {
            fail InvalidFormatError{"Vorbis mapping uses a reserved type"}
        }

        .submaps = reader.readFlag() ? reader.read(4) + 1 : 1
        if reader.readFlag()
        {
            .couplingSteps = reader.read(8) + 1
            let bits = Math.bitWidth(channels - 1)
            for _ in .couplingSteps
            {
                let magnitude = reader.read(bits)
                let angle     = reader.read(bits)
                if magnitude >= channels or angle >= channels or magnitude == angle
                {
                    fail InvalidFormatError{"Vorbis coupling names an invalid channel pair"}
                }

                .magnitude.add(magnitude)
                .angle.add(angle)
            }
        }

        if reader.read(2) != 0
        {
            fail InvalidFormatError{"Vorbis mapping sets reserved bits"}
        }

        if .submaps > 1
        {
            for channel in channels
            {
                .mux[channel] = reader.read(4)
                if .mux[channel] >= .submaps
                {
                    fail InvalidFormatError{"Vorbis mapping routes a channel to a submap that does not exist"}
                }
            }
        }

        for submap in .submaps
        {
            discard reader.read(8)
            .submapFloor[submap]   = reader.read(8)
            .submapResidue[submap] = reader.read(8)
            if .submapFloor[submap] >= floors or .submapResidue[submap] >= residues
            {
                fail InvalidFormatError{"Vorbis mapping names a floor or residue that does not exist"}
            }
        }

        if reader.overran
        {
            fail InvalidFormatError{"Vorbis setup header is truncated"}
        }
    }
}

// One mode of the setup header: a block size and a mapping.
private struct Mode
{
    longBlock: bool
    mapping:   u32
}

// Decodes Vorbis packets, one run of Ogg pages or one raw packet per call.
//
// The codec keeps the lapping state of the previous block and, when it decodes page runs, the
// granule position the last run ended on, which is what lets it trim the first and last runs
// exactly as the container promised.
#[Swag.NoCopy, Swag.ReflectPublic]
// Decodes the packets of a stream one after the other. It has no part of the registry, so that a task can have one of its own.
internal struct PacketDecoder
{
    isPrecise:  bool     // The output has 32-bit floating-point samples, and 16-bit integers otherwise.
    channels:   u32
    sampleRate: u32
    blockSizes: [2] u32
    codebooks:  Array!{Codebook}
    floors:     Array!{Floor}
    residues:   Array!{Residue}
    mappings:   Array!{Mapping}
    modes:      Array!{Mode}
    modeBits:   u32

    slopes:     [2] Array!{f32}     // Window slopes for the short and the long half block.
    transforms: [2] Mdct

    spectrum:     [MaxChannels] Array!{f32}     // Residue, then the floored spectrum, of every channel.
    timeDomain:   Array!{f32}                   // One channel of transform output.
    saved:        [MaxChannels] Array!{f32}     // Right half of the previous windowed block.
    previousSize: u32                           // Zero before the first block has been decoded.

    floorPosts:   [MaxChannels] Array!{s32}      // Floor 1 post values of every channel.
    floorUsed:    [MaxChannels] Array!{bool}     // Whether each post takes part in the rendering.
    floorCurve:   [MaxChannels] Array!{f32}      // Floor 0 coefficients, with the amplitude last.
    floorCosines: Array!{f64}                    // Scratch space for one Floor 0 channel.
    floorPresent: [MaxChannels] bool             // The channel's floor was coded in the current block.
    nonzero:      [MaxChannels] bool             // The channel carries residue, coded or through coupling.
    classes:      Array!{u32}                    // Residue partition classes of the current pass.
    entries:      Array!{s32}                    // Codeword entries of one vector-sliced partition.
    output:       Array!{u8}                     // Interleaved samples of the run being decoded.

    serial: u32
    firstAudioSequence:       u32
    headerPacketsOnAudioPage: u32
}

internal struct Codec
{
    // Every registered codec starts with the registry's own header: a voice destroys one through
    // this, reading back the concrete type and the allocator the instance was made with.
    using base:    Audio.Codec
    using decoder: PacketDecoder

    packet:       Array!{u8}             // Packet being assembled across pages.
    pageWorkers:  Array!{PageWorker}     // Independent overlap state for later packet batches.
    granule:      u64
    granuleKnown: bool
}

private impl PacketDecoder
{
    mtd resetState()
    {
        for channel in MaxChannels
        {
            Slice.clear(.saved[channel].toSlice())
        }

        .previousSize = 0
    }

    // Reads the identification header and sizes the buffers it implies.
    mtd readIdentification(header: [..] const u8, prepareSamples: bool) fail
    {
        if header.count < 30 or
           header[0] != 1 or
           header[1] != 'v' or
           header[2] != 'o' or
           header[3] != 'r' or
           header[4] != 'b' or
           header[5] != 'i' or
           header[6] != 's'
        {
            fail InvalidFormatError{"Vorbis identification header is missing"}
        }

        var reader = BitReader.create(header[7 until header.count])
        if reader.read(32) != 0
        {
            fail UnsupportedFormatError{"Vorbis stream uses an unknown version"}
        }

        .channels   = reader.read(8)
        .sampleRate = reader.read(32)
        discard reader.read(32)
        discard reader.read(32)
        discard reader.read(32)
        .blockSizes[0] = 1_u32 << reader.read(4)
        .blockSizes[1] = 1_u32 << reader.read(4)
        if not reader.readFlag()
        {
            fail InvalidFormatError{"Vorbis identification header has no framing bit"}
        }

        if not .channels or .channels > MaxChannels
        {
            fail UnsupportedFormatError{"Vorbis stream needs one to eight channels"}
        }

        if not .sampleRate
        {
            fail InvalidFormatError{"Vorbis stream declares no sample rate"}
        }

        if .blockSizes[0] < MinBlockSize or
           .blockSizes[1] < .blockSizes[0] or
           .blockSizes[1] > MaxBlockSize
        {
            fail InvalidFormatError{"Vorbis stream declares invalid block sizes"}
        }

        if not prepareSamples
        {
            return
        }

        for which in 2
        {
            let half = .blockSizes[which] / 2
            .slopes[which].resize(half)
            for index in half
            {
                let inner = Math.sin((cast(f64, index) + 0.5) / cast(f64, half) * Math.ConstF64.Pi / 2.0)
                .slopes[which][index] = cast(f32, Math.sin(Math.ConstF64.Pi / 2.0 * inner * inner))
            }

            .transforms[which] = Mdct.create(.blockSizes[which])
        }

        let longHalf = .blockSizes[1] / 2
        .timeDomain.resize(.blockSizes[1])
        for channel in MaxChannels
        {
            .spectrum[channel].resize(longHalf)
            .saved[channel].resize(longHalf)
        }
    }

    // Reads the setup header: codebooks, floors, residues, mappings, and modes.
    mtd readSetup(header: [..] const u8, prepareSamples: bool) fail
    {
        if header.count < 7 or
           header[0] != 5 or
           header[1] != 'v' or
           header[2] != 'o' or
           header[3] != 'r' or
           header[4] != 'b' or
           header[5] != 'i' or
           header[6] != 's'
        {
            fail InvalidFormatError{"Vorbis setup header is missing"}
        }

        var reader = BitReader.create(header[7 until header.count])

        let bookCount = reader.read(8) + 1
        .codebooks.resize(bookCount)
        for index in bookCount
        {
            try .codebooks[index].parse(ref reader, prepareSamples)
        }

        let timeCount = reader.read(6) + 1
        for _ in timeCount
        {
            if reader.read(16) != 0
            {
                fail InvalidFormatError{"Vorbis setup header uses a reserved time transform"}
            }
        }

        let floorCount = reader.read(6) + 1
        .floors.resize(floorCount)
        for index in floorCount
        {
            try .floors[index].parse(ref reader, bookCount)
        }

        let residueCount = reader.read(6) + 1
        .residues.resize(residueCount)
        for index in residueCount
        {
            try .residues[index].parse(ref reader, .codebooks.toSlice())
        }

        let mappingCount = reader.read(6) + 1
        .mappings.resize(mappingCount)
        for index in mappingCount
        {
            try .mappings[index].parse(ref reader, .channels, floorCount, residueCount)
        }

        let modeCount = reader.read(6) + 1
        .modes.resize(modeCount)
        for index in modeCount
        {
            .modes[index].longBlock = reader.readFlag()
            if reader.read(16) != 0 or reader.read(16) != 0
            {
                fail InvalidFormatError{"Vorbis mode uses a reserved window or transform"}
            }

            .modes[index].mapping = reader.read(8)
            if .modes[index].mapping >= mappingCount
            {
                fail InvalidFormatError{"Vorbis mode names a mapping that does not exist"}
            }
        }

        .modeBits = Math.bitWidth(modeCount - 1)
        if not reader.readFlag() or reader.overran
        {
            fail InvalidFormatError{"Vorbis setup header has no framing bit"}
        }

        if prepareSamples
        {
            .prepareScratch()
        }
    }

    // Sizes the buffers of the floors and residues for a long block, once the setup header is read.
    mtd prepareScratch()
    {
        let longHalf = .blockSizes[1] / 2
        var curve, posts: u64
        for floor in .floors.count
        {
            if .floors[floor].kind == 0
            {
                curve = Math.max(curve, cast(u64, .floors[floor].order) + 1)
                for which in 2
                {
                    .floors[floor].buildBarkBands(which, .blockSizes[which] / 2)
                }
            }
            else
            {
                posts = Math.max(posts, .floors[floor].posts.count)
            }
        }

        .floorCosines.resize(curve)
        for channel in .channels
        {
            .floorCurve[channel].resize(curve)
            .floorPosts[channel].resize(posts)
            .floorUsed[channel].resize(posts)
        }

        var classes, entries: u64
        for residue in .residues.count
        {
            let wordSize = .codebooks[.residues[residue].classbook].dimensions
            classes = Math.max(classes, .residues[residue].classCount(longHalf, .channels, wordSize))
            if .residues[residue].kind == 0
            {
                entries = Math.max(entries, cast(u64, Math.min(.residues[residue].partitionSize, longHalf)))
            }
        }

        .classes.resize(classes)
        .entries.resize(entries)
    }

    // Reads the three header packets out of the pages the container recorded, or out of the
    // laced form a Matroska track carries them in.
    mtd readConfig(config: [..] const u8, prepareSamples = true) fail
    {
        var headers: [3] Array!{u8}
        if config.count >= 4 and
           config[0] == 'O' and
           config[1] == 'g' and
           config[2] == 'g' and
           config[3] == 'S'
        {
            var hasSerial = false
            var completed = 0_u32
            var offset    = 0_u64
            while offset < config.count and completed < 3
            {
                let page      = try Ogg.readPageHeader(config, offset)
                let pageBytes = page.totalBytes()
                if pageBytes > config.count - offset
                {
                    fail InvalidFormatError{"Vorbis header pages are truncated"}
                }

                let body = config[offset + page.headerBytes until offset + pageBytes]
                if not hasSerial
                {
                    if (page.flags & Ogg.FirstPage) and
                       body.count >= 7 and
                       body[0] == 1 and
                       body[1] == 'v' and
                       body[2] == 'o' and
                       body[3] == 'r' and
                       body[4] == 'b' and
                       body[5] == 'i' and
                       body[6] == 's'
                    {
                        .serial   = page.serial
                        hasSerial = true
                    }
                }

                if hasSerial and page.serial == .serial
                {
                    var at = 0_u64
                    var completedOnPage = 0_u32
                    for index in page.segments
                    {
                        let size = cast(u64, page.lacing[index])

                        // Count comment laces without copying the unused payload.
                        if completed != 1
                        {
                            headers[completed].add(body[at until at + size])
                        }

                        at += size
                        if size < 255
                        {
                            completed       += 1
                            completedOnPage += 1
                            if completed == 3
                            {
                                if index + 1 < cast(u64, page.segments)
                                {
                                    .firstAudioSequence       = page.sequence
                                    .headerPacketsOnAudioPage = completedOnPage
                                }
                                else
                                {
                                    .firstAudioSequence       = page.sequence == Swag.U32.Max ? 0 : page.sequence + 1
                                    .headerPacketsOnAudioPage = 0
                                }

                                break
                            }
                        }
                    }
                }

                offset += pageBytes
            }

            if completed < 3
            {
                fail InvalidFormatError{"Vorbis stream ends inside its header packets"}
            }

            try .readIdentification(headers[0].toSlice(), prepareSamples)
            try .readSetup(headers[2].toSlice(), prepareSamples)
        }
        else if config.count >= 3 and config[0] == 2
        {
            // Xiph lacing: a count, then every size but the last as runs of 255-bytes.
            var offset = 1_u64
            var sizes: [2] u64
            for index in 2
            {
                for
                {
                    if offset >= config.count
                    {
                        fail InvalidFormatError{"Vorbis header lacing is truncated"}
                    }

                    let byte = config[offset]
                    offset       += 1
                    sizes[index] += byte
                    if sizes[index] > config.count - offset
                    {
                        fail InvalidFormatError{"Vorbis header lacing exceeds the configuration"}
                    }

                    if byte != 255
                    {
                        break
                    }
                }
            }

            let remaining = config.count - offset
            if sizes[0] > remaining
            {
                fail InvalidFormatError{"Vorbis header lacing exceeds the configuration"}
            }

            let remainingAfterFirst = remaining - sizes[0]
            if sizes[1] > remainingAfterFirst
            {
                fail InvalidFormatError{"Vorbis header lacing exceeds the configuration"}
            }

            let firstEnd  = offset + sizes[0]
            let secondEnd = firstEnd + sizes[1]
            try .readIdentification(config[offset until firstEnd], prepareSamples)
            try .readSetup(config[secondEnd until config.count], prepareSamples)
        }
        else
        {
            fail InvalidFormatError{"Vorbis configuration is neither Ogg pages nor laced headers"}
        }
    }

    // Reads the floor of one channel and returns whether the channel carries audio in this block.
    mtd decodeFloor(floor: *Floor, reader: *BitReader, channel: u32)->bool fail
    {
        if floor.kind == 0
        {
            return try .decodeFloor0(floor, reader, channel)
        }

        return try .decodeFloor1(floor, reader, channel)
    }

    mtd decodeFloor0(floor: *Floor, reader: *BitReader, channel: u32)->bool fail
    {
        let amplitude = reader.read(floor.amplitudeBits)
        if not amplitude or reader.overran
        {
            return false
        }

        let bookNumber = reader.read(Math.bitWidth(cast(u32, floor.books.count)))
        if bookNumber >= floor.books.count
        {
            return false
        }

        let book = ref .codebooks[floor.books[bookNumber]]
        if not book.lookupType
        {
            fail InvalidFormatError{"Vorbis floor 0 names a codebook that carries no vectors"}
        }

        let curve = .floorCurve[channel].toSlice()
        var index = 0_u32
        while index < floor.order
        {
            let entry = book.decode(reader)
            if entry < 0
            {
                return false
            }

            for dimension in book.dimensions where index < floor.order
            {
                curve[index] = book.values[cast(u64, entry) * book.dimensions + dimension]
                index        += 1
            }
        }

        // Every vector is stated relative to the last value of the vector before it.
        var last = 0.0_f32
        index = 0
        while index < floor.order
        {
            for _ in book.dimensions where index < floor.order
            {
                curve[index] += last
                index        += 1
            }

            last = curve[index - 1]
        }

        let maximum = cast(f64, ((1_u32 << floor.amplitudeBits) - 1))
        curve[floor.order] = cast(f32, (cast(f64, amplitude) / maximum * cast(f64, floor.amplitudeOffset)))
        return true
    }

    mtd decodeFloor1(floor: *Floor, reader: *BitReader, channel: u32)->bool fail
    {
        if not reader.readFlag()
        {
            return false
        }

        const Ranges: [4] u32 = [256, 128, 86, 64]
        let range = Ranges[floor.multiplier - 1]
        let bits  = Math.bitWidth(range - 1)
        let count = floor.posts.count
        let posts = .floorPosts[channel].toSlice()
        let used  = .floorUsed[channel].toSlice()
        posts[0] = cast(s32, reader.read(bits))
        posts[1] = cast(s32, reader.read(bits))

        var offset = 2_u64
        for partition in floor.partitions
        {
            let cls        = floor.partitionClass[partition]
            let dimensions = floor.classDimensions[cls]
            let subBits    = floor.classSubclasses[cls]
            let subMask    = (1_u32 << subBits) - 1
            var value      = 0_u32
            if subBits
            {
                let decoded = .codebooks[floor.classMasterbook[cls]].decode(reader)
                if decoded < 0
                {
                    return false
                }

                value = cast(u32, decoded)
            }

            for dimension in dimensions
            {
                let book = floor.subclassBooks[cls, value & subMask]
                value >>= subBits
                if book >= 0
                {
                    let decoded = .codebooks[cast(u32, book)].decode(reader)
                    if decoded < 0
                    {
                        return false
                    }

                    posts[offset + dimension] = decoded
                }
                else
                {
                    posts[offset + dimension] = 0
                }
            }

            offset += dimensions
        }

        // Every later post is coded against the line through its neighbors, and a zero means it
        // sits on that line and does not bend the curve.
        used[0] = true
        used[1] = true
        for index in 2_u64 until count
        {
            let low       = floor.lowNeighbor[index]
            let high      = floor.highNeighbor[index]
            let predicted = renderPoint(cast(s32, floor.posts[low]),
                                        cast(s32, floor.posts[high]),
                                        posts[low],
                                        posts[high],
                                        cast(s32, floor.posts[index]))
            let highRoom = cast(s32, range) - predicted
            let lowRoom  = predicted
            let room     = Math.min(highRoom, lowRoom) * 2
            var value    = posts[index]
            if value
            {
                if value >= room
                {
                    value = highRoom > lowRoom ? value - lowRoom : -1 - (value - highRoom)
                }
                else if value & 1
                {
                    value = -((value + 1) >> 1)
                }
                else
                {
                    value >>= 1
                }

                posts[index] = (predicted + value) & 0x7FFF
                used[index]  = true
                used[low]    = true
                used[high]   = true
            }
            else
            {
                posts[index] = predicted
                used[index]  = false
            }
        }

        return true
    }

    // Multiplies the spectrum of a channel by the curve its floor 0 describes.
    mtd applyFloor0(floor: *Floor, which: u32, channel: u32)
    {
        let bands     = floor.barkBands[which].toSlice()
        let curve     = .floorCurve[channel].toSlice()
        let spectrum  = .spectrum[channel].toSlice()
        let order     = floor.order
        let amplitude = cast(f64, curve[order])
        let offset    = cast(f64, floor.amplitudeOffset)

        let cosines = .floorCosines.toSlice()
        for index in order
        {
            cosines[index] = Math.cos(cast(f64, curve[index]))
        }

        var line = 0_u32
        for band in bands
        {
            let cosw = band.cosine
            var p    = 1.0_f64
            var q    = 1.0_f64
            if order & 1
            {
                for index in (order - 1) / 2
                {
                    let odd  = cosines[2 * index + 1] - cosw
                    let even = cosines[2 * index] - cosw
                    p *= 4.0 * odd * odd
                    q *= 4.0 * even * even
                }

                let lastEven = cosines[order - 1] - cosw
                q *= 4.0 * lastEven * lastEven
                p *= 1.0 - cosw * cosw
                q *= 0.25
            }
            else
            {
                for index in order / 2
                {
                    let odd  = cosines[2 * index + 1] - cosw
                    let even = cosines[2 * index] - cosw
                    p *= 4.0 * odd * odd
                    q *= 4.0 * even * even
                }

                p *= (1.0 - cosw) / 2.0
                q *= (1.0 + cosw) / 2.0
            }

            let value = cast(f32, Math.exp(0.11512925 * (amplitude / Math.sqrt(p + q) - offset)))
            for coefficient in line until band.end
            {
                spectrum[coefficient] *= value
            }

            line = band.end
        }
    }

    // Multiplies the spectrum of a channel by the piecewise curve its floor 1 posts describe.
    mtd applyFloor1(floor: *Floor, channel: u32, limit: u32)
    {
        if not limit
        {
            return
        }

        let posts    = .floorPosts[channel].toSlice()
        let used     = .floorUsed[channel].toSlice()
        let spectrum = .spectrum[channel].toSlice()
        var lowX     = 0_u32
        var highX    = 0_u32
        var lowY     = Math.clamp(posts[0] * cast(s32, floor.multiplier), 0, 255)
        for index in 1_u64 until floor.sortedPosts.count
        {
            let current = floor.sortedPosts[index]
            if not used[current]
            {
                continue
            }

            highX = floor.posts[current]
            let highY = Math.clamp(posts[current] * cast(s32, floor.multiplier), 0, 255)
            renderLine(limit, lowX, highX, lowY, highY, spectrum)
            if highX >= limit
            {
                return
            }

            lowX = highX
            lowY = highY
        }

        let gain = Floor1InverseDb[cast(u32, lowY)]
        for line in highX until limit
        {
            spectrum[line] *= gain
        }
    }

    // Decodes a residue into the channels of `list`, whose nonzero flags select what is coded.
    mtd decodeResidue(residue: *Residue, reader: *BitReader, list: [..] const u32, half: u32) fail
    {
        switch residue.kind
        {
        case 0:
            try .decodeResidueKind!{0, false, false}(residue, reader, list, half)

        case 1:
            if .channels >= 3
            {
                try .decodeResidueKind!{1, false, true}(residue, reader, list, half)
            }
            else
            {
                try .decodeResidueKind!{1, false, false}(residue, reader, list, half)
            }

        default:
            if list.count == 2
            {
                try .decodeResidueKind!{2, true, false}(residue, reader, list, half)
            }
            else
            {
                try .decodeResidueKind!{2, false, false}(residue, reader, list, half)
            }
        }
    }

    mtd decodeResidueKind!{Kind: u32, Stereo: bool, Surround: bool}(residue: *Residue, reader: *BitReader, list: [..] const u32, half: u32) fail
    {
        var active: [MaxChannels] u32
        var used = 0_u32
        for channel in list
        {
            if .nonzero[channel]
            {
                active[used] = channel
                used         += 1
            }
        }

        if not used
        {
            return
        }

        let vectors = Kind == 2 ? 1_u32 : used
        #static if Kind == 2
        {
            for channel, index in list
            {
                active[index] = channel
            }
        }

        let width      = Stereo ? 2_u64 : (Kind == 2 ? cast(u64, list.count) : 1)
        let actualSize = cast(u64, half) * width
        let limitBegin = Math.min(cast(u64, residue.begin), actualSize)
        let limitEnd   = Math.min(cast(u64, residue.end), actualSize)
        if limitEnd <= limitBegin
        {
            return
        }

        let partitions      = (limitEnd - limitBegin) / residue.partitionSize
        let wordSize        = cast(u64, .codebooks[residue.classbook].dimensions)
        let words           = (partitions + wordSize - 1) / wordSize
        let partitionValues = residue.partitionValues
        let classbook       = ref .codebooks[residue.classbook]
        let classes         = .classes.toSlice()
        let classDigits     = residue.classDigits.toSlice()
        for pass in residue.stages
        {
            var partition = 0_u64
            var word      = 0_u64
            while partition < partitions
            {
                if not pass
                {
                    for vector in vectors
                    {
                        let decoded = classbook.decode(reader)
                        if decoded < 0 or cast(u64, decoded) >= partitionValues
                        {
                            return
                        }

                        let target = classes[(vector * words + word) * wordSize to]
                        if residue.classDigits.count
                        {
                            let digits = classDigits[cast(u64, decoded) * wordSize to]
                            for digit in wordSize
                            {
                                target[digit] = digits[digit]
                            }
                        }
                        else
                        {
                            var value   = cast(u64, decoded)
                            var divisor = partitionValues / residue.classifications
                            for digit in wordSize
                            {
                                target[digit] = cast(u32, value / divisor)
                                value         %= divisor
                                divisor       = Math.max(1_u64, divisor / residue.classifications)
                            }
                        }
                    }
                }

                for digit in wordSize where partition < partitions
                {
                    for vector in vectors
                    {
                        let cls  = classes[(vector * words + word) * wordSize + digit]
                        let book = residue.books[cls, pass]
                        if book >= 0
                        {
                            let offset   = limitBegin + partition * residue.partitionSize
                            let codebook = ref .codebooks[cast(u32, book)]
                            var complete: bool
                            #static if Kind == 0
                            {
                                complete = .decodeInterleaved(codebook, reader, .spectrum[active[vector]].toSlice()[offset to], residue.partitionSize)
                            }
                            else if Kind == 1
                            {
                                let target = .spectrum[active[vector]].toSlice()[offset to]
                                #static if Surround
                                {
                                    complete = .decodePackedSequential(codebook, reader, target, residue.partitionSize)
                                }
                                else
                                {
                                    complete = .decodeSequential(codebook, reader, target, residue.partitionSize)
                                }
                            }
                            else
                            {
                                if not Stereo and width == 5 and codebook.dimensions == 5
                                {
                                    complete = .decodeFiveAcrossChannels(codebook, reader, active, offset, residue.partitionSize)
                                }
                                else
                                {
                                    complete = .decodeAcrossChannels!{Stereo}(codebook, reader, active, cast(u32, list.count), offset, residue.partitionSize)
                                }
                            }

                            if not complete
                            {
                                return
                            }
                        }
                    }

                    partition += 1
                }

                word += 1
            }
        }
    }

    // Residue type 0: every vector spreads its values one dimension apart across the partition.
    mtd decodeInterleaved(book: *Codebook, reader: *BitReader, target: [..] f32, count: u32)->bool
    {
        let step    = count / book.dimensions
        let entries = .entries.toSlice()
        for index in step
        {
            let entry = book.decode(reader)
            if entry < 0
            {
                return false
            }

            entries[index] = entry
        }

        for dimension in book.dimensions
        {
            for index in step
            {
                let position = dimension * step + index
                if position < count
                {
                    target[position] += book.values[cast(u64, entries[index]) * book.dimensions + dimension]
                }
            }
        }

        return true
    }

    // The common type 1 surround lookup books store whole pairs or groups of four.
    mtd decodePackedSequential(book: *Codebook, reader: *BitReader, target: [..] f32, count: u32)->bool
    {
        if book.dimensions == 2 and (count & 1) == 0
        {
            return .decodeWholeVectors!{2}(book, reader, target, count)
        }

        if book.dimensions == 4 and (count & 3) == 0
        {
            return .decodeWholeVectors!{4}(book, reader, target, count)
        }

        return .decodeSequential(book, reader, target, count)
    }

    // Residue type 1: every vector fills the next `dimensions` values.
    mtd decodeSequential(book: *Codebook, reader: *BitReader, target: [..] f32, count: u32)->bool
    {
        var index = 0_u32
        while index < count
        {
            let entry = book.decode(reader)
            if entry < 0
            {
                return false
            }

            for dimension in book.dimensions where index < count
            {
                target[index] += book.values[cast(u64, entry) * book.dimensions + dimension]
                index         += 1
            }
        }

        return true
    }

    // An aligned partition can add one whole lookup vector at a time.
    mtd decodeWholeVectors!{Width: u32}(book: *Codebook, reader: *BitReader, target: [..] f32, count: u32)->bool
    {
        let values       = book.values.toSlice()
        let fastBoundary = reader.size < 8 ? 0 : (reader.size - 7) * 8
        var at           = 0_u64
        var cursorOffset = reader.bitPos
        var windowBits   = 0_u64
        var available    = 0_u32
        for _ in count / Width
        {
            if available < PrefixBits and cursorOffset < fastBoundary
            {
                let byteAt    = cursorOffset >> 3
                let alignment = cast(u32, cursorOffset & 7)
                windowBits = Math.readLittleEndian!{u64}(reader.data, byteAt) >> alignment
                available  = 64 - alignment
            }

            let prefixLeaf = available >= PrefixBits ? book.prefixes[windowBits & PrefixMask] : 0
            var entry: s32
            if prefixLeaf < 0
            {
                let leaf = -prefixLeaf
                let size = cast(u32, leaf & LeafMask)
                windowBits   >>= size
                available    -= size
                cursorOffset += size
                entry        = leaf >> LeafBits
            }
            else
            {
                reader.bitPos = cursorOffset
                if prefixLeaf > 0
                {
                    reader.bitPos += PrefixBits
                    entry         = book.decodeTree(reader, cast(u32, prefixLeaf), PrefixBits)
                }
                else
                {
                    entry = book.decode(reader)
                }

                if entry < 0
                {
                    return false
                }

                cursorOffset = reader.bitPos
                available    = 0
            }

            let vector = values[cast(u64, entry) * Width to]
            #static if Width == 2
            {
                target[at]     += vector[0]
                target[at + 1] += vector[1]
            }
            else
            {
                Slice.storeAt(target, at, Slice.loadAt!{Simd.F32x4}(target, at) + Slice.loadAt!{Simd.F32x4}(vector, 0))
            }

            at += Width
        }

        reader.bitPos = cursorOffset
        return true
    }

    // A five-value codeword fills one spectral bin in a five-channel submap.
    mtd decodeFiveAcrossChannels(book: *Codebook, reader: *BitReader, active: [MaxChannels] const u32, partitionOffset: u64, count: u32)->bool
    {
        let first    = .spectrum[active[0]].toSlice()
        let second   = .spectrum[active[1]].toSlice()
        let third    = .spectrum[active[2]].toSlice()
        let fourth   = .spectrum[active[3]].toSlice()
        let fifth    = .spectrum[active[4]].toSlice()
        let values   = book.values.toSlice()
        let binLimit = (partitionOffset + count) / 5
        let firstBin = partitionOffset / 5
        for bin in firstBin until binLimit
        {
            let entry = book.decode(reader)
            if entry < 0
            {
                return false
            }

            let vector = values[cast(u64, entry) * 5 to]
            first[bin]  += vector[0]
            second[bin] += vector[1]
            third[bin]  += vector[2]
            fourth[bin] += vector[3]
            fifth[bin]  += vector[4]
        }

        return true
    }

    // Residue type 2: the channels are interleaved into one vector before partitioning.
    mtd decodeAcrossChannels!{Stereo: bool}(book: *Codebook, reader: *BitReader, active: [MaxChannels] const u32, width: u32, offset: u64, count: u32)->bool
    {
        let channels = Stereo ? 2_u32 : width
        let limit    = (offset + count) / channels
        var index    = offset / channels
        let values   = book.values.toSlice()

        // A stereo codeword with an even dimension contains whole left/right pairs.
        if Stereo and (book.dimensions & 1) == 0
        {
            let left  = .spectrum[active[0]].toSlice()
            let right = .spectrum[active[1]].toSlice()
            let pairs = book.dimensions / 2
            if pairs == 1
            {
                while index < limit
                {
                    let entry = book.decodeStereo(reader)
                    if entry < 0
                    {
                        return false
                    }

                    let vector = values[cast(u64, entry) * 2 to]
                    left[index]  += vector[0]
                    right[index] += vector[1]
                    index        += 1
                }

                return true
            }

            if pairs == 2
            {
                while index + 2 <= limit
                {
                    let entry = book.decodeStereo(reader)
                    if entry < 0
                    {
                        return false
                    }

                    let vector = values[cast(u64, entry) * 4 to]
                    left[index]      += vector[0]
                    right[index]     += vector[1]
                    left[index + 1]  += vector[2]
                    right[index + 1] += vector[3]
                    index            += 2
                }
            }

            if pairs == 4
            {
                while index + 4 <= limit
                {
                    let entry = book.decodeStereo(reader)
                    if entry < 0
                    {
                        return false
                    }

                    let vector      = values[cast(u64, entry) * 8 to]
                    let first       = cast #bit(Simd.U32x4, Slice.loadAt!{Simd.F32x4}(vector, 0))
                    let second      = cast #bit(Simd.U32x4, Slice.loadAt!{Simd.F32x4}(vector, 4))
                    let leftValues  = cast #bit(Simd.F32x4, Simd.deinterleaveEven(first, second))
                    let rightValues = cast #bit(Simd.F32x4, Simd.deinterleaveOdd(first, second))
                    Slice.storeAt(left, index, Slice.loadAt!{Simd.F32x4}(left, index) + leftValues)
                    Slice.storeAt(right, index, Slice.loadAt!{Simd.F32x4}(right, index) + rightValues)
                    index += 4
                }
            }

            while index < limit
            {
                let entry = book.decodeStereo(reader)
                if entry < 0
                {
                    return false
                }

                let vector = values[cast(u64, entry) * book.dimensions to]
                let frames = Math.min(cast(u64, pairs), limit - index)
                for frame in frames
                {
                    left[index + frame]  += vector[2 * frame]
                    right[index + frame] += vector[2 * frame + 1]
                }

                index += frames
            }

            return true
        }

        var channel = 0_u32
        while index < limit
        {
            let entry = book.decode(reader)
            if entry < 0
            {
                return false
            }

            let vector = values[cast(u64, entry) * book.dimensions to]
            for dimension in book.dimensions where index < limit
            {
                .spectrum[active[channel]][index] += vector[dimension]
                channel += 1
                if channel == width
                {
                    channel = 0
                    index   += 1
                }
            }
        }

        return true
    }

    // Decodes one audio packet, appends the samples it completes to `.output`, and returns how
    // many sample frames those are.
    internal mtd decodeAudioPacket(packet: [..] const u8)->u64 fail
        where ends .output
    {
        var reader = BitReader.create(packet)
        if reader.readFlag()
        {
            fail InvalidFormatError{"Vorbis packet is not an audio packet"}
        }

        let modeIndex = reader.read(.modeBits)
        if modeIndex >= .modes.count
        {
            fail InvalidFormatError{"Vorbis packet names a mode that does not exist"}
        }

        let mode         = .modes[modeIndex]
        let which        = mode.longBlock ? 1_u32 : 0
        let n            = .blockSizes[which]
        let half         = n / 2
        var previousLong = true
        var nextLong     = true
        if mode.longBlock
        {
            previousLong = reader.readFlag()
            nextLong     = reader.readFlag()
        }

        if reader.overran
        {
            fail InvalidFormatError{"Vorbis packet is truncated"}
        }

        let mapping = ref .mappings[mode.mapping]

        for channel in .channels
        {
            Slice.clear(.spectrum[channel].toSlice()[until half])
            let floor = ref .floors[mapping.submapFloor[mapping.mux[channel]]]
            .floorPresent[channel] = try .decodeFloor(floor, ref reader, channel)
            .nonzero[channel]      = .floorPresent[channel]
        }

        for step in mapping.couplingSteps
        {
            if .nonzero[mapping.magnitude[step]] or .nonzero[mapping.angle[step]]
            {
                .nonzero[mapping.magnitude[step]] = true
                .nonzero[mapping.angle[step]]     = true
            }
        }

        // Residue cannot write beyond the coded range. Keep this upper bound
        // through coupling so floor reconstruction skips guaranteed zero bins.
        var activeBins: [MaxChannels] u32
        for submap in mapping.submaps
        {
            var list: [MaxChannels] u32
            var count = 0_u32
            for channel in .channels where mapping.mux[channel] == submap
            {
                list[count] = channel
                count       += 1
            }

            if not count
            {
                continue
            }

            let residue = ref .residues[mapping.submapResidue[submap]]
            let width   = residue.kind == 2 ? count : 1
            let bins    = Math.min(half, (residue.end + width - 1) / width)
            for channel in list[0 until count]
            {
                activeBins[channel] = bins
            }

            try .decodeResidue(residue, ref reader, list[0 until count], half)
        }

        var step = mapping.couplingSteps
        while step
        {
            step -= 1
            let magnitudeChannel = mapping.magnitude[step]
            let angleChannel     = mapping.angle[step]
            let bins             = Math.max(activeBins[magnitudeChannel], activeBins[angleChannel])
            activeBins[magnitudeChannel] = bins
            activeBins[angleChannel]     = bins
            let magnitudes = .spectrum[magnitudeChannel].toSlice()
            let angles     = .spectrum[angleChannel].toSlice()
            let zero       = Simd.splat(0_f32)

            // The signs select the reconstructed value and the channel that receives it.
            // At most three extra zero bins finish the last vector inside the block.
            var line = 0_u32
            while line < bins
            {
                let magnitude     = Slice.loadAt!{Simd.F32x4}(magnitudes, line)
                let angle         = Slice.loadAt!{Simd.F32x4}(angles, line)
                let positiveAngle = angle > zero
                let addAngle      = (magnitude > zero) ^ positiveAngle
                let combined      = Simd.select(addAngle, magnitude + angle, magnitude - angle)
                Slice.storeAt(magnitudes, line, Simd.select(positiveAngle, magnitude, combined))
                Slice.storeAt(angles, line, Simd.select(positiveAngle, combined, magnitude))
                line += 4
            }
        }

        // A channel without a floor of its own contributed to the coupling only; it plays silence.
        for channel in .channels
        {
            if not .floorPresent[channel]
            {
                Slice.clear(.spectrum[channel].toSlice()[until half])
                continue
            }

            let floor = ref .floors[mapping.submapFloor[mapping.mux[channel]]]
            if floor.kind == 0
            {
                .applyFloor0(floor, which, channel)
            }
            else
            {
                var limit = activeBins[channel]
                if .channels == 8
                {
                    // The floor's positive gain leaves a positive zero unchanged.
                    let spectrum = .spectrum[channel].toSlice()
                    while limit >= 4
                    {
                        let bits = cast #bit(Simd.U64x2, Slice.loadAt!{Simd.F32x4}(spectrum, (limit - 4)))
                        if bits[0] | bits[1]
                        {
                            break
                        }

                        limit -= 4
                    }

                    while limit and not cast #bit(u32, spectrum[limit - 1])
                    {
                        limit -= 1
                    }
                }

                .applyFloor1(floor, channel, limit)
            }
        }

        // Window the block, add it to the tail of the previous one, and keep its own tail.
        let shortHalf = .blockSizes[0] / 2
        var leftStart = 0_u32
        var leftEnd   = half
        var leftSlope = which
        if mode.longBlock and not previousLong
        {
            leftStart = n / 4 - shortHalf / 2
            leftEnd   = n / 4 + shortHalf / 2
            leftSlope = 0
        }

        var rightStart = half
        var rightEnd   = n
        var rightSlope = which
        if mode.longBlock and not nextLong
        {
            rightStart = n * 3 / 4 - shortHalf / 2
            rightEnd   = n * 3 / 4 + shortHalf / 2
            rightSlope = 0
        }

        let outputFrames = .previousSize ? cast(u64, .previousSize) / 4 + n / 4 : 0

        let written = .output.count
        #[Swag.Trusted("The loop below writes the new samples of every channel, and nothing fails before its end")]
        {
            .output.resizeUninitialized(written + outputFrames * .frameBytes())
        }

        let output    = .output.toSlice()[written to]
        let pcm       = samplesOf!{u16}(output)
        let isPrecise = .isPrecise
        let time      = .timeDomain.toSlice()
        let stereo    = .channels == 2
        let fusedLeft = stereo and .previousSize == n and leftStart == 0 and leftEnd == half
        let left      = .slopes[leftSlope].toSlice()
        let right     = .slopes[rightSlope].toSlice()
        const Reverse = cast(Simd.U32x4, [3_u32, 2, 1, 0])
        for channel in .channels
        {
            .transforms[which].inverse(.spectrum[channel].toSlice(), time)
            let saved = .saved[channel].toSlice()
            if not fusedLeft
            {
                if leftStart
                {
                    Slice.clear(time[until cast(u64, leftStart)])
                }

                var index = leftStart
                while index < leftEnd
                {
                    let samples = Slice.loadAt!{Simd.F32x4}(time, index)
                    let gain    = Slice.loadAt!{Simd.F32x4}(left, (index - leftStart))
                    Slice.storeAt(time, index, samples * gain)
                    index += 4
                }
            }

            if outputFrames
            {
                // Different block sizes leave samples to one side of the overlap. Compute
                // that span once, then add the two windows without bounds checks per sample.
                let shift        = cast(s64, n) / 4 - cast(s64, .previousSize) / 4
                let overlapStart = shift < 0 ? cast(u64, -shift) : 0
                let overlapEnd   = Math.min(cast(u64, .previousSize) / 2, outputFrames)
                if fusedLeft
                {
                    // The steady overlap covers the entire left window. Multiply and
                    // overlap in one pass while saving this channel's PCM plane.
                    let plane = .spectrum[channel].toSlice()
                    var frame = 0_u32
                    while frame < half
                    {
                        let current = Slice.loadAt!{Simd.F32x4}(time, frame) * Slice.loadAt!{Simd.F32x4}(left, frame)
                        Slice.storeAt(plane, frame, current + Slice.loadAt!{Simd.F32x4}(saved, frame))
                        frame += 4
                    }
                }
                else if stereo or isPrecise
                {
                    // The spectrum is dead after the inverse transform. Reuse it as one
                    // PCM plane until every channel is ready to interleave.
                    let plane = .spectrum[channel].toSlice()
                    if overlapStart
                    {
                        Slice.copy(plane[until overlapStart], saved[until overlapStart])
                    }

                    if overlapEnd < outputFrames
                    {
                        let tail = cast(u64, cast(s64, overlapEnd) + shift)
                        Slice.copy(plane[overlapEnd until overlapEnd + (outputFrames - overlapEnd)], time[tail until tail + (outputFrames - overlapEnd)])
                    }

                    let current = time[cast(u64, cast(s64, overlapStart) + shift) to]
                    var frame   = overlapStart
                    while frame < overlapEnd
                    {
                        let sum = Slice.loadAt!{Simd.F32x4}(saved, frame) + Slice.loadAt!{Simd.F32x4}(current, (frame - overlapStart))
                        Slice.storeAt(plane, frame, sum)
                        frame += 4
                    }
                }
                else
                {
                    // Mono goes straight to the output. Surround PCM is
                    // interleaved after every channel plane is available.
                    let packed  = .channels == 1 ? pcm : pcmPlane(.spectrum[channel].toSlice())
                    let current = time[cast(u64, cast(s64, overlapStart) + shift) to]
                    writePcmPlane(packed, saved, current, overlapStart, overlapEnd, outputFrames)
                }
            }

            // The right half is only used by the next packet. Apply its window while
            // writing it to the overlap buffer rather than modifying it in timeDomain.
            if rightStart > half
            {
                Slice.copy(saved[until cast(u64, rightStart - half)], time[half until half + cast(u64, rightStart - half)])
            }

            if rightEnd < n
            {
                Slice.clear(saved[rightEnd - half until half])
            }

            var index = rightStart
            while index < rightEnd
            {
                let samples = Slice.loadAt!{Simd.F32x4}(time, index)
                let gain    = Slice.loadAt!{Simd.F32x4}(right, (rightEnd - index - 4))
                Slice.storeAt(saved, (index - half), samples * Simd.permute(gain, Reverse))
                index += 4
            }
        }

        if isPrecise and outputFrames
        {
            for channel in .channels
            {
                let plane  = .spectrum[channel].toSlice()
                let target = samplesOf!{f32}(output)[ChannelSlots[.channels, channel] to]
                for frame in outputFrames
                {
                    target[frame * .channels] = plane[frame]
                }
            }
        }
        else if stereo and outputFrames
        {
            #[Swag.Inline]
            func toPcm32(value: Simd.F32x4)->Simd.S32x4
            {
                let scaled  = value * 32767.0_f32
                let biased  = scaled + Math.copysign(Simd.splat(0.5_f32), scaled)
                let clamped = Math.min(Math.max(biased, Simd.splat(-32768.0_f32)), Simd.splat(32767.0_f32))
                return Simd.truncateToS32(clamped)
            }

            let left  = .spectrum[0].toSlice()
            let right = .spectrum[1].toSlice()
            var frame = 0_u64
            while frame < outputFrames
            {
                let leftLow   = toPcm32(Slice.loadAt!{Simd.F32x4}(left, frame))
                let leftHigh  = toPcm32(Slice.loadAt!{Simd.F32x4}(left, frame + 4))
                let rightLow  = toPcm32(Slice.loadAt!{Simd.F32x4}(right, frame))
                let rightHigh = toPcm32(Slice.loadAt!{Simd.F32x4}(right, frame + 4))
                let leftPcm   = cast #bit(Simd.U16x8, Simd.packSigned(leftLow, leftHigh))
                let rightPcm  = cast #bit(Simd.U16x8, Simd.packSigned(rightLow, rightHigh))
                Slice.storeAt(pcm, 2 * frame, Simd.interleaveLow(leftPcm, rightPcm))
                Slice.storeAt(pcm, 2 * frame + 8, Simd.interleaveHigh(leftPcm, rightPcm))
                frame += 8
            }
        }
        else if .channels == 4 and outputFrames
        {
            .interleaveQuadPcm(pcm, outputFrames)
        }
        else if .channels == 6 and outputFrames
        {
            .interleaveSurroundPcm(pcm, outputFrames)
        }
        else if .channels == 8 and outputFrames
        {
            .interleaveEightPcm(pcm, outputFrames)
        }
        else if .channels == 3 and outputFrames
        {
            .interleaveThreePcm(pcm, outputFrames)
        }
        else if .channels == 5 and outputFrames
        {
            .interleaveFivePcm(pcm, outputFrames)
        }
        else if .channels == 7 and outputFrames
        {
            .interleaveSevenPcm(pcm, outputFrames)
        }

        .previousSize = n
        return outputFrames
    }

    // Returns the size of one interleaved sample frame of the output.
    internal mtd const frameBytes()->u64 => .channels * (.isPrecise ? #sizeof(f32) : #sizeof(s16))

    // Vorbis gives both odd layouts the center between the front pair. WAVE puts it after them.
    mtd interleaveThreePcm(output: [..] u16, frames: u64)
    {
        let left   = pcmPlane(.spectrum[0].toSlice())
        let right  = pcmPlane(.spectrum[2].toSlice())
        let center = pcmPlane(.spectrum[1].toSlice())
        var frame  = 0_u64
        while frame < frames
        {
            let a      = Slice.loadAt!{Simd.U16x8}(left, frame)
            let b      = Slice.loadAt!{Simd.U16x8}(right, frame)
            let c      = Slice.loadAt!{Simd.U16x8}(center, frame)
            let low    = Simd.interleaveLow(a, b)
            let high   = Simd.interleaveHigh(a, b)
            let middle = Simd.permute2(low, high, cast(Simd.U16x8, [6_u16, 7, 8, 9, 10, 11, 12, 13]))
            let target = output[3 * frame to]
            Slice.storeAt(target, 0, Simd.permute2(low, c, cast(Simd.U16x8, [0_u16, 1, 8, 2, 3, 9, 4, 5])))
            Slice.storeAt(target, 8, Simd.permute2(middle, c, cast(Simd.U16x8, [10_u16, 0, 1, 11, 2, 3, 12, 4])))
            Slice.storeAt(target, 16, Simd.permute2(high, c, cast(Simd.U16x8, [3_u16, 13, 4, 5, 14, 6, 7, 15])))
            frame += 8
        }
    }

    mtd interleaveFivePcm(output: [..] u16, frames: u64)
    {
        #[Swag.Inline]
        func storeFrames(target: [..] u16, first, second, last: Simd.U16x8)
        {
            // Insert the fifth channel after each of four already interleaved pairs of pairs.
            let middle = Simd.permute2(first, second, cast(Simd.U16x8, [7_u16, 8, 9, 10, 11, 12, 0, 0]))
            let tail   = Simd.permute2(second, last, cast(Simd.U16x8, [5_u16, 6, 7, 11, 0, 0, 0, 0]))
            Slice.storeAt(target, 0, Simd.permute2(first, last, cast(Simd.U16x8, [0_u16, 1, 2, 3, 8, 4, 5, 6])))
            Slice.storeAt(target, 8, Simd.permute2(middle, last, cast(Simd.U16x8, [0_u16, 9, 1, 2, 3, 4, 10, 5])))
            Slice.storeAt(target, 16, cast #bit(Simd.U64x2, tail)[0])
        }

        let first  = pcmPlane(.spectrum[0].toSlice())
        let second = pcmPlane(.spectrum[2].toSlice())
        let third  = pcmPlane(.spectrum[1].toSlice())
        let fourth = pcmPlane(.spectrum[3].toSlice())
        let fifth  = pcmPlane(.spectrum[4].toSlice())
        var frame  = 0_u64
        while frame < frames
        {
            let a      = Slice.loadAt!{Simd.U16x8}(first, frame)
            let b      = Slice.loadAt!{Simd.U16x8}(second, frame)
            let c      = Slice.loadAt!{Simd.U16x8}(third, frame)
            let d      = Slice.loadAt!{Simd.U16x8}(fourth, frame)
            let e      = Slice.loadAt!{Simd.U16x8}(fifth, frame)
            let abLow  = cast #bit(Simd.U32x4, Simd.interleaveLow(a, b))
            let cdLow  = cast #bit(Simd.U32x4, Simd.interleaveLow(c, d))
            let abHigh = cast #bit(Simd.U32x4, Simd.interleaveHigh(a, b))
            let cdHigh = cast #bit(Simd.U32x4, Simd.interleaveHigh(c, d))
            let tail   = Simd.permute(e, cast(Simd.U16x8, [4_u16, 5, 6, 7, 0, 1, 2, 3]))
            let target = output[5 * frame to]
            storeFrames(target, cast #bit(Simd.U16x8, Simd.interleaveLow(abLow, cdLow)), cast #bit(Simd.U16x8, Simd.interleaveHigh(abLow, cdLow)), e)
            storeFrames(target[20 to], cast #bit(Simd.U16x8, Simd.interleaveLow(abHigh, cdHigh)), cast #bit(Simd.U16x8, Simd.interleaveHigh(abHigh, cdHigh)), tail)
            frame += 8
        }
    }

    mtd interleaveSevenPcm(output: [..] u16, frames: u64)
    {
        #[Swag.Inline]
        func storeFrames(target: [..] u16, group: struct {first, second, third: Simd.U16x8}, last: Simd.U16x8)
        {
            // Add the seventh channel to four frames whose first six channels are interleaved.
            let second = Simd.permute2(group.first, group.second, cast(Simd.U16x8, [7_u16, 8, 9, 10, 11, 12, 13, 0]))
            let third  = Simd.permute2(group.second, group.third, cast(Simd.U16x8, [6_u16, 7, 8, 9, 10, 11, 12, 0]))
            let tail   = Simd.permute2(group.third, last, cast(Simd.U16x8, [5_u16, 6, 7, 11, 0, 0, 0, 0]))
            Slice.storeAt(target, 0, Simd.permute2(group.first, last, cast(Simd.U16x8, [0_u16, 1, 2, 3, 4, 5, 8, 6])))
            Slice.storeAt(target, 8, Simd.permute2(second, last, cast(Simd.U16x8, [0_u16, 1, 2, 3, 4, 9, 5, 6])))
            Slice.storeAt(target, 16, Simd.permute2(third, last, cast(Simd.U16x8, [0_u16, 1, 2, 3, 10, 4, 5, 6])))
            Slice.storeAt(target, 24, cast #bit(Simd.U64x2, tail)[0])
        }

        var lanes: [7] [..] u16 = [[], [], [], [], [], [], []]
        for channel in 7
        {
            lanes[ChannelSlots[7, channel]] = pcmPlane(.spectrum[channel].toSlice())
        }

        let l0    = lanes[0]
        let l1    = lanes[1]
        let l2    = lanes[2]
        let l3    = lanes[3]
        let l4    = lanes[4]
        let l5    = lanes[5]
        let l6    = lanes[6]
        var frame = 0_u64
        while frame < frames
        {
            let a      = Slice.loadAt!{Simd.U16x8}(l0, frame)
            let b      = Slice.loadAt!{Simd.U16x8}(l1, frame)
            let c      = Slice.loadAt!{Simd.U16x8}(l2, frame)
            let d      = Slice.loadAt!{Simd.U16x8}(l3, frame)
            let e      = Slice.loadAt!{Simd.U16x8}(l4, frame)
            let f      = Slice.loadAt!{Simd.U16x8}(l5, frame)
            let g      = Slice.loadAt!{Simd.U16x8}(l6, frame)
            let target = output[7 * frame to]
            let low    = packSixOfSevenFrames(Simd.interleaveLow(a, b), Simd.interleaveLow(c, d), Simd.interleaveLow(e, f))
            let high   = packSixOfSevenFrames(Simd.interleaveHigh(a, b), Simd.interleaveHigh(c, d), Simd.interleaveHigh(e, f))
            let tail   = Simd.permute(g, cast(Simd.U16x8, [4_u16, 5, 6, 7, 0, 1, 2, 3]))
            storeFrames(target, low, g)
            storeFrames(target[28 to], high, tail)
            frame += 8
        }
    }

    mtd interleaveQuadPcm(output: [..] u16, outputFrames: u64)
    {
        let l0    = pcmPlane(.spectrum[0].toSlice())
        let l1    = pcmPlane(.spectrum[1].toSlice())
        let l2    = pcmPlane(.spectrum[2].toSlice())
        let l3    = pcmPlane(.spectrum[3].toSlice())
        var frame = 0_u64
        while frame < outputFrames
        {
            let a          = Slice.loadAt!{Simd.U16x8}(l0, frame)
            let b          = Slice.loadAt!{Simd.U16x8}(l1, frame)
            let c          = Slice.loadAt!{Simd.U16x8}(l2, frame)
            let d          = Slice.loadAt!{Simd.U16x8}(l3, frame)
            let firstLow   = cast #bit(Simd.U32x4, Simd.interleaveLow(a, b))
            let secondLow  = cast #bit(Simd.U32x4, Simd.interleaveLow(c, d))
            let firstHigh  = cast #bit(Simd.U32x4, Simd.interleaveHigh(a, b))
            let secondHigh = cast #bit(Simd.U32x4, Simd.interleaveHigh(c, d))
            let target     = output[4 * frame to]
            Slice.storeAt(target, 0, cast #bit(Simd.U16x8, Simd.interleaveLow(firstLow, secondLow)))
            Slice.storeAt(target, 8, cast #bit(Simd.U16x8, Simd.interleaveHigh(firstLow, secondLow)))
            Slice.storeAt(target, 16, cast #bit(Simd.U16x8, Simd.interleaveLow(firstHigh, secondHigh)))
            Slice.storeAt(target, 24, cast #bit(Simd.U16x8, Simd.interleaveHigh(firstHigh, secondHigh)))
            frame += 8
        }
    }

    mtd interleaveSurroundPcm(output: [..] u16, outputFrames: u64)
    {
        var lanes: [6] [..] u16 = [[], [], [], [], [], []]
        for channel in 6
        {
            lanes[ChannelSlots[6, channel]] = pcmPlane(.spectrum[channel].toSlice())
        }

        let l0    = lanes[0]
        let l1    = lanes[1]
        let l2    = lanes[2]
        let l3    = lanes[3]
        let l4    = lanes[4]
        let l5    = lanes[5]
        var frame = 0_u64
        while frame < outputFrames
        {
            let a      = Slice.loadAt!{Simd.U16x8}(l0, frame)
            let b      = Slice.loadAt!{Simd.U16x8}(l1, frame)
            let c      = Slice.loadAt!{Simd.U16x8}(l2, frame)
            let d      = Slice.loadAt!{Simd.U16x8}(l3, frame)
            let e      = Slice.loadAt!{Simd.U16x8}(l4, frame)
            let f      = Slice.loadAt!{Simd.U16x8}(l5, frame)
            let target = output[6 * frame to]
            storeFourSurroundFrames(target, Simd.interleaveLow(a, b), Simd.interleaveLow(c, d), Simd.interleaveLow(e, f))
            storeFourSurroundFrames(target[24 to], Simd.interleaveHigh(a, b), Simd.interleaveHigh(c, d), Simd.interleaveHigh(e, f))
            frame += 8
        }
    }

    mtd interleaveEightPcm(output: [..] u16, outputFrames: u64)
    {
        var lanes: [8] [..] u16 = [[], [], [], [], [], [], [], []]
        for channel in 8
        {
            lanes[ChannelSlots[8, channel]] = pcmPlane(.spectrum[channel].toSlice())
        }

        let l0    = lanes[0]
        let l1    = lanes[1]
        let l2    = lanes[2]
        let l3    = lanes[3]
        let l4    = lanes[4]
        let l5    = lanes[5]
        let l6    = lanes[6]
        let l7    = lanes[7]
        var frame = 0_u64
        while frame < outputFrames
        {
            let a      = Slice.loadAt!{Simd.U16x8}(l0, frame)
            let b      = Slice.loadAt!{Simd.U16x8}(l1, frame)
            let c      = Slice.loadAt!{Simd.U16x8}(l2, frame)
            let d      = Slice.loadAt!{Simd.U16x8}(l3, frame)
            let e      = Slice.loadAt!{Simd.U16x8}(l4, frame)
            let f      = Slice.loadAt!{Simd.U16x8}(l5, frame)
            let g      = Slice.loadAt!{Simd.U16x8}(l6, frame)
            let h      = Slice.loadAt!{Simd.U16x8}(l7, frame)
            let target = output[8 * frame to]
            storeFourEightChannelFrames(target, Simd.interleaveLow(a, b), Simd.interleaveLow(c, d), Simd.interleaveLow(e, f), Simd.interleaveLow(g, h))
            storeFourEightChannelFrames(target[32 to],
                                        Simd.interleaveHigh(a, b),
                                        Simd.interleaveHigh(c, d),
                                        Simd.interleaveHigh(e, f),
                                        Simd.interleaveHigh(g, h))
            frame += 8
        }
    }
}

private impl Codec
{
    mtd createPageWorkers(config: [..] const u8) fail
    {
        .pageWorkers.resize(Math.min(PageWorkerCount, cast(u64, Swag.workerCount())))
        for ref worker in .pageWorkers
        {
            worker.decoder.isPrecise = .decoder.isPrecise
            try worker.decoder.readConfig(config)
        }
    }

    mtd resetStream()
    {
        .decoder.resetState()
        .granuleKnown = false
        .packet.clear()
    }

    mtd decodePage!{Collect: bool}(body: [..] const u8, page: *const Ogg.PageHeader, headersToSkip: u32)->u64 fail
    {
        const Capacity = Collect ? Ogg.MaxSegments : 1
        var packets: [Capacity] PagePacketSpan
        var produced    = 0_u64
        var count       = 0_u32
        var at          = 0_u64
        var packetStart = 0_u64
        var skip        = headersToSkip
        for segment in page.segments
        {
            let size = page.lacing[segment]
            at += size
            if size == 255
            {
                continue
            }

            // Borrow complete packets and join only those that span pages.
            let payload = body[packetStart until at]
            if skip
            {
                skip -= 1
            }
            else if .packet.count
            {
                .packet.add(payload)
                produced += try .decodeAudioPacket(.packet.toSlice())
            }
            else if payload.count
            {
                #static if Collect
                {
                    packets[count] = {cast(u32, packetStart), cast(u32, at)}
                    count += 1
                }
                else
                {
                    produced += try .decodeAudioPacket(payload)
                }
            }

            .packet.clear()
            packetStart = at
        }

        if packetStart < at
        {
            .packet.add(body[packetStart until at])
        }

        #static if Collect
        {
            // The workers leave their place while the tasks have them.
            var workers = #move .pageWorkers
            defer .pageWorkers = #move workers
            produced += try decodeCompletePackets(ref .decoder, workers.toSlice(), body, packets[0 until count])
        }

        return produced
    }

    // Decodes every packet of one run of pages and returns the frames the run completes, after the
    // trimming its granule positions ask for.
    mtd decodeRun(run: [..] const u8)->u64 fail
    {
        var produced      = 0_u64
        var lastGranule   = Ogg.NoGranule
        var firstSequence = Swag.U32.Max
        var endsStream    = false
        var offset        = 0_u64
        .packet.clear()
        while offset < run.count
        {
            let page      = try Ogg.readPageHeader(run, offset)
            let pageBytes = page.totalBytes()
            if pageBytes > run.count - offset
            {
                fail InvalidFormatError{"Ogg page run is truncated"}
            }

            if page.serial == .serial
            {
                if firstSequence == Swag.U32.Max
                {
                    firstSequence = page.sequence
                }

                endsStream = endsStream or (page.flags & Ogg.LastPage) != 0
                if page.granule != Ogg.NoGranule
                {
                    lastGranule = page.granule
                }

                let body = run[offset + page.headerBytes until offset + pageBytes]
                let headersToSkip = page.sequence == .firstAudioSequence ? .headerPacketsOnAudioPage : 0_u32
                if .pageWorkers.count and page.segments >= 32
                {
                    produced += try .decodePage!{true}(body, ref page, headersToSkip)
                }
                else
                {
                    produced += try .decodePage!{false}(body, ref page, headersToSkip)
                }
            }

            offset += pageBytes
        }

        if lastGranule == Ogg.NoGranule
        {
            return produced
        }

        // The first run plays at most up to its granule position, which may also count sound that
        // came before the file, and the later ones start where the previous one ended. A run
        // decoded fresh after a seek knows neither, and keeps what it produced.
        var expected = produced
        var known    = false
        if firstSequence == .firstAudioSequence
        {
            expected = Math.min(lastGranule, produced)
            known    = true
        }
        else if .granuleKnown
        {
            if lastGranule < .granule
            {
                fail InvalidFormatError{"Ogg granule position runs backwards"}
            }

            expected = lastGranule - .granule
            known    = true
        }

        if known and produced > expected
        {
            let excess = produced - expected
            if firstSequence == .firstAudioSequence and not endsStream
            {
                // A non-final first page whose granule position falls short of its decoded
                // samples asks for the start of the stream to be cut, which is how an encoder
                // states a negative offset. When this run also ends the stream, the final granule
                // trims packet padding at the end instead.
                let samples = .output.toSlice()
                Slice.copyOverlapping(samples[until expected * .frameBytes()], samples[excess * .frameBytes() until produced * .frameBytes()])
            }

            .output.resize(expected * .frameBytes())
            produced = expected
        }
        else if known and produced < expected
        {
            .output.resize(expected * .frameBytes())
            Slice.clear(.output.toSlice()[produced * .frameBytes() to])

            produced = expected
        }

        .granule      = lastGranule
        .granuleKnown = true
        return produced
    }
}

// Advances `y` along the line from `(x0, y0)` to `(x1, y1)` and returns its value at `x`.
private func renderPoint(x0, x1, y0, y1, x: s32)->s32
{
    let dy  = y1 - y0
    let adx = x1 - x0
    let ady = Math.abs(dy)
    let off = (ady * (x - x0)) / adx
    return dy < 0 ? y0 - off : y0 + off
}

// Round x * 32767 by splitting the exact power-of-two product x * 32768
// into its integer and fractional parts. Comparisons on the fraction
// apply the adjustment from subtracting x and adding the rounding bias.
#[Swag.Inline]
private func pcmExactLanes(value: Simd.F32x4)->Simd.S32x4
{
    // A magnitude larger than 1.5 saturates at PCM16 narrowing.
    // Clamping here bounds the correction to a single integer on either side.
    let magnitude = Math.min(Simd.splat(1.5_f32), Math.abs(value))
    let scaled    = magnitude * 32768.0_f32
    let whole     = Math.floor(scaled)
    let fraction  = scaled - whole
    let half      = Simd.splat(0.5_f32)
    let one       = Simd.splat(1_u32)
    let up        = cast #bit(Simd.S32x4, ((fraction - half) >= magnitude) & one)
    let down      = cast #bit(Simd.S32x4, (fraction < (magnitude - half)) & one)
    let level     = Simd.truncateToS32(whole) + up - down
    return Simd.select(value < Simd.splat(0_f32), -level, level)
}

#[Swag.Inline]
private func pcmExactEight(first, second: Simd.F32x4)->Simd.U16x8
    => cast #bit(Simd.U16x8, Simd.packSigned(pcmExactLanes(first), pcmExactLanes(second)))

// Returns the samples in PCM16 that take the place of the spectrum of a channel.
#[Swag.Inline]
private func pcmPlane(spectrum: [..] f32)->[..] u16
    where result from spectrum => samplesOf!{u16}(Slice.asMutableBytes(spectrum))

// All three overlap spans are multiples of eight frames.
#[Swag.Inline]
private func writePcmSpan!{Add: bool}(output: [..] u16, source: [..] const f32, frames: u64, other: [..] const f32 = [])
{
    #static if not Add
    {
        discard other
    }

    var frame = 0_u64
    while frame < frames
    {
        var first  = Slice.loadAt!{Simd.F32x4}(source, frame)
        var second = Slice.loadAt!{Simd.F32x4}(source, frame + 4)
        #static if Add
        {
            let overlap = other
            first  += Slice.loadAt!{Simd.F32x4}(overlap, frame)
            second += Slice.loadAt!{Simd.F32x4}(overlap, frame + 4)
        }

        Slice.storeAt(output, frame, pcmExactEight(first, second))
        frame += 8
    }
}

private func writePcmPlane(output: [..] u16, saved, current: [..] const f32, overlapStart, overlapEnd, frames: u64)
{
    writePcmSpan!{false}(output, saved, overlapStart)
    writePcmSpan!{true}(output[overlapStart to], saved[overlapStart to], overlapEnd - overlapStart, current)
    writePcmSpan!{false}(output[overlapEnd to], current[overlapEnd - overlapStart to], frames - overlapEnd)
}

// Packs the first six channels of four seven-channel frames.
#[Swag.Inline]
private func packSixOfSevenFrames(a, b, c: Simd.U16x8)->struct {first, second, third: Simd.U16x8}
{
    let x      = cast #bit(Simd.U32x4, a)
    let y      = cast #bit(Simd.U32x4, b)
    let z      = cast #bit(Simd.U32x4, c)
    let first  = Simd.permute2(x, y, cast(Simd.U32x4, [0_u32, 4, 1, 1]))
    let middle = Simd.permute2(y, x, cast(Simd.U32x4, [1_u32, 1, 6, 2]))
    let last   = Simd.permute2(x, y, cast(Simd.U32x4, [3_u32, 3, 7, 3]))
    return {cast #bit(Simd.U16x8, Simd.permute2(first, z, cast(Simd.U32x4, [0_u32, 1, 4, 3]))),
            cast #bit(Simd.U16x8, Simd.permute2(middle, z, cast(Simd.U32x4, [0_u32, 5, 2, 3]))),
            cast #bit(Simd.U16x8, Simd.permute2(last, z, cast(Simd.U32x4, [6_u32, 1, 2, 7])))}
}

// Interleaves four six-channel frames. Each lane holds one adjacent channel pair.
#[Swag.Inline]
private func storeFourSurroundFrames(output: [..] u16, a, b, c: Simd.U16x8)
{
    let x      = cast #bit(Simd.U32x4, a)
    let y      = cast #bit(Simd.U32x4, b)
    let z      = cast #bit(Simd.U32x4, c)
    let first  = Simd.permute2(x, y, cast(Simd.U32x4, [0_u32, 4, 1, 1]))
    let middle = Simd.permute2(y, x, cast(Simd.U32x4, [1_u32, 1, 6, 2]))
    let last   = Simd.permute2(x, y, cast(Simd.U32x4, [3_u32, 3, 7, 3]))
    Slice.storeAt(output, 0, cast #bit(Simd.U16x8, Simd.permute2(first, z, cast(Simd.U32x4, [0_u32, 1, 4, 3]))))
    Slice.storeAt(output, 8, cast #bit(Simd.U16x8, Simd.permute2(middle, z, cast(Simd.U32x4, [0_u32, 5, 2, 3]))))
    Slice.storeAt(output, 16, cast #bit(Simd.U16x8, Simd.permute2(last, z, cast(Simd.U32x4, [6_u32, 1, 2, 7]))))
}

// Join pairs into four-channel halves, then join two halves into each frame.
#[Swag.Inline]
private func storeFourEightChannelFrames(output: [..] u16, a, b, c, d: Simd.U16x8)
{
    let pa         = cast #bit(Simd.U32x4, a)
    let pb         = cast #bit(Simd.U32x4, b)
    let pc         = cast #bit(Simd.U32x4, c)
    let pd         = cast #bit(Simd.U32x4, d)
    let firstLow   = cast #bit(Simd.U64x2, Simd.interleaveLow(pa, pb))
    let secondLow  = cast #bit(Simd.U64x2, Simd.interleaveLow(pc, pd))
    let firstHigh  = cast #bit(Simd.U64x2, Simd.interleaveHigh(pa, pb))
    let secondHigh = cast #bit(Simd.U64x2, Simd.interleaveHigh(pc, pd))
    Slice.storeAt(output, 0, cast #bit(Simd.U16x8, Simd.interleaveLow(firstLow, secondLow)))
    Slice.storeAt(output, 8, cast #bit(Simd.U16x8, Simd.interleaveHigh(firstLow, secondLow)))
    Slice.storeAt(output, 16, cast #bit(Simd.U16x8, Simd.interleaveLow(firstHigh, secondHigh)))
    Slice.storeAt(output, 24, cast #bit(Simd.U16x8, Simd.interleaveHigh(firstHigh, secondHigh)))
}

private func buildFloorReciprocals()->[256] u64
{
    var result: [256] u64
    for span in 1_u64 until result.count
    {
        result[span] = ((1_u64 << 56) + span - 1) / span
    }

    return result
}

private const FloorReciprocals = #run buildFloorReciprocals()

// Multiplies `target` by the line from `(x0, y0)` to `(x1, y1)`, stepping through the amplitude
// table exactly as the specification's integer walk does. Both endpoints are clamped to valid
// table indices before the interpolation, so every intermediate value is in range.
private func renderLine(limit: u32, x0, x1: u32, y0, y1: s32, target: [..] f32)
{
    let end = Math.min(limit, x1)
    if end <= x0
    {
        return
    }

    if y0 == y1
    {
        let gain  = Floor1InverseDb[cast(u32, y0)]
        let gain4 = Simd.splat(gain)
        var line  = x0
        while line + 4 <= end
        {
            Slice.storeAt(target, line, Slice.loadAt!{Simd.F32x4}(target, line) * gain4)
            line += 4
        }

        for tail in line until end
        {
            target[tail] *= gain
        }

        return
    }

    let span  = x1 - x0
    let dy    = y1 - y0
    let delta = cast(u64, Math.abs(dy))
    let sign  = dy < 0 ? -1 : 1
    if span < FloorReciprocals.count
    {
        // For spans up to 255 bins, accumulated Q16 rounding stays below 1/span,
        // preserving the exact table index even at the last rendered bin.
        let slope = ((delta * FloorReciprocals[span]) >> 40) + 1
        renderFloorSlope!{16}(x0, end, y0, sign, slope, target)
    }
    else
    {
        // Wider spans need Q32 to keep the same error bound.
        let slope = ((delta << 32) + span - 1) / span
        renderFloorSlope!{32}(x0, end, y0, sign, slope, target)
    }
}

// The bits of the amplitudes, which a gather reads.
private const Floor1InverseBits: [Floor1InverseDb.count] u32 = #run
{
    var bits: [Floor1InverseDb.count] u32
    for value, index in Floor1InverseDb
    {
        bits[index] = cast #bit(u32, value)
    }

    return bits
}

#[Swag.Inline]
private func renderFloorSlope!{FractionBits: u32}(x0, end: u32, y0, sign: s32, slope: u64, target: [..] f32)
{
    var x = x0
    if end - x >= 4
    {
        let base      = Simd.splat(y0)
        let direction = Simd.splat(sign)
        let step      = Simd.splat(cast(u32, slope & 0xFFFFFFFF))
        var offsets   = cast(Simd.U32x4, [0_u32, 1, 2, 3])
        while x + 4 <= end
        {
            var distance: Simd.U32x4
            #static if FractionBits == 16
            {
                // The product fits in 32 bits for a short span and a delta of at most 255.
                distance = (offsets * step) >> 16
            }
            else
            {
                let whole = Simd.splat(cast(u32, slope >> 32))
                distance = whole * offsets + Simd.mulHigh(offsets, step)
            }

            let indices = cast #bit(Simd.U32x4, base + cast #bit(Simd.S32x4, distance) * direction)
            let gain    = cast #bit(Simd.F32x4, Slice.gather(Floor1InverseBits, indices))
            Slice.storeAt(target, x, Slice.loadAt!{Simd.F32x4}(target, x) * gain)
            offsets += Simd.splat(4_u32)
            x       += 4
        }
    }

    for line in x until end
    {
        let distance = cast(s32, (cast(u64, line - x0) * slope) >> FractionBits)
        target[line] *= Floor1InverseDb[cast(u32, y0 + sign * distance)]
    }
}

// Measures packet durations for a container: the block size of each packet, read from its mode,
// against the block size of the packet before it.
internal struct DurationProbe
{
    codec:    PacketDecoder
    previous: u32     // Block size of the previous packet, zero before the first one.
}

internal impl DurationProbe
{
    mtd initialize(config: [..] const u8) fail
        where ends .codec
    {
        try .codec.readConfig(config, prepareSamples: false)
    }

    // Returns the frames `packet` completes: a quarter of its block size and a quarter of the
    // previous one, which is what their windows overlap to; the first packet completes none.
    mtd frames(packet: [..] const u8)->u32 fail
    {
        var reader = BitReader.create(packet)
        if reader.readFlag()
        {
            fail InvalidFormatError{"Vorbis packet is not an audio packet"}
        }

        let modeIndex = reader.read(.codec.modeBits)
        if reader.overran
        {
            fail InvalidFormatError{"Vorbis audio packet is truncated"}
        }

        if modeIndex >= .codec.modes.count
        {
            fail InvalidFormatError{"Vorbis packet names a mode that does not exist"}
        }

        let size   = .codec.blockSizes[.codec.modes[modeIndex].longBlock ? 1 : 0]
        let result = .previous ? (.previous + size) / 4 : 0
        .previous = size
        return result
    }
}

// Offline Ogg reads can decode two independent batches from a single page.
internal func enablePageBatches(decoder: IPacketCodec, config: [..] const u8) fail
    where ends decoder
{
    if not (decoder is Codec) or
       config.count < 4 or
       config[0] != 'O' or
       config[1] != 'g' or
       config[2] != 'g' or
       config[3] != 'S'
    {
        return
    }

    let codec = try cast(*Codec, decoder)
    if codec.pageWorkers.count
    {
        return
    }

    try codec.createPageWorkers(config)
}

impl IPacketCodec for Codec
{
    mtd impl canDecode(encoding: SoundFileEncoding)->bool => encoding == .Vorbis

    mtd impl initialize(config: [..] const u8, sampleRateHz, channels: u32) fail
        where ends .codebooks
        where ends .packet
        where ends me
    {
        .decoder.isPrecise = .base.writesFloat32()
        try .readConfig(config)
        if .sampleRate != sampleRateHz or .channels != channels
        {
            fail InvalidFormatError{"Vorbis stream shape differs from its container track"}
        }

        .resetStream()
        .pageWorkers.clear()
    }

    mtd impl reset()
        where ends me => .resetStream()

    mtd impl decodePacket(destination: [..] u8, packet: [..] const u8)->u64 fail
        where ends .output
        where ends .packet
        where ends me
    {
        .output.clear()
        var frames: u64
        if packet.count >= 4 and
           packet[0] == 'O' and
           packet[1] == 'g' and
           packet[2] == 'g' and
           packet[3] == 'S'
        {
            frames = try .decodeRun(packet)
        }
        else
        {
            frames = try .decodeAudioPacket(packet)
        }

        // A container's index is the authority on what a packet contributes: a trailing
        // padding it declares, or a rounding of its own clock, shortens what the packet decodes to.
        let produced = Math.min(frames * .frameBytes(), destination.count)
        if produced
        {
            Slice.copy(destination[until produced], .output.toSlice()[until produced])
        }

        return produced
    }
}

internal func packetCodec()->PacketCodecDesc => describePacketCodec!{Codec}(hasPageBatches: true, canWriteFloat32: true)
