#global if #command == Swag.CompilerCommand.Test

using Swag, Core

// Closing tag spellings inside a CSS selector and property stay within the stylesheet's CDATA.
#test
{
    let source   = expect File.readAllText(getTestFixturePath("svg.style.cdata.svg"))
    let control  = expect File.readAllText(getTestFixturePath("svg.style.cdata.control.svg"))
    let drawing  = expect Svg.Drawing.parse(source)
    let expected = expect Svg.Drawing.parse(control)
    let image    = drawing.rasterize(64, 16, 1)
    let baseline = expected.rasterize(64, 16, 1)

    Swag.require(image.pixelColor(4, 8) == Color.fromRgb(255, 0, 0))
    Swag.require(image.pixelColor(20, 8) == Color.fromRgb(0, 255, 0))
    Swag.require(image.pixelColor(36, 8) == Color.fromRgb(0, 0, 255))
    Swag.require(image.pixelColor(52, 8).a == 0)
    Swag.require(Memory.compare(image.pixels.storage(), baseline.pixels.storage(), image.byteCount) == 0)
}

// A closing style tag inside an unterminated CDATA section cannot close the element.
#test
{
    const Source = #stringof("<svg width='16' height='16'><style><![CDATA[ .rule { fill:red; }",
                             "</style><rect width='16' height='16'/></svg>")
    var error: Swag.Error
    discard catch Svg.Drawing.parse(Source) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}
