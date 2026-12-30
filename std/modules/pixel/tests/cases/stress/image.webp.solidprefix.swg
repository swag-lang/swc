#global #[Swag.StrictSafety]
using Swag, Core

#[Swag.TestTag("stress")]
#test
{
    const Width  = 1025
    const Height = 1025
    var image = Image.create(Width, Height, .BGRA8)
    let data  = pixelValues!{u32}(image.pixels.toSlice())
    for index in Width * Height
    {
        data[index] = 0x795927E0
    }

    let solid = expect image.encodeToBytes("solid-bgra.webp")
    Swag.require(solid.count == 32)
    let decodedSolid = expect Image.decode("solid-bgra.webp", solid.toSlice())
    let bgraSolid    = decodedSolid.convertedTo(.BGRA8)
    Swag.require(bgraSolid.width == Width and bgraSolid.height == Height)
    Swag.require(Slice.equals(bgraSolid.pixels.toSlice()[0 until image.byteCount], Slice.asBytes(data)))

    // The change is late in the physical row order and moves the image to the indexed path.
    data[Width * Height - 2] = 0x0011D33B
    let mixed        = expect image.encodeToBytes("mostly-solid-bgra.webp")
    let decodedMixed = expect Image.decode("mostly-solid-bgra.webp", mixed.toSlice())
    let bgraMixed    = decodedMixed.convertedTo(.BGRA8)
    Swag.require(bgraMixed.width == Width and bgraMixed.height == Height)
    Swag.require(Slice.equals(bgraMixed.pixels.toSlice()[0 until image.byteCount], Slice.asBytes(data)))
}
