#global if #command == Swag.CompilerCommand.Test

using Swag, Core, Jxr

#test
{
    const Y: [4]s64 = [-999, 13, 599, 17]
    const U: [4]s64 = [588, -27, -190, -4]
    const V: [4]s64 = [48, 77, 12, -9]
    var rgb: [13]u8
    rgb[12] = 77
    for scaled in [false, true]
    {
        Swag.require(projectFourRgb8(rgb.buffer, Y.buffer, U.buffer, V.buffer, scaled))
        for pixel in 4
        {
            let expected = inverseColor(Y[pixel], U[pixel], V[pixel])
            for channel in 3
            {
                Swag.require(rgb[pixel * 3 + channel] == sampleByte(expected[channel], scaled))
            }
        }

        Swag.require(rgb[12] == 77)
    }

    var wide = Y
    wide[0] = 1_s64 << 32
    Swag.require(not projectFourRgb8(rgb.buffer, wide.buffer, U.buffer, V.buffer, false))
    wide[0] = -(1_s64 << 28)
    Swag.require(not projectFourRgb8(rgb.buffer, wide.buffer, U.buffer, V.buffer, false))
}
