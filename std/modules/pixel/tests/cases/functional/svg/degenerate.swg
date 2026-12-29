#global #[Swag.StrictSafety]
#global private

using Core

// The sweep must not leave the contour when an edge crosses it next to aligned points.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='100' height='60'>\
        <path d='M14.76 6.078L13.551 22.398L5.126 28.961L77.985 41.907L7.106 52.45L6.142 52.483Z'/>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {40, 38, 0xFF000000},
        {20, 34, 0xFF000000},
        {9,  30, 0x00000000},
        {2,  2,  0x00000000},
        {30, 10, 0x00000000},
        {60, 20, 0x00000000},
        {90, 50, 0x00000000}]
    requirePixels(Source, 100, 60, Expected)
}

// Edges that turn back over nearly aligned points must not make the sweep flip them forever.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='180' height='200'>\
        <path transform='translate(-60,-960) scale(5)' fill-rule='evenodd' d='M16 216L16 214.667L17.333 214.667L18.667 214.667L18.667 213.333L20 212L20 197.333L18.667 196L18.667 194.667L17.333 194.667L16 194.667L26.667 194.667L32 194.667L34.667 197.333L36 198.667L37.333 205.333L37.333 209.333L36 212L33.333 214.667L29.333 216L26.667 216L16 216L24 196L24 212L25.333 213.333L25.333 214.667L26.667 214.667L29.333 213.333L30.667 212L32 209.333L32 205.333L30.667 198.667L28 196L24 196Z'/>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {80,  60,  0x00000000},
        {150, 160, 0x00000000},
        {60,  130, 0x00000000},
        {120, 90,  0xFF000000},
        {20,  20,  0x00000000}]
    requirePixels(Source, 180, 200, Expected)
}

// Letters that touch their neighbors stay filled beside a separate mark. The first point of each one lies in the next.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='70' height='40'>\
        <path d='M17 10V13H12V30H9V13H5V10H9V5L12 2H17V5L12 6V10ZM28 10V13H23V30H20V13H16V10H20V5L23 2H28V5L23 6V10ZM39 10V13H34V30H31V13H27V10H31V5L34 2H39V5L34 6V10ZM60 14L59 4H63L62 14Z'/>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {10, 20, 0xFF000000},
        {21, 20, 0xFF000000},
        {32, 20, 0xFF000000},
        {61, 8,  0xFF000000},
        {15, 20, 0x00000000}]
    requirePixels(Source, 70, 40, Expected)
}

// A view box can be so small that the soft edge of a shape has no width left in its space.
#test
{
    let drawing = expect Svg.Drawing.parse("<svg width='20' height='20' viewBox='0 0 1e-4 1e-4'><rect width='1' height='1'/></svg>")
    let image   = drawing.rasterize(20, 20, 1)
    Swag.require(image.pixelColor(5, 5).argb == 0xFF000000 and image.pixelColor(15, 15).argb == 0xFF000000)
}
