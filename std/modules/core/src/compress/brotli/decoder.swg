#global #[Swag.StrictSafety]

//! Role: Decodes Brotli streams (RFC 7932).
#global namespace Compress.Brotli
#global private

using Core.Errors, Core.Math, Swag

const MaxCodeBits   = 15_u32
const DirectBits    = 9_u32     // Longer codes are decoded bit by bit.
const LongCode      = 0xFFFF_u16
const LiteralCodes  = 256_u32
const CommandCodes  = 704_u32
const CountCodes    = 26_u32
const MaxBlockKinds = 256_u32

const InsertBases: [24] u16 = [0, 1, 2, 3, 4, 5, 6, 8, 10, 14, 18, 26, 34, 50, 66, 98, 130, 194, 322, 578, 1090, 2114, 6210, 22594]
const InsertExtra: [24] u8  = [0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 7, 8, 9, 10, 12, 14, 24]
const CopyBases:   [24] u16 = [2, 3, 4, 5, 6, 7, 8, 9, 10, 12, 14, 18, 22, 30, 38, 54, 70, 102, 134, 198, 326, 582, 1094, 2118]
const CopyExtra:   [24] u8  = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 7, 8, 9, 10, 24]
const CountBases:  [26] u16 = [1, 5, 9, 13, 17, 25, 33, 41, 49, 65, 81, 97, 113, 145, 177, 209, 241, 305, 369, 497, 753, 1265,
                               2289, 4337, 8433, 16625]
const CountExtra: [26] u8 = [2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 6, 6, 7, 8, 9, 10, 11, 12, 13, 24]

// First insert and copy length codes of each group of 64 command symbols.
const InsertGroups: [11] u8 = [0, 0, 0, 0, 8, 8, 0, 16, 8, 16, 16]
const CopyGroups:   [11] u8 = [0, 8, 0, 8, 0, 8, 16, 0, 16, 8, 16]

// The short distance codes name one of the last distances and a difference.
const RecentSlots:  [16] u8 = [0, 1, 2, 3, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1]
const RecentDeltas: [16] s8 = [0, 0, 0, 0, -1, 1, -2, 2, -3, 3, -1, 1, -2, 2, -3, 3]

// Contexts that a byte of text gives to the next one. The second table has the letters and digits apart.
const TextContexts: [128] u8 = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 4, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    8, 12, 16, 12, 12, 20, 12, 16, 24, 28, 12, 12, 32, 12, 36, 12, 44, 44, 44, 44, 44, 44, 44, 44, 44, 44, 32, 32, 24, 40, 28, 12,
    12, 48, 52, 52, 52, 48, 52, 52, 52, 48, 52, 52, 52, 52, 52, 48, 52, 52, 52, 52, 52, 48, 52, 52, 52, 52, 52, 24, 12, 28, 12, 12,
    12, 56, 60, 60, 60, 56, 60, 60, 60, 56, 60, 60, 60, 60, 60, 56, 60, 60, 60, 60, 60, 56, 60, 60, 60, 60, 60, 24, 12, 28, 12, 0]

enum ContextMode: u8
{
    Low
    High
    Text
    Signed
}

// Returns the context of a literal after `last`, which follows `before`.
#[Swag.Inline]
func literalContext(mode: ContextMode, last, before: u32)->u32
{
    func textBefore(byte: u32)->u32
    {
        if byte >= 'a' and byte <= 'z'
        {
            return 3
        }

        if byte >= 'A' and byte <= 'Z' or byte >= '0' and byte <= '9' or byte >= 224
        {
            return 2
        }

        return cast(u32, byte > 32 and byte < 127)
    }

    func magnitude(byte: u32)->u32
    {
        if byte < 128
        {
            return byte < 16 ? cast(u32, byte != 0) : (byte < 64 ? 2 : 3)
        }

        return byte < 192 ? 4 : (byte < 240 ? 5 : (byte < 255 ? 6 : 7))
    }

    switch #complete mode
    {
    case .Low:
        return last & 63

    case .High:
        return last >> 2

    case .Text:
        let first = last < 128 ? cast(u32, TextContexts[last]) : (last < 192 ? 0 : 2) + (last & 1)
        return first | textBefore(before)

    case .Signed:
        return (magnitude(last) << 3) | magnitude(before)
    }
}

