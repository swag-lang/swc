#global #[Swag.StrictSafety]
#global private

using Swag, Core, Pixel

// Copying a virtual-desktop frame preserves every pixel.
#[Swag.TestTag("stress")]
#test
{
    const Width  = 7680_u64
    const Height = 2168_u64
    var source = Image.create(cast(s32, Width), cast(s32, Height), .BGRA8)
    var output = Image.create(cast(s32, Width), cast(s32, Height), .BGRA8)
    let bytes = source.pixels.toSlice()
    for index in Width * Height
    {
        Slice.storeAt(bytes, index * 4, cast(u32, (index * 2_654_435_761_u64) & 0xFFFF_FFFF))
    }

    copyFrameBytes(output.pixels.toSlice()[until source.byteCount], source.pixels.toSlice()[until source.byteCount])
    Swag.require(Slice.equals(output.pixels.toSlice(), source.pixels.toSlice()))
}
