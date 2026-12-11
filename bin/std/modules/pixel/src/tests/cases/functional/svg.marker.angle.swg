#global if #command == Swag.CompilerCommand.Test

using Swag, Core

// Fixed marker angles expressed in degrees, gradians, radians or turns have the same placement.
#test
{
    let source   = expect File.readAllText(getTestFixturePath("svg.marker.angle.svg"))
    let control  = expect File.readAllText(getTestFixturePath("svg.marker.angle.control.svg"))
    let drawing  = expect Svg.Drawing.parse(source)
    let expected = expect Svg.Drawing.parse(control)
    let image    = drawing.rasterize(60, 125, 1)
    let baseline = expected.rasterize(60, 125, 1)

    for i in 5
    {
        Swag.require(image.pixelColor(37, 17 + cast(s32, i) * 20) == Color.fromRgb(255, 0, 0))
    }

    Swag.require(image.pixelColor(42, 107) == Color.fromRgb(255, 0, 0))
    Swag.require(Memory.compare(image.pixels.storage(), baseline.pixels.storage(), image.byteCount) == 0)
}
