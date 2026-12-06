#global private

#[Swag.NoInline]
func clamp(values: [*] const u64, index: u64, low: u64, high: u64)->u64 => Swag.min(Swag.max(values[index], low), high)

#[Swag.NoInline]
func clamp32(values: [*] const u32, index: u64, low: u32, high: u32)->u32 => Swag.min(Swag.max(values[index], low), high)

#[Swag.NoInline]
func clampSigned32(values: [*] const s32, index: u64, low: s32, high: s32)->s32 => Swag.min(Swag.max(values[index], low), high)

#test
{
    let values  = [0_u64, 4, 5, 7, 8, 0xFFFFFFFFFFFFFFFF]
    let results = [5_u64, 5, 5, 7, 7, 7]
    for _, index in values
    {
        Swag.require(clamp(ref values[0], index, 5, 7) == results[index])
    }

    let values32 = [0_u32, 4, 5, 7, 8, 0xFFFFFFFF]
    for _, index in values32
    {
        Swag.require(clamp32(ref values32[0], index, 5, 7) == results[index])
    }

    let signedValues  = [-100_s32, -4, -3, 2, 3, 100]
    let signedResults = [-3_s32, -3, -3, 2, 2, 2]
    for _, index in signedValues
    {
        Swag.require(clampSigned32(ref signedValues[0], index, -3, 2) == signedResults[index])
    }
}
