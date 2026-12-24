#global private

// A global of at least one cache line starts on one, so a wide vector access over it never
// straddles two lines. Smaller globals keep their natural alignment.
var GBulkZero:  [64]u8
var GBulkInts:  [32]s32
var GBulkInit:  [16]u32 = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]
var GBulkWords: [8]u64  = [7, 0, 0, 0, 0, 0, 0, 9]
var GSmallInit: [3]u8   = [1, 2, 3]

#test
{
    Swag.require(cast(u64, ref GBulkZero) % 64 == 0)
    Swag.require(cast(u64, ref GBulkInts) % 64 == 0)
    Swag.require(cast(u64, ref GBulkInit) % 64 == 0)
    Swag.require(cast(u64, ref GBulkWords) % 64 == 0)

    var sum = 0_u32
    for i in 16
    {
        sum += GBulkInit[i]
    }

    Swag.require(sum == 136)
    Swag.require(GBulkWords[0] == 7 and GBulkWords[1] == 0 and GBulkWords[7] == 9)
    Swag.require(GSmallInit[0] == 1 and GSmallInit[2] == 3)

    for i in 32
    {
        GBulkInts[i] = cast(s32, i)
    }

    var total = 0
    for i in 32
    {
        total += GBulkInts[i]
    }

    Swag.require(total == 496)
    Swag.require(GBulkZero[63] == 0)
}
