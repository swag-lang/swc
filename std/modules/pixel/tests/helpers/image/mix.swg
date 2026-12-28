#global internal

using Core

const ByteMixPositions: [10] struct { x, y: s32 } =
    [{0, 0}, {8, 1}, {-3, 5}, {-3, -2}, {11, -2}, {15, 7}, {-7, -4}, {81, 11},
     {Swag.S32.Min, 5}, {6, Swag.S32.Max}]

func byteMixTestImage(format: PixelFormat, width, height: s32, initial: u32)->Image
{
    var image = Image.create(width, height, format)
    image.setColorEncoding(.Srgb)
    image.metadata.add({tag: "composition", signature: initial})
    let bytes = image.pixels.toSlice()
    var seed = initial
    for i in image.byteCount / 4
    {
        Slice.storeAt(bytes, 4 * i, nextRandom(ref seed))
    }
    return image
}

func assertByteMixImage(actual, reference, base, overlay: *const Image, x, y: s32, mode: Image.MixMode)
{
    Swag.require(actual.width == base.width and actual.height == base.height)
    Swag.require(actual.pixelFormat == base.pixelFormat and actual.alphaMode == base.alphaMode)
    Swag.require(actual.colorEncoding == base.colorEncoding)
    for i in base.byteCount / 4
    {
        let localX = cast(s64, i % cast(u64, base.width)) - cast(s64, x)
        let localY = cast(s64, i / cast(u64, base.width)) - cast(s64, y)
        let at = i * 4
        if localX < 0 or localY < 0 or localX >= cast(s64, overlay.width) or localY >= cast(s64, overlay.height)
        {
            Swag.require(Slice.loadAt!{u32}(actual.pixels.toSlice(), at) == Slice.loadAt!{u32}(base.pixels.toSlice(), at))
        }
        else if mode == .Copy
        {
            Swag.require(Slice.loadAt!{u32}(actual.pixels.toSlice(), at) == Slice.loadAt!{u32}(reference.pixels.toSlice(), at))
        }
        else
        {
            Swag.require(actual.pixels[at + 3] == reference.pixels[at + 3])
            for lane in 3_u64
            {
                let delta = cast(s32, actual.pixels[at + lane]) - cast(s32, reference.pixels[at + lane])
                Swag.require(Math.abs(delta) <= 1)
            }
        }
    }
}
