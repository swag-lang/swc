//! Format: Apple ProRes (SMPTE RDD 36) decoder component.
//! Supported: The adaptive Golomb combination codes of the coefficients of one colour component of a slice, and inverse quantisation.
//! Not supported: Coefficients beyond sixteen bits, which saturate as no encoder produces them.
//! Role: This file owns bit reading, the code books and the scans.
//
#global #[Swag.StrictSafety]
#global namespace ProRes
#global internal

using Core, Core.Errors, Core.Math

// Reads bits most significant first. Every bit past the end reads as zero.
struct BitReader
{
    #[Swag.View]
    data:   [..] const u8
    bitPos: u64
}

impl BitReader
{
    func create(bytes: [..] const u8)->BitReader
        where result from bytes
            => BitReader{bytes, 0}

    // The next 57 bits or more, left aligned.
    #[Swag.Inline]
    mtd const window()->u64
    {
        let at   = .bitPos >> 3
        let word = at + 8 <= .data.count ? Swag.byteSwap(Slice.loadAt!{u64}(.data, at)) : .lastBytes(at)
        return word << cast(u32, .bitPos & 7)
    }

    private mtd const lastBytes(at: u64)->u64
    {
        var word  = 0_u64
        var shift = 64_u32
        for index in at until Math.max(at, .data.count)
        {
            shift -= 8
            word  |= cast(u64, .data[index]) << shift
        }

        return word
    }

    // Reads from 1 to 32 bits.
    #[Swag.Inline]
    mtd read(count: u32)->u32
    {
        let result = cast(u32, .window() >> (64 - count))
        .bitPos += count
        return result
    }

    mtd const overran()->bool => .bitPos > .data.count * 8
    mtd const isAtEnd()->bool => .bitPos >= .data.count * 8
}

// One combination code: Golomb-Rice while the prefix has at most `limit` zeros, exponential
// Golomb beyond.
struct Codebook
{
    limit: u32
    rice:  u32
    order: u32
}

// The code books, by what the previous value of the same kind was.
private const FirstDcCode = Codebook{0, 5, 6}
private const DcCodes: [7] Codebook = [
    {0, 0, 1}, {0, 1, 2}, {0, 1, 2}, {1, 2, 3}, {1, 2, 3}, {0, 3, 4}, {0, 3, 4}]

private const RunCodes: [16] Codebook = [
    {2, 0, 1}, {2, 0, 1}, {1, 0, 1}, {1, 0, 1}, {0, 0, 1}, {1, 1, 2}, {1, 1, 2}, {1, 1, 2},
    {1, 1, 2}, {0, 1, 2}, {0, 1, 2}, {0, 1, 2}, {0, 1, 2}, {0, 1, 2}, {0, 1, 2}, {0, 2, 3}]

private const LevelCodes: [10] Codebook = [
    {0, 0, 1}, {2, 0, 2}, {1, 0, 1}, {2, 0, 1}, {0, 0, 1}, {0, 1, 2}, {0, 1, 2}, {0, 1, 2},
    {0, 1, 2}, {0, 2, 3}]

// What a code of a longer prefix would need exceeds every value of the syntax.
private const MaxCodeLength = 31_u32

// Decodes the code at the top of `window`. The length is zero when there is none.
#[Swag.Inline]
private func readCode(window: u64, book: Codebook)->struct { value, length: u32 }
{
    let zeros = cast(u32, Swag.leadingZeros(window))
    if zeros <= book.limit
    {
        let suffix = cast(u32, ((window << (zeros + 1)) >> 1) >> (63 - book.rice))
        return {value: (zeros << book.rice) | suffix, length: zeros + 1 + book.rice}
    }

    let length = book.order + 2 * zeros - book.limit
    if length > MaxCodeLength
    {
        return {value: 0, length: 0}
    }

    let value = cast(u32, window >> (64 - length)) - (1_u32 << book.order) + ((book.limit + 1) << book.rice)
    return {value: value, length: length}
}

// The scans, from the position in the code to the raster position in the block.
private const ProgressiveScan: [64] u8 = [
    0, 1, 8, 9, 2, 3, 10, 11, 16, 17, 24, 25, 18, 19, 26, 27,
    4, 5, 12, 20, 13, 6, 7, 14, 21, 28, 29, 22, 15, 23, 30, 31,
    32, 33, 40, 48, 41, 34, 35, 42, 49, 56, 57, 50, 43, 36, 37, 44,
    51, 58, 59, 52, 45, 38, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63]

private const InterlacedScan: [64] u8 = [
    0, 8, 1, 9, 16, 24, 17, 25, 2, 10, 3, 11, 18, 26, 19, 27,
    32, 40, 33, 34, 41, 48, 56, 49, 42, 35, 43, 50, 57, 58, 51, 59,
    4, 12, 5, 6, 13, 20, 28, 21, 14, 7, 15, 22, 29, 36, 44, 37,
    30, 23, 31, 38, 45, 52, 60, 53, 46, 39, 47, 54, 61, 62, 55, 63]

