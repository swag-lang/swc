#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Errors

#test
{
    const Y: [15] s32 = [40, 40, 40, 40, 40, 40, 40, 40, 40, 40, 40, 40, 40, 40, 40]
    const U: [2] s32  = [0, 20]
    const V: [2] s32  = [0, 30]
    const A: [15] s32 = [-128, -100, -80, -60, -40, -20, 0, 20, 40, 60, 80, 100, 110, 120, 127]
    let planes: [4] Jp2.SyccPlane = [
        {{samples53: Y, precision: 8}, 1, 3, 5, 3, 1, 1},
        {{samples53: U, precision: 8}, 1, 2, 2, 1, 2, 2},
        {{samples53: V, precision: 8}, 1, 2, 2, 1, 2, 2},
        {{samples53: A, precision: 8}, 1, 3, 5, 3, 1, 1}]
    var image = Image.create(5, 3, .RGBA8)
    expect Jp2.writeSyccImage(&image, planes, 1, 3)
    for y in 3_s32
    {
        for x in 5_s32
        {
            let p = image.pixelColor(x, y)
            Swag.require(p.a == A[y * 5 + x] + 128)
            if not x or not y
            {
                Swag.require(p.r == 0 and p.g == 255 and p.b == 0)
            }
            else if x < 3
            {
                Swag.require(p.r == 168 and p.g == 168 and p.b == 168)
            }
            else
            {
                Swag.require(p.r == 210 and p.g == 140 and p.b == 203)
            }
        }
    }
}

#test
{
    const Y: [3] f32 = [-0.5, 1.5, 32767]
    const U: [3] f32 = [0, 0, -32768]
    const V: [3] f32 = [0, 0, -32768]
    const A: [3] s32 = [-128, 0, 127]
    let planes: [4] Jp2.SyccPlane = [
        {{samples97: Y, precision: 16}, 4, 7, 3, 1, 1, 1},
        {{samples97: U, precision: 16}, 4, 7, 3, 1, 1, 1},
        {{samples97: V, precision: 16}, 4, 7, 3, 1, 1, 1},
        {{samples53: A, precision: 8},  4, 7, 3, 1, 1, 1}]
    var image = Image.create(3, 1, .RGBA16)
    expect Jp2.writeSyccImage(&image, planes, 4, 7)
    let pixels = cast(const [*] u16, image.pixels.storage())
    Swag.require(pixels[0] == 32768 and pixels[1] == 32768 and pixels[2] == 32768 and pixels[3] == 0)
    Swag.require(pixels[4] == 32770 and pixels[5] == 32770 and pixels[6] == 32770 and pixels[7] == 32896)
    Swag.require(pixels[8] == 19595 and pixels[9] == 65535 and pixels[10] == 7471 and pixels[11] == 65535)
}

#test
{
    const Y: [2] s32 = [64, -64]
    var planes: [3] Jp2.SyccPlane = [
        {{samples53: Y, precision: 8}, 11, 6, 1, 2, 1, 1},
        {{precision: 8},               6,  6, 0, 2, 2, 1},
        {{precision: 8},               6,  6, 0, 2, 2, 1}]
    var image = Image.create(1, 2, .RGB8)
    expect Jp2.writeSyccImage(&image, planes, 11, 6)
    let first  = image.pixelColor(0, 0)
    let second = image.pixelColor(0, 1)
    Swag.require(first.r == 13 and first.g == 255 and first.b == 0)
    Swag.require(second.r == 0 and second.g == 199 and second.b == 0)

    planes[1].x0 = 5
    var outcome: Swag.Error
    discard catch Jp2.writeSyccImage(&image, planes, 11, 6) as outcome
    Swag.require(outcome.value() is InvalidFormatError)
    planes[1].x0 = 6
    planes[0].plane.samples53 = Y[until 1]
    discard catch Jp2.writeSyccImage(&image, planes, 11, 6) as outcome
    Swag.require(outcome.value() is InvalidFormatError)
}

#test
{
    const Width          = 19
    const Luma:  [4] f32 = [-2.5, -0.5, 0.5, 1.5]
    const Green: [4] u8  = [250, 252, 252, 254]
    var y, cb, cr: [Width] f32
    for x in Width
    {
        y[x]  = Luma[x % Luma.count]
        cb[x] = -128
        cr[x] = -112
    }

    let planes: [3] Jp2.SyccPlane = [
        {{samples97: y, precision: 8},  3, 5, Width, 1, 1, 1},
        {{samples97: cb, precision: 8}, 3, 5, Width, 1, 1, 1},
        {{samples97: cr, precision: 8}, 3, 5, Width, 1, 1, 1}]
    var image = Image.create(Width, 1, .RGB8)
    expect Jp2.writeSyccImage(&image, planes, 3, 5)
    for x in Width
    {
        let pixel = image.pixelColor(cast(s32, x), 0)
        Swag.require(pixel.r == 0 and pixel.g == Green[x % Green.count] and pixel.b == 0)
    }
}
