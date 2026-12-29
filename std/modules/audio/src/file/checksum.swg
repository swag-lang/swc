#global #[Swag.StrictSafety]

using Core, Core.Math

// Advances the polynomial x^0 by a fixed number of bits in GF(2).
private func checksumPower(bits, degree, polynomial: u32)->u64
{
    let top     = 1_u64 << degree
    let divisor = top | polynomial
    var value   = 1_u64
    for _ in bits
    {
        value <<= 1
        if value & top
        {
            value ^= divisor
        }
    }

    return value
}

// Folds whole 16-byte blocks to a single MSB-first block. Updating a checksum from zero
// with the result gives the same remainder as updating it from `initial` with `bytes`.
// The caller supplies at least four blocks and finishes any partial block separately.
func foldMsbChecksum!{Degree: u32, Polynomial: u32, OggHeader: bool = false}(bytes: [..] const u8, initial: u32)->[16] u8
{
    const ReverseBytes = cast(Simd.U8x16, [15_u8, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0])
    const NextBlock    = cast(Simd.U64x2, [#run checksumPower(128, Degree, Polynomial), #run checksumPower(192, Degree, Polynomial)])
    const NextGroup    = cast(Simd.U64x2, [#run checksumPower(512, Degree, Polynomial), #run checksumPower(576, Degree, Polynomial)])

    #[Swag.Inline]
    func loadBlock(source: [..] const u8, offset: u64)->Simd.U64x2
        => cast #bit (Simd.U64x2, Simd.shuffle(Slice.loadAt!{Simd.U8x16}(source, offset), ReverseBytes))

    // The high half is 64 degrees above the low half. Each lane's power includes that offset.
    #[Swag.Inline]
    func fold(value, powers, next: Simd.U64x2)->Simd.U64x2
        => Simd.clmulLowLow(value, powers) ^ Simd.clmulHighHigh(value, powers) ^ next

    let seed   = [0_u64, cast(u64, initial) << (64 - Degree)]
    var first  = loadBlock(bytes, 0) ^ cast(Simd.U64x2, seed)
    var second = loadBlock(bytes, 16)
    #static if OggHeader
    {
        // Ogg's four checksum bytes are at positions six through nine in this block.
        const ChecksumMask = cast(Simd.U8x16, [255_u8, 255, 255, 255, 255, 255, 0, 0, 0, 0, 255, 255, 255, 255, 255, 255])
        second &= cast #bit(Simd.U64x2, ChecksumMask)
    }

    var third  = loadBlock(bytes, 32)
    var fourth = loadBlock(bytes, 48)

    // Advance four independent accumulators to overlap carry-less multiplication latency.
    var offset = 64_u64
    while offset + 64 <= bytes.count
    {
        first  = fold(first, NextGroup, loadBlock(bytes, offset))
        second = fold(second, NextGroup, loadBlock(bytes, offset + 16))
        third  = fold(third, NextGroup, loadBlock(bytes, offset + 32))
        fourth = fold(fourth, NextGroup, loadBlock(bytes, offset + 48))
        offset += 64
    }

    // Collapse the interleaved groups in byte order.
    first = fold(first, NextBlock, second)
    first = fold(first, NextBlock, third)
    first = fold(first, NextBlock, fourth)
    while offset < bytes.count
    {
        first  = fold(first, NextBlock, loadBlock(bytes, offset))
        offset += 16
    }

    var block: #returntype
    Slice.storeAt(block, 0, Simd.shuffle(cast #bit (Simd.U8x16, first), ReverseBytes))
    return block
}
