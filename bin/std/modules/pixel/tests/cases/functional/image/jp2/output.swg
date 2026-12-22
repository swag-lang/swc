#global private

using Core, Core.Errors

#test
{
    const Y: [2] s32 = [0, 100]
    const U: [2] s32 = [-5, 50]
    const V: [2] s32 = [4, -50]
    const A: [2] s32 = [127, -128]
    let planes: [4] Jp2.OutputPlane = [
        {samples53: Y, precision: 8},
        {samples53: U, precision: 8},
        {samples53: V, precision: 8},
        {samples53: A, precision: 8}]
    var blank: [48] u8
    var image = Image.create(4, 3, expect Jp2.outputFormat(planes), blank)
    expect Jp2.writeReconstructedTile(ref image, planes, .Reversible, 1, 1, 2, 1)
    let p = image.pixelColor(1, 1)
    Swag.require(p.r == 133 and p.g == 129 and p.b == 124 and p.a == 255)
    let q = image.pixelColor(2, 1)
    Swag.require(q.r == 178 and q.g == 228 and q.b == 255 and q.a == 0)
    Swag.require(image.pixelColor(0, 0).a == 0 and image.pixelColor(0, 1).a == 0)
}

#test
{
    const Width = 19
    const Luma:     [4] f32 = [-1.5, -0.5, 0.5, 1.5]
    const Expected: [4] u8  = [126, 128, 128, 130]
    var color:  [Width] f32
    var chroma: [Width] f32
    for x in Width
    {
        color[x] = Luma[x % Luma.count]
    }

    let planes: [3] Jp2.OutputPlane = [
        {samples97: color,  precision: 8},
        {samples97: chroma, precision: 8},
        {samples97: chroma, precision: 8}]
    var image = Image.create(Width, 1, expect Jp2.outputFormat(planes))
    expect Jp2.writeReconstructedTile(ref image, planes, .Irreversible, 0, 0, Width, 1)
    for x in Width
    {
        let pixel = image.pixelColor(cast(s32, x), 0)
        let value = Expected[x % Expected.count]
        Swag.require(pixel.r == value and pixel.g == value and pixel.b == value)
    }

    let gray: [1] Jp2.OutputPlane = [planes[0]]
    var grayImage = Image.create(Width, 1, .Gray8)
    expect Jp2.writeReconstructedTile(ref grayImage, gray, .None, 0, 0, Width, 1)
    for x in Width
    {
        Swag.require(grayImage.pixelColor(cast(s32, x), 0).r == Expected[x % Expected.count])
    }

    var alpha: [Width] f32
    for x in Width
    {
        alpha[x] = Luma[(x + 1) % Luma.count]
    }

    let four: [4] Jp2.OutputPlane = [planes[0], planes[1], planes[2], {samples97: alpha, precision: 8}]
    var rgba = Image.create(Width, 1, .RGBA8)
    expect Jp2.writeReconstructedTile(ref rgba, four, .Irreversible, 0, 0, Width, 1)
    for x in Width
    {
        let color = image.pixelColor(cast(s32, x), 0)
        let pixel = rgba.pixelColor(cast(s32, x), 0)
        Swag.require(pixel.r == color.r and pixel.g == color.g and pixel.b == color.b)
        Swag.require(pixel.a == Expected[(x + 1) % Expected.count])
    }

    var error: Swag.Error
    discard catch Jp2.writeReconstructedTile(ref image, planes, .Reversible, 0, 0, Width, 1) into error
    Swag.require(error.value() is UnsupportedFormatError)
}

