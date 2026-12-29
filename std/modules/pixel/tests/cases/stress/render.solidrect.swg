#global #[Swag.StrictSafety]
using Swag, Core

// Large translucent rectangles preserve the exact RGB blend across serial and row-parallel rendering.
#[Swag.TestTag("stress")]
#test
{
    let savedWorkers = Swag.workerCount()
    defer Swag.setWorkerCount(savedWorkers)
    Swag.setWorkerCount(4)
    const Height = 1024
    const Narrow = 8
    const Wide   = 1024
    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Black))
    painter.setColorMaskColor()
    painter.fillRect(0, 0, cast(f32, Wide), cast(f32, Height), Color.fromArgb(128_u8, 240_u8, 80_u8, 16_u8))
    painter.end()

    let serial    = renderCpu(Narrow, Height, ref painter)
    let wideImage = renderCpu(Wide, Height, ref painter)
    let expected  = Color.fromArgb(255_u8, 120_u8, 40_u8, 8_u8)
    assertPixel(serial, 4, 4, expected)
    assertPixel(wideImage, 4, 4, expected)
    for y in Height
    {
        for x in Narrow
        {
            Swag.require(serial.pixelColor(x, y) == wideImage.pixelColor(x, y))
        }
    }
}
