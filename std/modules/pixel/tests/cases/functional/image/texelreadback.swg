#global private

using Core

#test
{
    var target = Gpu.TexelReadback{width: 1, height: 2, format: .Rgba8Srgb}
    target.bytes.add([13_u8, 26, 38, 51, 70, 89, 101, 132])
    let targetBytes = cast(u64, target.bytes.storage())
    let stored      = expect Image.fromTexelReadback(#move target, bottomUp: true)
    Swag.require(stored.pixelFormat == .RGBA8 and cast(u64, stored.pixels.storage()) == targetBytes)
    Swag.require(stored.pixelColor(0, 0).r == 70 and stored.pixelColor(0, 1).r == 13)

    let upper: [4] f32 = [1.25, 0.5, 0.25, 1]
    let lower: [4] f32 = [-0.125, 0, 0.75, 0.5]
    let upperBytes     = Swag.makeSlice(cast([*] const u8, upper.buffer), #sizeof(upper))
    let lowerBytes     = Swag.makeSlice(cast([*] const u8, lower.buffer), #sizeof(lower))
    var texture        = Gpu.TexelReadback{width: 1, height: 2, format: .Rgba32Float}
    texture.bytes.add(upperBytes)
    texture.bytes.add(lowerBytes)
    let reversed = expect Image.fromTexelReadback(#move texture, bottomUp: false)
    Swag.require(reversed.pixelFormat == .RGBAF32 and reversed.rowStride == #sizeof(upper))
    Swag.require(Slice.equals(reversed.pixels.toSlice()[until #sizeof(lower)], lowerBytes))
    Swag.require(Slice.equals(reversed.pixels.toSlice()[#sizeof(lower) to], upperBytes))
}
