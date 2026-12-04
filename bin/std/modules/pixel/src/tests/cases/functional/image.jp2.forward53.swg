#global if #command == Swag.CompilerCommand.Test
#global private

using Core

#test
{
    var coefficients = [9_s32, -2, 7, 5, -4]
    Jp2.forward53(coefficients[until 5], 5, 1, 1)
    const Expected = [4_s32, 6, -2, -10, 4]
    Swag.require(Slice.equals(coefficients[until 5], Expected[until 5]))
    expect Jp2.inverse53(coefficients[until 5], 5, 1, 0, 0, 1)
    const Source = [9_s32, -2, 7, 5, -4]
    Swag.require(Slice.equals(coefficients[until 5], Source[until 5]))
}

#test
{
    const Width  = 73_u32
    const Height = 51_u32
    var source: [Width * Height] s32
    for index in source.count
    {
        source[index] = cast(s32, (index * 97 + (index % Width) * 29) & 65_535) - 32_768
    }

    var coefficients = source
    Jp2.forward53(coefficients[until Width * Height], Width, Height, 3)
    expect Jp2.inverse53(coefficients[until Width * Height], Width, Height, 0, 0, 3)
    Swag.require(Slice.equals(coefficients[until Width * Height], source[until Width * Height]))
}
