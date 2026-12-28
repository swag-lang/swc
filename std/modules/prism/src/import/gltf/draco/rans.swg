//! Format: Draco entropy coding, version 2.2.
//! Supported: The rANS symbol and bit decoders, and the tagged and raw symbol blocks built on them.
//! Role: This file decodes the entropy-coded integers of connectivity, attributes and predictions.
//
// @LICENCE: Apache-2.0
// @ORIGIN: Draco entropy decoders, https://github.com/google/draco
// @NOTICE: /THIRDPARTY.md#draco

#global namespace Draco
#global #[Swag.Safety(.Overflow, false)]

using Core, Core.Errors

// A rANS stream is read backwards from its end, whose top two bits tell how many bytes hold the
// initial state. Returns the state, or fails when the header is malformed.
func ransInitialState(data: [..] const u8, size: u64, maxHeaderBytes: u32, base: u32, offset: *u64)->u32 fail
{
    if size < 1
    {
        fail InvalidFormatError{"Draco entropy block is empty"}
    }

    let headerBytes = cast(u32, data[size - 1] >> 6) + 1
    if headerBytes > maxHeaderBytes or cast(u64, headerBytes) > size
    {
        fail InvalidFormatError{"Draco entropy block has an invalid header"}
    }

    let start = size - headerBytes
    var state: u32
    for index in headerBytes
    {
        state |= cast(u32, data[start + index]) << (index * 8)
    }

    // The two length bits are not part of the state.
    state &= (1_u32 << (headerBytes * 8 - 2)) - 1
    state += base
    if cast(u64, state) >= cast(u64, base) * 256
    {
        fail InvalidFormatError{"Draco entropy block has an invalid initial state"}
    }

    deref offset = start
    return state
}

// Decodes symbols whose probabilities a table at the head of the block gives.
struct RansSymbolDecoder
{
    precisionBits: u32
    base:          u32
    symbolCount:   u32
    probabilities: Array!{u32}
    cumulative:    Array!{u32}
    lookup:        Array!{u32}
    data:          [..] const u8 = []
    offset:        u64
    state:         u32
}

impl RansSymbolDecoder
{
    // Reads the probability table of an alphabet of `symbolBits`-bit symbols.
    mtd create(reader: *Reader, symbolBits: u32) fail
        where ends .cumulative
        where ends .lookup
        where ends .probabilities
    {
        .precisionBits = Math.clamp((3 * symbolBits) / 2, 12, 20)
        .base          = (1_u32 << .precisionBits) * 4
        .symbolCount   = try reader.readVarint32()
        if cast(u64, .symbolCount / 64) > reader.remaining()
        {
            fail InvalidFormatError{"Draco symbol table is larger than its stream"}
        }

        .probabilities.resize(cast(u64, .symbolCount))
        if not .symbolCount
        {
            return
        }

        var index = 0_u32
        while index < .symbolCount
        {
            let data  = try reader.readU8()
            let token = data & 3
            if token == 3
            {
                // A run of zero probabilities: the resized table already holds them.
                let run = cast(u32, data >> 2)
                if index + run >= .symbolCount
                {
                    fail InvalidFormatError{"Draco symbol table has a run past its end"}
                }

                index += run + 1
                continue
            }

            var probability = cast(u32, data >> 2)
            for extra in token
            {
                probability |= cast(u32, try reader.readU8()) << (8 * (cast(u32, extra) + 1) - 2)
            }

            .probabilities[index] = probability
            index += 1
        }

        // Every slot of the lookup is written below before the sum is checked against the precision.
        let precision     = 1_u32 << .precisionBits
        let probabilities = .probabilities.storage()
        .cumulative.resize(cast(u64, .symbolCount))
        let cumulative = .cumulative.storage()
        .lookup.clear()
        let lookup = .lookup.emplaceAddress(precision)
        var total  = 0_u32
        for symbol in .symbolCount
        {
            let probability = probabilities[symbol]
            cumulative[symbol] = total
            if probability > precision - total
            {
                fail InvalidFormatError{"Draco symbol probabilities exceed their precision"}
            }

            // Four slots per store while the run lasts, then one by one.
            let end  = total + probability
            var slot = total
            if probability >= 4
            {
                let symbols = Math.Simd.splat(symbol)
                while slot + 4 <= end
                {
                    Math.Simd.store(lookup + slot, symbols)
                    slot += 4
                }
            }

            while slot < end
            {
                lookup[slot] = symbol
                slot         += 1
            }

            total = end
        }

        if total != precision
        {
            fail InvalidFormatError{"Draco symbol probabilities do not sum to their precision"}
        }
    }

    // Reads the size of the coded bytes, skips them in `reader` and reads their initial state.
    mtd start(reader: *Reader) fail
        where .data keeps reader
    {
        let size = try reader.readVarint64()
        if size > reader.remaining()
        {
            fail InvalidFormatError{"Draco symbol block is larger than its stream"}
        }

        .data = reader.source[reader.position until reader.position + size]
        try reader.skip(size)
        .state = try ransInitialState(.data, size, 4, .base, ref .offset)
    }

