#global private

#[Swag.NoInline]
func minimum16(values: [*] const u16, index: u64)->u16 => Swag.min(values[index], Swag.min(values[index + 1], values[index + 2]))

#[Swag.NoInline]
func maximum16(values: [*] const u16, index: u64)->u16 => Swag.max(values[index], Swag.max(values[index + 1], values[index + 2]))

#[Swag.NoInline]
func minimum8(values: [*] const u8, index: u64)->u8 => Swag.min(values[index], Swag.min(values[index + 1], values[index + 2]))

#[Swag.NoInline]
func maximum8(values: [*] const u8, index: u64)->u8 => Swag.max(values[index], Swag.max(values[index + 1], values[index + 2]))

#[Swag.NoInline]
func minimum32(values: [*] const u32, index: u64)->u32 => Swag.min(values[index], Swag.min(values[index + 1], values[index + 2]))

#[Swag.NoInline]
func maximum32(values: [*] const u32, index: u64)->u32 => Swag.max(values[index], Swag.max(values[index + 1], values[index + 2]))

#test
{
    let values16 = [9_u16, 4, 7, 0, 0xFFFF, 23, 8, 8, 8]
    Swag.require(minimum16(ref values16[0], 0) == 4)
    Swag.require(maximum16(ref values16[0], 0) == 9)
    Swag.require(minimum16(ref values16[0], 3) == 0)
    Swag.require(maximum16(ref values16[0], 3) == 0xFFFF)
    Swag.require(minimum16(ref values16[0], 6) == 8)
    Swag.require(maximum16(ref values16[0], 6) == 8)

    let values8 = [9_u8, 4, 7, 0, 0xFF, 23]
    Swag.require(minimum8(ref values8[0], 0) == 4)
    Swag.require(maximum8(ref values8[0], 0) == 9)
    Swag.require(minimum8(ref values8[0], 3) == 0)
    Swag.require(maximum8(ref values8[0], 3) == 0xFF)

    let values32 = [9_u32, 4, 7, 0, 0xFFFFFFFF, 23]
    Swag.require(minimum32(ref values32[0], 0) == 4)
    Swag.require(maximum32(ref values32[0], 0) == 9)
    Swag.require(minimum32(ref values32[0], 3) == 0)
    Swag.require(maximum32(ref values32[0], 3) == 0xFFFFFFFF)
}
