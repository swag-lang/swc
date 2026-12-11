#global if #command == Swag.CompilerCommand.Test

using Swag, Core

// Each initial position reaches the first glyph once, through either the parent or its span.
#test
{
    let fontPath = getTestFixturePath("segoe-ui.ttf")
    let options  = Svg.ParseOptions{fontFileName: fontPath.toString()}
    let source   = expect File.readAllText(getTestFixturePath("svg.text.initial-tspan.svg"))
    let control  = expect File.readAllText(getTestFixturePath("svg.text.initial-tspan.control.svg"))
    let drawing  = expect Svg.Drawing.parse(source, options)
    let expected = expect Svg.Drawing.parse(control, options)
    let image    = drawing.rasterize(160, 100, 1)
    let baseline = expected.rasterize(160, 100, 1)

    Swag.require(Memory.compare(image.pixels.storage(), baseline.pixels.storage(), image.byteCount) == 0)
}
