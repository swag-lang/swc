#global #[Swag.StrictSafety]
#global internal

using Swag, Core

// Renders `source` on a square of `side` pixels and returns the bounds and the count of its mostly opaque pixels.
func svgInkBounds(source: string, side = 100_s32)->struct { minX, minY, maxX, maxY: s32, area: s32 }
    where waits
    where ends any LinePath.polygon.points
    where ends any LinePathList.paths
{
    var result: #returntype
    result.minX = side
    result.minY = side
    result.maxX = -1
    result.maxY = -1

    let drawing = expect Svg.Drawing.parse(source)
    let image   = drawing.rasterize(side, side, 2)
    for y in side
    {
        for x in side where image.pixelColor(x, y).a >= 128
        {
            result.area += 1
            result.minX = Math.min(result.minX, x)
            result.minY = Math.min(result.minY, y)
            result.maxX = Math.max(result.maxX, x)
            result.maxY = Math.max(result.maxY, y)
        }
    }

    return result
}

struct ExpectedPixel
{
    x, y: s32
    argb: u32
}

// Compares pixels, multiplied by their opacity, with the values Chromium paints.
func requirePixels(source: string, width, height: s32, pixels: [..] const ExpectedPixel)
    where waits
    where ends any LinePath.polygon.points
    where ends any LinePathList.paths
{
    func isNear(value, alpha, expected, expectedAlpha: u8)->bool => Math.abs(cast(s32, value) * alpha - cast(s32, expected) * expectedAlpha) <= 3 * 255

    let drawing = expect Svg.Drawing.parse(source)
    let image   = drawing.rasterize(width, height, 1)
    for expected in pixels
    {
        let actual = image.pixelColor(expected.x, expected.y)
        let wanted = Color.fromArgb(expected.argb)
        Swag.require(Math.abs(cast(s32, actual.a) - wanted.a) <= 2 and
                     isNear(actual.r, actual.a, wanted.r, wanted.a) and
                     isNear(actual.g, actual.a, wanted.g, wanted.a) and
                     isNear(actual.b, actual.a, wanted.b, wanted.a),
                     Format.toString("pixel %, % is % instead of %", expected.x, expected.y, actual, wanted).toString())
    }
}
