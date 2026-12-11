#global if #command == Swag.CompilerCommand.Test

using Swag, Core

// The processing instruction ends at '?>', including when its data looks like SVG markup.
#test
{
    let source  = expect File.readAllText(getTestFixturePath("svg.xml.instruction.svg"))
    let size    = expect Svg.parseImageSize(source)
    let drawing = expect Svg.Drawing.parse(source)
    Swag.require(size == Math.Vector2{25, 12} and drawing.naturalSize() == size)

    let image = drawing.rasterize(25, 12, 1)
    Swag.require(image.pixelColor(5, 5) == Color.fromRgb(0, 0, 255))
    Swag.require(image.pixelColor(18, 5).a == 0)
}

// Comments and instructions leave continuous character data in a text run or tspan.
#test
{
    let fontPath = getTestFixturePath("segoe-ui.ttf")
    let options  = Svg.ParseOptions{fontFileName: fontPath.toString()}
    let source   = expect File.readAllText(getTestFixturePath("svg.xml.inline.svg"))
    let control  = expect File.readAllText(getTestFixturePath("svg.xml.inline.control.svg"))
    let drawing  = expect Svg.Drawing.parse(source, options)
    let expected = expect Svg.Drawing.parse(control, options)
    let image    = drawing.rasterize(200, 36, 1)
    let baseline = expected.rasterize(200, 36, 1)

    Swag.require(Memory.compare(image.pixels.storage(), baseline.pixels.storage(), image.byteCount) == 0)
}
