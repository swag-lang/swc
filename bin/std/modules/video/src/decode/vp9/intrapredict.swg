#global namespace Vp9
#global internal

using Core

func predictIntraDc8(dst: [*] u8, stride: u64, width, height: u32, above, left: [..] const u8)
{
    Swag.assert((not above.count or above.count == width) and (not left.count or left.count == height))
    let count = cast(u32, above.count + left.count)
    var sum: u32
    for pixel in above
    {
        sum += pixel
    }

    for pixel in left
    {
        sum += pixel
    }

    // The top-left block has no reconstructed edges and uses the half-range sample.
    let dc = count ? cast(u8, (sum + count / 2) / count) : 128_u8
    for row in height
    {
        Memory.set(dst + row * stride, dc, width)
    }
}
