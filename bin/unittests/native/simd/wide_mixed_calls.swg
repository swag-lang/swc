#global private

alias Wide = #simd [8] u32

#[Swag.NoInline, Swag.CallingConvention(.C)]
func fillScalarScratch(words: *[8] u32, bias: u32)
{
    for index in words[].count
    {
        words[][index] = bias + cast(u32, index)
    }
}

#[Swag.NoInline]
func combineAcrossCall(values: const *[8] u32, bias: u32, output: *[8] u32)
{
    const Scale: Wide = [2, 3, 5, 7, 11, 13, 17, 19]
    const Mask:  Wide = [3, 6, 9, 12, 15, 18, 21, 24]
    let input    = cast #bit(Wide, values[])
    let scaled   = input * Scale
    let adjusted = (input + Mask) ^ Scale
    var scratch: [8] u32
    fillScalarScratch(&scratch, bias)
    let combined = (scaled ^ adjusted) + cast #bit(Wide, scratch)
    output[] = cast #bit([8] u32, combined)
}

#test
{
    const Scale = [2_u32, 3, 5, 7, 11, 13, 17, 19]
    const Mask  = [3_u32, 6, 9, 12, 15, 18, 21, 24]
    let values  = [42_u32, 9, 68, 11, 301, 14, 89, 2056]
    let bias    = 157_u32
    var output: [8] u32
    combineAcrossCall(&values, bias, &output)
    for index in values.count
    {
        let scaled   = values[index] * Scale[index]
        let adjusted = (values[index] + Mask[index]) ^ Scale[index]
        Swag.require(output[index] == (scaled ^ adjusted) + bias + cast(u32, index))
    }
}
