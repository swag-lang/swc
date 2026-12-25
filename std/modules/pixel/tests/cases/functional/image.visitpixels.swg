#global private

using Swag, Core

// Pixel visits reject invalid storage and nonpositive strides before entering the loop.
#test
{
    var image = Image.create(5, 1, .Gray8, [1_u8, 2, 3, 4, 5])
    image.visitPixels(stride: 2)
    {
        Swag.require(index == 0 or index == 2 or index == 4)
        Swag.require(x == cast(s32, index % 5) and y == 0)
        pix[0] = 9
    }

    Swag.require(image.pixels[0] == 9 and image.pixels[2] == 9 and image.pixels[4] == 9)

    let zeroStride = Swag.catchPanic(func|ref image|()
    {
        image.visitPixels(stride: 0)
        {
            discard pix
        }
    })
    let negativeStride = Swag.catchPanic(func|ref image|()
    {
        image.visitPixels(stride: -1)
        {
            discard pix
        }
    })
    Swag.require(zeroStride.raised and negativeStride.raised)
}

// An empty image or a shortened public pixel array cannot drive a raw pointer walk.
#test
{
    var empty: Image
    let emptyPointer  = ref empty
    let rejectedEmpty = Swag.catchPanic(func|emptyPointer|()
    {
        emptyPointer.visitPixels()
        {
            discard pix
        }
    })
    Swag.require(rejectedEmpty.raised)

    var truncated = Image.create(1, 1, .RGBA8)
    truncated.pixels.resize(3)
    let truncatedPointer  = ref truncated
    let rejectedTruncated = Swag.catchPanic(func|truncatedPointer|()
    {
        truncatedPointer.visitPixels()
        {
            discard pix
        }
    })
    Swag.require(rejectedTruncated.raised)
}

// Each pixel of 'transformPixels' comes with its place and the layout of the image.
#test
{
    var image = Image.create(3, 2, .RGB8)
    var shift = 10_u8
    image.transformPixels(ref shift)
    {
        Swag.require(index == cast(u64, y * layout.width + x))
        Swag.require(layout.height == 2 and layout.bytesPerPixel == 3 and layout.pixelFormat == .RGB8)
        pix[0] = cast(u8, x) + deref cast(*const u8, unwrap userData)
        pix[2] = cast(u8, y)
    }

    let layout = image.layout()
    Swag.require(layout.width == 3 and layout.rowStride == 9)
    Swag.require(image.pixels[0] == 10 and image.pixels[3] == 11 and image.pixels[15] == 12)
    Swag.require(image.pixels[2] == 0 and image.pixels[17] == 1)
}

#test
{
    var empty: Image
    let isEmpty = Swag.catchPanic(func|ref empty|()
    {
        empty.transformPixels()
        {
            pix[0] = 0
        }
    })
    Swag.require(isEmpty.raised)

    var truncated = Image.create(2, 1, .RGBA8)
    truncated.pixels.resize(4)
    let isTruncated = Swag.catchPanic(func|ref truncated|() { discard truncated.layout(); })
    Swag.require(isTruncated.raised)
}
