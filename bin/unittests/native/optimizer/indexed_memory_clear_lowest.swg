#global private

#[Swag.NoInline, Swag.Safety(.Overflow, false)]
func clearLowest64(values: [*] u64, index: u64)->u64 => values[index] & (values[index] - 1)

#[Swag.NoInline, Swag.Safety(.Overflow, false)]
func clearLowest32(values: [*] u32, index: u64)->u32 => values[index] & (values[index] - 1)

#test
{
    var values64: [5] u64 = [0, 1, 2, 0x8000000000000000, 0xFFFFFFFFFFFFFFFF]
    Swag.require(clearLowest64(ref values64[0], 0) == 0)
    Swag.require(clearLowest64(ref values64[0], 1) == 0)
    Swag.require(clearLowest64(ref values64[0], 2) == 0)
    Swag.require(clearLowest64(ref values64[0], 3) == 0)
    Swag.require(clearLowest64(ref values64[0], 4) == 0xFFFFFFFFFFFFFFFE)

    var values32: [5] u32 = [0, 1, 2, 0x80000000, 0xFFFFFFFF]
    Swag.require(clearLowest32(ref values32[0], 0) == 0)
    Swag.require(clearLowest32(ref values32[0], 1) == 0)
    Swag.require(clearLowest32(ref values32[0], 2) == 0)
    Swag.require(clearLowest32(ref values32[0], 3) == 0)
    Swag.require(clearLowest32(ref values32[0], 4) == 0xFFFFFFFE)
}
