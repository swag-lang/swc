#global internal

using Swag, Core

// Renders `source` on a square of `side` pixels and returns the bounds and the count of its mostly opaque pixels.
func svgInkBounds(source: string, side = 100_s32)->{ minX, minY, maxX, maxY: s32, area: s32 }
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
