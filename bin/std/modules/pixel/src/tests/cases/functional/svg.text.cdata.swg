#global if #command == Swag.CompilerCommand.Test

using Swag, Core

// CDATA contributes literal characters to a continuous text run in either element.
#test
{
    let fontPath = getTestFixturePath("segoe-ui.ttf")
    let options  = Svg.ParseOptions{fontFileName: fontPath.toString()}
    let source   = expect File.readAllText(getTestFixturePath("svg.text.cdata.svg"))
    let control  = expect File.readAllText(getTestFixturePath("svg.text.cdata.control.svg"))
    let drawing  = expect Svg.Drawing.parse(source, options)
    let expected = expect Svg.Drawing.parse(control, options)
    let image    = drawing.rasterize(400, 44, 1)
    let baseline = expected.rasterize(400, 44, 1)

    Swag.require(Memory.compare(image.pixels.storage(), baseline.pixels.storage(), image.byteCount) == 0)
}

// An incomplete CDATA section is a format error in ordinary text and spans.
#test
{
    let fontPath = getTestFixturePath("segoe-ui.ttf")
    let options  = Svg.ParseOptions{fontFileName: fontPath.toString()}
    const Opening   = "<svg width='140' height='36'><text x='4' y='24' font-size='20' fill='white'>"
    const Truncated = "Prefix<![CDATA[ ]> <rect width='140' height='36' fill='red'/> ]]"
    for span in ["", "<tspan x='4' y='24'>"]
    {
        var source = String.from(Opening)
        source += span
        source += Truncated
        var error: Swag.Error
        discard catch Svg.Drawing.parse(source, options) into error
        Swag.require(error.value() is Errors.InvalidFormatError)
    }
}