// The most blocks one colour component of a slice holds: four for each of eight macroblocks.
const MaxSliceBlocks = 32_u64

// What a slice needs to place and to scale its coefficients, for one frame.
struct ScanOrder
{
    targets:       [64] u8      // Where the transform takes the coefficient: rows and columns exchanged.
    lumaWeights:   [64] u32     // The matrices in the order of the scan.
    chromaWeights: [64] u32
}

impl ScanOrder
{
    mtd prepare(header: *const FrameHeader)
    {
        let scan: [..] const u8 = header.isInterlaced() ? InterlacedScan : ProgressiveScan
        for index in 64_u64
        {
            let raster = cast(u64, scan[index])
            .targets[index]       = cast(u8, (raster >> 3) | ((raster & 7) << 3))
            .lumaWeights[index]   = header.lumaWeights[raster]
            .chromaWeights[index] = header.chromaWeights[raster]
        }
    }
}

// Decodes the coefficients of the `blockCount` blocks `bytes` codes into `blocks`, which are
// zero, and scales them. `blockCount` is a power of two.
func readBlocks(bytes: [..] const u8, blocks: [..] s16, blockCount: u32, targets: [..] const u8, weights: [..] const u32, scale: u32) fail
{
    var reader = BitReader.create(bytes)
    try readFirstCoefficients(ref reader, blocks, blockCount, weights[0] * scale)

    // The other coefficients follow frequency by frequency, each one through all the blocks.
    let blockShift = cast(u32, Swag.trailingZeros(blockCount))
    let blockMask  = blockCount - 1
    let end        = 64_u32 << blockShift
    var position   = blockMask
    var run        = 4_u32
    var level      = 2_u32
    for
    {
        var window = reader.window()
        if not window
        {
            // Zero bits pad the component to a whole byte.
            if reader.bitPos + 57 >= reader.data.count * 8
            {
                break
            }

            fail InvalidFormatError{"ProRes slice holds an invalid run"}
        }

        let runCode = readCode(window, RunCodes[Math.min(run, 15)])
        run      = runCode.value
        position += run + 1
        if not runCode.length or position >= end
        {
            fail InvalidFormatError{"ProRes slice holds an invalid run"}
        }

        // One window holds a run and a level but for the longest codes.
        reader.bitPos += runCode.length
        window        = runCode.length <= 57 - MaxCodeLength - 1 ? window << runCode.length : reader.window()
        let levelCode = readCode(window, LevelCodes[Math.min(level, 9)])
        if not levelCode.length
        {
            fail InvalidFormatError{"ProRes slice holds an invalid level"}
        }

        level         = levelCode.value + 1
        reader.bitPos += levelCode.length + 1
        let frequency = position >> blockShift
        let magnitude = cast(s32, Math.min(cast(u64, level) * (weights[frequency] * scale), cast(u64, Swag.S16.Max)))
        let sign      = cast(s32, (window << levelCode.length) >> 63)
        blocks[((position & blockMask) << 6) + targets[frequency]] = cast(s16, (magnitude ^ -sign) + sign)
    }

    if reader.overran()
    {
        fail InvalidFormatError{"ProRes slice is truncated"}
    }
}

// Reads the first coefficient of every block, each coded as its difference to the previous one.
private func readFirstCoefficients(reader: *BitReader, blocks: [..] s16, blockCount, scale: u32) fail
{
    // A difference is coded by its size and by whether it changes direction.
    let first   = readCode(reader.window(), FirstDcCode)
    var value   = cast(s64, first.value >> 1) ^ -cast(s64, first.value & 1)
    var code    = 5_u32
    var turns   = 0_u32
    var isValid = first.length != 0
    blocks[0]     = saturate(value * scale)
    reader.bitPos += first.length
    for index in 1 until blockCount
    {
        let next = readCode(reader.window(), DcCodes[Math.min(code, 6)])
        isValid       = isValid and next.length != 0
        reader.bitPos += next.length
        code          = next.value
        turns         = code ? turns ^ (code & 1) : 0
        let size = cast(s64, (code + 1) >> 1)
        value += turns ? -size : size
        blocks[index << 6] = saturate(value * scale)
    }

    if not isValid or reader.overran()
    {
        fail InvalidFormatError{"ProRes slice holds an invalid first coefficient"}
    }
}

#[Swag.Inline]
private func saturate(value: s64)->s16 => cast(s16, Math.clamp(value, cast(s64, Swag.S16.Min), cast(s64, Swag.S16.Max)))