    // Decodes one symbol per value of `values`.
    mtd decodeAll(values: [..] u32)
    {
        let lookup        = .lookup.storage()
        let probabilities = .probabilities.storage()
        let cumulative    = .cumulative.storage()
        let data          = .data.buffer
        let base          = .base
        let precisionBits = .precisionBits
        let mask          = (1_u32 << precisionBits) - 1
        var state         = .state
        var offset        = .offset
        for index in values.count
        {
            while state < base and offset > 0
            {
                offset -= 1
                state  = state * 256 + data[offset]
            }

            let remainder = state & mask
            let symbol    = lookup[remainder]
            state         = (state >> precisionBits) * probabilities[symbol] + remainder - cumulative[symbol]
            values[index] = symbol
        }

        .state  = state
        .offset = offset
    }

    #[Swag.Inline]
    mtd decode()->u32
    {
        while .state < .base and .offset > 0
        {
            .offset -= 1
            .state  = .state * 256 + .data[.offset]
        }

        let quotient  = .state >> .precisionBits
        let remainder = .state & ((1_u32 << .precisionBits) - 1)
        let symbol    = .lookup[remainder]
        .state = quotient * .probabilities[symbol] + remainder - .cumulative[symbol]
        return symbol
    }
}

// Decodes bits whose probability of being zero is one byte at the head of the block.
struct RansBitDecoder
{
    data:     [..] const u8 = []
    offset:   u64
    state:    u32
    probZero: u8
}

impl RansBitDecoder
{
    mtd start(reader: *Reader) fail
        where .data keeps reader
    {
        .probZero = try reader.readU8()
        let size = cast(u64, try reader.readVarint32())
        if size > reader.remaining()
        {
            fail InvalidFormatError{"Draco bit block is larger than its stream"}
        }

        .data  = reader.source[reader.position until reader.position + size]
        .state = try ransInitialState(.data, size, 3, 4096, ref .offset)
        try reader.skip(size)
    }

    #[Swag.Inline]
    mtd decodeBit()->bool
    {
        // A zero probability wraps to 256 - 0 = 0 in a byte, as the reference decoder does.
        let probOne = cast(u32, cast #wrap (u8, 256 - cast(u32, .probZero)))
        if .state < 4096 and .offset > 0
        {
            .offset -= 1
            .state  = .state * 256 + .data[.offset]
        }

        let state     = .state
        let quotient  = state >> 8
        let remainder = state & 255
        let product   = quotient * probOne
        let isOne     = remainder < probOne
        .state = isOne ? product + remainder : state - product - probOne
        return isOne
    }

    // Decodes one bit per element of `bits`, as [[Prism.Draco.RansBitDecoder.decodeBit]] does.
    mtd decodeInto(bits: [..] bool)
    {
        let probOne = cast(u32, cast #wrap (u8, 256 - cast(u32, .probZero)))
        let data    = .data.buffer
        var state   = .state
        var offset  = .offset
        for index in bits.count
        {
            if state < 4096 and offset > 0
            {
                offset -= 1
                state  = state * 256 + data[offset]
            }

            let quotient  = state >> 8
            let remainder = state & 255
            let product   = quotient * probOne
            let isOne     = remainder < probOne
            state       = isOne ? product + remainder : state - product - probOne
            bits[index] = isOne
        }

        .state  = state
        .offset = offset
    }
}

// Decodes `values.count` integers of a symbol block, `componentCount` values per entry.
//
// A tagged block codes the bit length of each entry and stores its values as raw bits after the
// coded bytes; a raw block codes every value as one symbol.
func decodeSymbols(reader: *Reader, values: [..] u32, componentCount: u32) fail
{
    if not values.count
    {
        return
    }

    let scheme = try reader.readU8()
    switch scheme
    {
    case 0:
        var tags: RansSymbolDecoder
        try tags.create(reader, 5)
        try tags.start(reader)
        if not tags.symbolCount
        {
            fail InvalidFormatError{"Draco tagged symbols have an empty table"}
        }

        // The tags and the raw bits are separate streams: the tags decode first, one per entry.
        var lengths: Array!{u32}
        lengths.resize((values.count + componentCount - 1) / componentCount)
        tags.decodeAll(lengths.toSlice())
        var bits = reader.startBits()
        var at   = 0_u64
        for length in lengths
        {
            for _ in componentCount
            {
                let value = try bits.readBits(length)
                if at < values.count
                {
                    values[at] = value
                }

                at += 1
            }
        }

        reader.endBits(bits)

    case 1:
        let symbolBits = cast(u32, try reader.readU8())
        if symbolBits < 1 or symbolBits > 18
        {
            fail InvalidFormatError{"Draco raw symbols have an invalid bit length"}
        }

        var symbols: RansSymbolDecoder
        try symbols.create(reader, symbolBits)
        if not symbols.symbolCount
        {
            fail InvalidFormatError{"Draco raw symbols have an empty table"}
        }

        try symbols.start(reader)
        symbols.decodeAll(values)

    default:
        fail InvalidFormatError{"Draco symbol block has an unknown coding"}
    }
}