struct BitReader
{
    data:   [..] const u8 = cast([..] const u8, "")
    offset: u64     // In bits.
}

impl BitReader
{
    #[Swag.Inline]
    mtd const remaining()->u64 => .data.count * 8 - .offset

    // Returns the next bits, up to 24. Bits after the end of the data are zero.
    #[Swag.Inline]
    mtd const peek(width: u32)->u32
    {
        let start     = .offset >> 3
        let phase     = cast(u32, .offset & 7)
        let available = .data.count - start
        var word: u32
        if available >= 4
        {
            word = Math.readLittleEndian!{u32}(.data, start)
        }
        else
        {
            for i in available
            {
                word |= cast(u32, .data[start + i]) << cast(u32, 8 * i)
            }
        }

        return (word >> phase) & ((1_u32 << width) - 1)
    }

    #[Swag.Inline]
    mtd skip(width: u32) fail
    {
        if width > .remaining()
        {
            fail InvalidFormatError{"Brotli stream is truncated"}
        }

        .offset += width
    }

    #[Swag.Inline]
    mtd read(width: u32)->u32 fail
    {
        let value = .peek(width)
        try .skip(width)
        return value
    }

    // Moves to the next byte. The skipped bits must be zero.
    mtd align() fail
    {
        if try .read(cast(u32, (0 - #wrap .offset) & 7))
        {
            fail InvalidFormatError{"Brotli padding is not zero"}
        }
    }

    // Reads a number from 1 to 256, whose small values take fewer bits.
    mtd readCount()->u32 fail
    {
        if not try .read(1)
        {
            return 1
        }

        let width = try .read(3)
        return (1_u32 << width) + 1 + try .read(width)
    }
}

struct PrefixCode
{
    direct:  [1 << DirectBits] u16     // A symbol above the 4 bits of its code size.
    counts:  [MaxCodeBits + 1] u16     // Number of codes of each size.
    symbols: Array!{u16}     // In code order.
}

impl PrefixCode
{
    mtd setSingle(symbol: u32)
    {
        for i in .direct.count
        {
            .direct[i] = cast(u16, symbol << 4)
        }
    }

    // Assigns the canonical codes of symbols whose code sizes fill the code space.
    mtd build(sizes: [..] const u8)
    {
        for size in sizes where size
        {
            .counts[size] += 1
        }

        var starts: [MaxCodeBits + 2] u32
        for size in 1 to MaxCodeBits
        {
            starts[size + 1] = starts[size] + .counts[size]
        }

        .symbols.resize(starts[MaxCodeBits + 1])
        for size, symbol in sizes where size
        {
            .symbols[starts[size]] = cast(u16, symbol)
            starts[size] += 1
        }

        for i in .direct.count
        {
            .direct[i] = LongCode
        }

        var code: u32
        var next: u32
        for size in 1_u32 to DirectBits
        {
            for _ in .counts[size]
            {
                let entry = cast(u16, (cast(u32, .symbols[next]) << 4) | size)
                var slot  = Math.reverse(code) >> (32 - size)
                while slot < .direct.count
                {
                    .direct[slot] = entry
                    slot += 1_u32 << size
                }

                code += 1
                next += 1
            }

            code <<= 1
        }
    }

    #[Swag.Inline]
    mtd const decode(input: *BitReader)->u32 fail
    {
        let bits  = input.peek(MaxCodeBits)
        let entry = .direct[bits & ((1_u32 << DirectBits) - 1)]
        if entry != LongCode
        {
            try input.skip(entry & 15)
            return cast(u32, entry >> 4)
        }

        return try .decodeLong(input, bits)
    }

    mtd const decodeLong(input: *BitReader, bits: u32)->u32 fail
    {
        var code:  u32
        var first: u32
        var index: u32
        for size in 1_u32 to MaxCodeBits
        {
            code |= (bits >> (size - 1)) & 1
            let count = cast(u32, .counts[size])
            if code < first + count
            {
                try input.skip(size)
                return .symbols[index + code - first]
            }

            index += count
            first = (first + count) << 1
            code  <<= 1
        }

        fail InvalidFormatError{"Brotli prefix code is invalid"}
    }

    mtd readSimple(input: *BitReader, alphabet: u32) fail
    {
        let width = 32 - Math.leadingZeros(alphabet - 1)
        let count = 1 + try input.read(2)
        var symbols: [4] u32
        for i in count
        {
            symbols[i] = try input.read(width)
            if symbols[i] >= alphabet
            {
                fail InvalidFormatError{"Brotli prefix code has an unknown symbol"}
            }

            for j in i where symbols[j] == symbols[i]
            {
                fail InvalidFormatError{"Brotli prefix code repeats a symbol"}
            }
        }

        if count == 1
        {
            .setSingle(symbols[0])
            return
        }

        const Shapes: [4][4] u8 = [[1, 1, 0, 0], [1, 2, 2, 0], [2, 2, 2, 2], [1, 2, 3, 3]]
        let shape = Shapes[count == 4 ? 2 + try input.read(1) : count - 2]
        var sizes: Array!{u8}
        sizes.resize(alphabet)
        for i in count
        {
            sizes[symbols[i]] = shape[i]
        }

        .build(sizes.toSlice())
    }

    // Reads the code of an alphabet: the sizes of its codes are themselves coded.
    mtd read(input: *BitReader, alphabet: u32) fail
    {
        const Order:      [18] u8 = [1, 2, 3, 4, 0, 5, 17, 6, 16, 7, 8, 9, 10, 11, 12, 13, 14, 15]
        const SizeWidths: [16] u8 = [2, 2, 2, 3, 2, 2, 2, 4, 2, 2, 2, 3, 2, 2, 2, 4]
        const SizeValues: [16] u8 = [0, 4, 3, 2, 0, 4, 3, 1, 0, 4, 3, 2, 0, 4, 3, 5]
        let skipped = try input.read(2)
        if skipped == 1
        {
            try .readSimple(input, alphabet)
            return
        }

        var lengths: [18] u8
        var space = 32_s32
        var used:    u32
        var last:    u32
        for i in skipped until Order.count
        {
            let bits = input.peek(4)
            try input.skip(SizeWidths[bits])
            let size = SizeValues[bits]
            if size
            {
                last          = Order[i]
                lengths[last] = size
                used          += 1
                space         -= 32_s32 >> size
                if space <= 0
                {
                    break
                }
            }
        }

        var sizeCode: PrefixCode
        if used == 1
        {
            sizeCode.setSingle(last)
        }
        else if space
        {
            fail InvalidFormatError{"Brotli code sizes do not fill their code space"}
        }
        else
        {
            sizeCode.build(lengths)
        }

        var sizes:    Array!{u8}
        var previous = 8_u8     // The last size that is not zero.
        var repeated: u8        // The size of the current run.
        var run:      u32
        space = 1 << MaxCodeBits
        sizes.reserve(alphabet)
        while space > 0 and sizes.count < alphabet
        {
            let symbol = try sizeCode.decode(input)
            if symbol < 16
            {
                sizes.add(cast(u8, symbol))
                run = 0
                if symbol
                {
                    previous = cast(u8, symbol)
                    space    -= (1_s32 << MaxCodeBits) >> symbol
                }

                continue
            }

            // A run that follows one of the same size multiplies it.
            let width = symbol - 14
            let size  = symbol == 16 ? previous : 0_u8
            if size != repeated
            {
                run      = 0
                repeated = size
            }

            let before = run
            if run
            {
                run = (run - 2) << width
            }

            run += 3 + try input.read(width)
            let added = run - before
            if added > alphabet - sizes.count
            {
                fail InvalidFormatError{"Brotli prefix code exceeds its alphabet"}
            }

            for _ in added
            {
                sizes.add(size)
            }

            if size
            {
                space -= cast(s32, added << (MaxCodeBits - size))
            }
        }

        if space
        {
            fail InvalidFormatError{"Brotli prefix code does not fill its code space"}
        }

        .build(sizes.toSlice())
    }
}

// The succession of block kinds of one sort of symbol inside a meta-block.
struct Blocks
{
    kinds:     u32
    kindCode:  PrefixCode
    countCode: PrefixCode
    remaining: u32
    current:   u32
    previous:  u32
}

impl Blocks
{
    mtd read(input: *BitReader) fail
    {
        .kinds     = try input.readCount()
        .remaining = Swag.U32.Max
        .current   = 0
        .previous  = 1
        if .kinds > 1
        {
            try .kindCode.read(input, .kinds + 2)
            try .countCode.read(input, CountCodes)
            .remaining = try .readLength(input)
        }
    }

    mtd readLength(input: *BitReader)->u32 fail
    {
        let code = try .countCode.decode(input)
        return CountBases[code] + try input.read(CountExtra[code])
    }

    // Counts one symbol, after a change of block when the current one is finished.
    #[Swag.Inline]
    mtd advance(input: *BitReader) fail
    {
        if not .remaining
        {
            try .change(input)
        }

        .remaining -= 1
    }

    mtd change(input: *BitReader) fail
    {
        if .kinds == 1
        {
            .remaining = Swag.U32.Max
            return
        }

        let code = try .kindCode.decode(input)
        var next = code - #wrap 2
        if code < 2
        {
            next = code ? .current + 1 : .previous
            if next >= .kinds
            {
                next -= .kinds
            }
        }

        .previous  = .current
        .current   = next
        .remaining = try .readLength(input)
    }
}

// Assigns a prefix code to every context of every block kind.
struct ContextMap
{
    codes:   u32
    indexes: Array!{u8}
}

impl ContextMap
{
    mtd read(input: *BitReader, count: u32) fail
    {
        .codes = try input.readCount()
        if .codes == 1
        {
            .indexes.resize(count)
            return
        }

        let runs = try input.read(1) ? 1 + try input.read(4) : 0_u32
        var code: PrefixCode
        try code.read(input, .codes + runs)
        .indexes.reserve(count)
        while .indexes.count < count
        {
            let symbol = try code.decode(input)
            if not symbol or symbol > runs
            {
                .indexes.add(symbol ? cast(u8, symbol - runs) : 0)
                continue
            }

            let zeros = (1_u32 << symbol) + try input.read(symbol)
            if zeros > count - .indexes.count
            {
                fail InvalidFormatError{"Brotli context map run exceeds the map"}
            }

            for _ in zeros
            {
                .indexes.add(0)
            }
        }

        if try input.read(1)
        {
            // The indexes are positions in a list whose used values move to the front.
            var order: [MaxBlockKinds] u8
            for i in order.count
            {
                order[i] = cast(u8, i)
            }

            for ref index in .indexes
            {
                let position = cast(u32, deref index)
                let value    = order[position]
                for i in reversed(position)
                {
                    order[i + 1] = order[i]
                }

                order[0]    = value
                deref index = value
            }
        }
    }
}

struct Decoder
{
    input:  BitReader
    window: u64
    limit:  u64
    recent: [4] u32 = [4, 11, 15, 16]     // Last distances, the newest first.
}

impl Decoder
{
    mtd readWindow() fail
    {
        var bits = 16_u32
        if try .input.read(1)
        {
            bits = 17 + try .input.read(3)
            if bits == 17
            {
                let small = try .input.read(3)
                if small == 1
                {
                    fail InvalidFormatError{"Brotli window size is invalid"}
                }

                bits = small ? 8 + small : 17
            }
        }

        .window = (1_u64 << bits) - 16
    }

    // Skips the bytes of a meta-block that holds no data.
    mtd skipMetadata() fail
    {
        if try .input.read(1)
        {
            fail InvalidFormatError{"Brotli meta-block has a reserved bit set"}
        }

        let width = 8 * try .input.read(2)
        var size  = 0_u64
        if width
        {
            size = 1 + try .input.read(width)
            if width > 8 and size <= 1_u64 << (width - 8)
            {
                fail InvalidFormatError{"Brotli metadata size is not minimal"}
            }
        }

        try .input.align()
        if size * 8 > .input.remaining()
        {
            fail InvalidFormatError{"Brotli stream is truncated"}
        }

        .input.offset += size * 8
    }

    mtd copyStored(result: *Array!{u8}, size: u64) fail
    {
        try .input.align()
        if size * 8 > .input.remaining()
        {
            fail InvalidFormatError{"Brotli stream is truncated"}
        }

        let start = .input.offset >> 3
        result.add(.input.data[start until start + size])
        .input.offset += size * 8
    }

    // Decodes the meta-blocks up to the last one.
    mtd decode(result: *Array!{u8}) fail
    {
        try .readWindow()
        var isLast = false
        while not isLast
        {
            isLast = try .input.read(1) != 0
            if isLast and try .input.read(1)
            {
                break
            }

            let nibbles = 4 + try .input.read(2)
            if nibbles == 7
            {
                try .skipMetadata()
                continue
            }

            // The size has up to 24 bits.
            let size = 1 + cast(u64, try .input.read(4 * nibbles))
            if nibbles > 4 and size <= 1_u64 << (4 * nibbles - 4)
            {
                fail InvalidFormatError{"Brotli meta-block size is not minimal"}
            }

            if size > .limit - result.count
            {
                fail UnsupportedFormatError{"Brotli output exceeds the size limit"}
            }

            if not isLast and try .input.read(1)
            {
                try .copyStored(result, size)
            }
            else
            {
                try .decodeBlock(result, result.count + size)
            }
        }
    }

    mtd readCodes(codes: *Array!{PrefixCode}, count, alphabet: u32) fail
    {
        for _ in count
        {
            // Codes take a few bits each, which would let a small file ask for many tables at once.
            var code: PrefixCode
            try code.read(ref .input, alphabet)
            codes.add(#move code)
        }
    }

    // Decodes one compressed meta-block until `result` holds `target` bytes.
    mtd decodeBlock(result: *Array!{u8}, target: u64) fail
    {
        let input = ref .input
        var literals:  Blocks
        var commands:  Blocks
        var distances: Blocks
        try literals.read(input)
        try commands.read(input)
        try distances.read(input)
        let postfix = try input.read(2)
        let direct  = (try input.read(4)) << postfix
        var modes: [MaxBlockKinds] ContextMode
        for kind in literals.kinds
        {
            let mode = cast(u8, try input.read(2))
            #[Swag.Trusted("Two bits give one of the four modes")]
            {
                modes[kind] = cast #bit(ContextMode, mode)
            }
        }

        var literalMap:  ContextMap
        var distanceMap: ContextMap
        try literalMap.read(input, literals.kinds << 6)
        try distanceMap.read(input, distances.kinds << 2)
        var literalCodes:  Array!{PrefixCode}
        var commandCodes:  Array!{PrefixCode}
        var distanceCodes: Array!{PrefixCode}
        try .readCodes(ref literalCodes, literalMap.codes, LiteralCodes)
        try .readCodes(ref commandCodes, commands.kinds, CommandCodes)
        try .readCodes(ref distanceCodes, distanceMap.codes, 16 + direct + (48_u32 << postfix))
        while result.count < target
        {
            try commands.advance(input)
            let command = try commandCodes[commands.current].decode(input)
            let group   = command >> 6
            let insert  = InsertGroups[group] + ((command >> 3) & 7)
            let copy    = CopyGroups[group] + (command & 7)
            let count   = InsertBases[insert] + try input.read(InsertExtra[insert])
            let length  = CopyBases[copy] + try input.read(CopyExtra[copy])
            if count > target - result.count
            {
                fail InvalidFormatError{"Brotli literals exceed their meta-block"}
            }

            if count
            {
                var at = result.count
                #[Swag.Trusted("The loop writes these bytes in their order, and a failure gives up the whole output")]
                {
                    discard result.emplaceSlice(count)
                }

                let bytes  = result.toSlice()
                var last   = at ? cast(u32, bytes[at - 1]) : 0
                var before = at > 1 ? cast(u32, bytes[at - 2]) : 0
                for _ in count
                {
                    try literals.advance(input)
                    let context = literalContext(modes[literals.current], last, before)
                    let index   = literalMap.indexes[(literals.current << 6) + context]
                    before    = last
                    last      = try literalCodes[index].decode(input)
                    bytes[at] = cast(u8, last)
                    at        += 1
                }

                if at == target
                {
                    break     // The last command may have no copy.
                }
            }

            var slot: u32
            if command >= 128
            {
                try distances.advance(input)
                let context = Math.min(length, 5) - 2
                slot = try distanceCodes[distanceMap.indexes[(distances.current << 2) + context]].decode(input)
            }

            try .copy(result, target, length, slot, try .readDistance(slot, direct, postfix))
        }
    }

    mtd readDistance(slot, direct, postfix: u32)->u32 fail
    {
        if slot < 16
        {
            let distance = cast(s64, .recent[RecentSlots[slot]]) + RecentDeltas[slot]
            if distance <= 0
            {
                fail InvalidFormatError{"Brotli distance is not positive"}
            }

            return cast(u32, distance)
        }

        if slot < 16 + direct
        {
            return slot - 15
        }

        let code   = slot - direct - 16
        let high   = code >> postfix
        let low    = code & ((1_u32 << postfix) - 1)
        let width  = 1 + (high >> 1)
        let offset = ((2 + (high & 1)) << width) - 4
        return ((offset + try .input.read(width)) << postfix) + low + direct + 1
    }

    mtd copy(result: *Array!{u8}, target: u64, length, slot, distance: u32) fail
    {
        let reach = Math.min(.window, result.count)
        if distance > reach
        {
            if length < MinWordLength or length > MaxWordLength
            {
                fail InvalidFormatError{"Brotli distance precedes the output"}
            }

            try appendWord(result, length, cast(u32, distance - reach - 1))
            if result.count > target
            {
                fail InvalidFormatError{"Brotli dictionary word exceeds its meta-block"}
            }

            return
        }

        if length > target - result.count
        {
            fail InvalidFormatError{"Brotli copy exceeds its meta-block"}
        }

        if slot
        {
            .recent = [distance, .recent[0], .recent[1], .recent[2]]
        }

        appendLzMatch(result, distance, length)
    }
}

// Decompresses the Brotli stream in `buffer` into an owned array (RFC 7932).
//
// The stream must fill `buffer`: Brotli data has no signature and no checksum. Malformed data fails
// with [[Core.Errors.InvalidFormatError]]. Output beyond `maxOutputSize` fails with
// [[Core.Errors.UnsupportedFormatError]].
public func decompress(buffer: [..] const u8, maxOutputSize: u64)->Array!{u8} fail
{
    var result: #returntype
    var decoder = Decoder{input: {data: buffer}, limit: maxOutputSize}
    try decoder.decode(ref result)
    try decoder.input.align()
    if decoder.input.remaining()
    {
        fail InvalidFormatError{"data follows the Brotli stream"}
    }

    return result
}
