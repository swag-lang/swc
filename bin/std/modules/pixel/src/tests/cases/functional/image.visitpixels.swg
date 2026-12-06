#global if #command == Swag.CompilerCommand.Test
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
        (deref emptyPointer).visitPixels()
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
        (deref truncatedPointer).visitPixels()
        {
            discard pix
        }
    })
    Swag.require(rejectedTruncated.raised)
}
