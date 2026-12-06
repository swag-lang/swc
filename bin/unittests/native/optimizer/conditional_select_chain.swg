#global private

#[Swag.NoInline]
func minimum(values: [*] const u64, index: u64)->u64 => Swag.min(Swag.min(values[index], values[index + 1]), Swag.min(values[index + 2], values[index + 3]))

#[Swag.NoInline]
func maximum(values: [*] const u64, index: u64)->u64 => Swag.max(Swag.max(values[index], values[index + 1]), Swag.max(values[index + 2], values[index + 3]))

#[Swag.NoInline]
func minimum32(values: [*] const u32, index: u64)->u32 => Swag.min(Swag.min(values[index], values[index + 1]), Swag.min(values[index + 2], values[index + 3]))

#[Swag.NoInline]
func maximum32(values: [*] const u32, index: u64)->u32 => Swag.max(Swag.max(values[index], values[index + 1]), Swag.max(values[index + 2], values[index + 3]))

#test
{
    let values = [9_u64, 3, 7, 5, 0xFFFFFFFFFFFFFFFF, 12, 42, 1]
    Swag.require(minimum(ref values[0], 0) == 3)
    Swag.require(maximum(ref values[0], 0) == 9)
    Swag.require(minimum(ref values[0], 4) == 1)
    Swag.require(maximum(ref values[0], 4) == 0xFFFFFFFFFFFFFFFF)

    let values32 = [9_u32, 3, 7, 5, 0xFFFFFFFF, 12, 42, 1]
    Swag.require(minimum32(ref values32[0], 0) == 3)
    Swag.require(maximum32(ref values32[0], 0) == 9)
    Swag.require(minimum32(ref values32[0], 4) == 1)
    Swag.require(maximum32(ref values32[0], 4) == 0xFFFFFFFF)
}
