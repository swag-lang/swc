#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core

const CopyRectCount = 8192
internal const CopyRectWidth  = 256
internal const CopyRectHeight = 256

internal func paintCopyRectScene(painter: *Painter)
    where ends painter
    where ends painter.commandBuffer
{
    painter.begin()
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Argb.Black)
    for shape in CopyRectCount
    {
        let x     = cast(f32, (shape % 32) * 8)
        let y     = cast(f32, ((shape / 32) % 32) * 8)
        let color = Color.fromArgb(cast(u8, (shape * 19) % 256),
                                   cast(u8, (shape * 37 + 11) % 256),
                                   cast(u8, (shape * 53 + 17) % 256),
                                   cast(u8, (shape * 71 + 23) % 256))
        painter.fillRect(x, y, 8, 8, color)
    }

    painter.end()
}

#[Swag.TestTag("functional.pixel.copy.simple.parity")]
#test
{
    var painter: Painter
    paintCopyRectScene(ref painter)
    var image = renderCpu(CopyRectWidth, CopyRectHeight, ref painter)
    Swag.require(image.isValid())
    Swag.require(hashImage(ref image) == 3060326535016842021_u64,
                 "Copy rectangle CPU pixels changed")
    Console.println("copy-simple checksum=", hashImage(ref image))
}
