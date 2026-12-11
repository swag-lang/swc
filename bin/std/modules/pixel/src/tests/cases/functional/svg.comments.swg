#global if #command == Swag.CompilerCommand.Test

using Swag, Core

// The XML declaration, doctype and processing instruction leave the real SVG root visible.
#test
{
    let source  = expect File.readAllText(getTestFixturePath("svg.comments.prologue.svg"))
    let size    = expect Svg.parseImageSize(source)
    let drawing = expect Svg.Drawing.parse(source)
    Swag.require(size == Math.Vector2{23, 11} and drawing.naturalSize() == size)

    let image = drawing.rasterize(23, 11, 1)
    Swag.require(image.pixelColor(8, 4) == Color.fromRgb(0, 0, 255))
    Swag.require(image.pixelColor(0, 0).a == 0)
}

// Comments in element lists leave shapes, group boundaries, gradient stops and filters alone.
#test
{
    let source   = expect File.readAllText(getTestFixturePath("svg.comments.drawing.svg"))
    let control  = expect File.readAllText(getTestFixturePath("svg.comments.drawing.control.svg"))
    let drawing  = expect Svg.Drawing.parse(source)
    let expected = expect Svg.Drawing.parse(control)
    let image    = drawing.rasterize(64, 24, 1)
    let baseline = expected.rasterize(64, 24, 1)

    Swag.require(image.pixelColor(9, 8).a == 255 and image.pixelColor(38, 8).a == 255)
    Swag.require(image.pixelColor(52, 8).a == 0)
    Swag.require(Memory.compare(image.pixels.storage(), baseline.pixels.storage(), image.byteCount) == 0)
}

// A comment cut off before the real root cannot provide substitute dimensions.
#test
{
    const Source = "<!-- Hidden > <svg width='20' height='10'/>"
    var sizeError, drawingError: Swag.Error
    discard catch Svg.parseImageSize(Source) into sizeError
    discard catch Svg.Drawing.parse(Source) into drawingError
    Swag.require(sizeError.value() != null and drawingError.value() != null)
}
