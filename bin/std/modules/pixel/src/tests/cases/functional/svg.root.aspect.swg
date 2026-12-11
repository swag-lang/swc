#global if #command == Swag.CompilerCommand.Test

using Swag, Core

// A square view box with a nonzero origin fits the authored wide viewport.
#test
{
    const Ink = 0xFF2468AC_u32
    var cpu:      RenderCpu
    let renderer: IRenderer = ref cpu
    renderer.init()
    defer renderer.end()

    for mode in ["meet", "slice", "none"]
    {
        let fileName = Format.toString("svg.root.aspect.%.svg", mode)
        let source   = expect File.readAllText(getTestFixturePath(fileName.toString()))
        for preferScanFills in [false, true]
        {
            let drawing = expect Svg.Drawing.parse(source.toString(), {preferScanFills: preferScanFills})
            Swag.require(drawing.naturalSize() == Math.Vector2{96, 48})
            Swag.require(drawing.width == 48 and drawing.height == 48)
            let image = drawing.rasterize(96, 48, 1)
            let tiled = drawing.rasterizeWithSampleTileSide(renderer, 96, 48, 2, 34, ref cpu)
            Swag.require(image.isValid() and tiled.isValid())
            for y in 48
            {
                for x in 96
                {
                    var inked: bool
                    switch mode
                    {
                    case "meet":
                        inked = (x >= 24 and x < 36 and y < 12) or
                                (x >= 54 and x < 66 and y >= 32 and y < 44)

                    case "slice":
                        inked = x >= 60 and x < 84 and y >= 16 and y < 40

                    case "none":
                        inked = (x < 24 and y < 12) or
                                (x >= 60 and x < 84 and y >= 32 and y < 44)
                    }

                    let color = image.pixelColor(x, y)
                    Swag.require(inked ? color.argb == Ink : color.a == 0)
                    let sample = tiled.pixelColor(x, y)
                    Swag.require(inked ? sample.argb == Ink : sample.a == 0)
                }
            }
        }
    }
}

// A viewport with the same authored proportions still allows width-scaled cropping.
#test
{
    const Source = "<svg width='32' height='32' viewBox='0 0 32 32'><rect width='32' height='32'/></svg>"
    let drawing = expect Svg.Drawing.parse(Source)
    let image   = drawing.rasterize(64, 16, 1)
    Swag.require(image.pixelColor(4, 8).a == 255)
    Swag.require(image.pixelColor(60, 8).a == 255)
}
