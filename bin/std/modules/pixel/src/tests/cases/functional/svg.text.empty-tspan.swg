#global if #command == Swag.CompilerCommand.Test

using Swag, Core

// An empty span has no characters whose placement or paint it can change.
#test
{
    let fontPath = getTestFixturePath("segoe-ui.ttf")
    let options  = Svg.ParseOptions{fontFileName: fontPath.toString()}
    let source   = expect File.readAllText(getTestFixturePath("svg.text.empty-tspan.svg"))
    let control  = expect File.readAllText(getTestFixturePath("svg.text.empty-tspan.control.svg"))
    let drawing  = expect Svg.Drawing.parse(source, options)
    let expected = expect Svg.Drawing.parse(control, options)
    let image    = drawing.rasterize(160, 70, 1)
    let baseline = expected.rasterize(160, 70, 1)

    Swag.require(Memory.compare(image.pixels.storage(), baseline.pixels.storage(), image.byteCount) == 0)
}