#test
{
    const Width = 33
    var y, cb, cr: [Width] s32
    cb[17] = Swag.S32.Min
    cr[17] = Swag.S32.Max
    let planes: [3] Jp2.OutputPlane = [
        {samples53: y,  precision: 8},
        {samples53: cb, precision: 8},
        {samples53: cr, precision: 8}]
    var image = Image.create(Width, 1, .RGB8)
    expect Jp2.writeReconstructedTile(ref image, planes, .Reversible, 0, 0, Width, 1)
    let overflow = image.pixelColor(17, 0)
    Swag.require(overflow.r == 255 and overflow.g == 129 and overflow.b == 0)
    let before = image.pixelColor(16, 0)
    let after  = image.pixelColor(18, 0)
    Swag.require(before.r == 128 and before.g == 128 and before.b == 128)
    Swag.require(before == after)
}

#test
{
    const Gray:  [2] s32 = [-8, 0]
    const Alpha: [2] f32 = [32767, -32768]
    let planes: [2] Jp2.OutputPlane = [
        {samples53: Gray,  precision: 4},
        {samples97: Alpha, precision: 16}]
    var image = Image.create(1, 2, expect Jp2.outputFormat(planes))
    Swag.require(image.pixelFormat == .GrayAlpha16)
    expect Jp2.writeReconstructedTile(ref image, planes, .None, 0, 0, 1, 2)
    let pixels = cast([*] const u16, image.pixels.storage())

    // Pixel buffers are stored with the bottom row first.
    Swag.require(pixels[0] == 34952 and pixels[1] == 0)
    Swag.require(pixels[2] == 0 and pixels[3] == 65535)
}

#test
{
    const Steps: [3] u8 = [0x41, 0x4C, 0]
    let quantization = expect Jp2.readQuantization(Steps)
    let ll           = expect Jp2.bandQuantization(ref quantization, 0, 8)
    let hl           = expect Jp2.bandQuantization(ref quantization, 1, 8)
    let hh           = expect Jp2.bandQuantization(ref quantization, 3, 8)
    let next         = expect Jp2.bandQuantization(ref quantization, 4, 8)
    Swag.require(ll.magnitudeBits == 10 and ll.halfStep == 0.375)
    Swag.require(hl.magnitudeBits == 10 and hl.halfStep == 0.75)
    Swag.require(hh.magnitudeBits == 10 and hh.halfStep == 1.5)
    Swag.require(next.magnitudeBits == 9 and next.halfStep == 1.5)

    const Source: [4] s32 = [-7, 5, 11, -9]
    var integers: [6] s32
    var reals:    [6] f32
    expect Jp2.storeQuantized53(integers, 3, Source, 2, 2)
    expect Jp2.storeQuantized97(reals, 3, Source, 2, 2, ll)
    Swag.require(integers[0] == -3 and
                 integers[1] == 2 and
                 integers[2] == 0 and
                 integers[3] == 5 and
                 integers[4] == -4)
    Swag.require(reals[0] == -2.625 and
                 reals[1] == 1.875 and
                 reals[2] == 0 and
                 reals[3] == 4.125 and
                 reals[4] == -3.375)
}

// Workers write separate rows of a large tile.
#test
{
    const Width  = 331
    const Height = 257
    var samples: [3] Array!{s32}
    for ref plane, c in samples
    {
        plane.resize(Width * Height)
        for ref value, i in plane
        {
            deref value = cast(s32, (i * (7 + 2 * c)) % 256) - 128
        }
    }

    let planes: [3] Jp2.OutputPlane = [
        {samples53: samples[0].toSlice(), precision: 8},
        {samples53: samples[1].toSlice(), precision: 8},
        {samples53: samples[2].toSlice(), precision: 8}]
    let format = expect Jp2.outputFormat(planes)
    var serial = Image.create(Width, Height, format)
    var shared = Image.create(Width, Height, format)
    expect Jp2.writeReconstructedTile(ref serial, planes, .Reversible, 0, 0, Width, Height)
    expect Jp2.writeReconstructedTile(ref shared, planes, .Reversible, 0, 0, Width, Height, useWorkers: true)
    Swag.require(Slice.equals(serial.pixels.toSlice(), shared.pixels.toSlice()))
}
