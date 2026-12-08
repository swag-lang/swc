#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// Subpaths of one stroke share its opacity. Separate elements blend in paint order.
#test
{
    const Source = #raw """
        <svg width="112" height="88">
          <g stroke="black" stroke-width="6" stroke-opacity=".5" stroke-linecap="round" fill="none">
            <path d="M24 24H72 M24 24H72"/>
            <path d="M24 48H72"/>
            <path d="M24 48H72"/>
            <path d="M1.13 59.79 L94.125 71.2 M2.81 71.13 L96.62 58.7"/>
          </g>
        </svg>
        """
    let drawing = expect Svg.Drawing.parse(Source, {preferScanFills: true})
    let whole   = drawing.rasterizeRegion(0, 0, 168, 132, 1.5)
    let region  = drawing.rasterizeRegion(55, 30, 59, 80, 1.5)
    Swag.require(whole.isValid() and region.isValid())
    Swag.require(Math.abs(cast(s32, whole.pixelColor(60, 36).a) - 128) <= 1)
    Swag.require(Math.abs(cast(s32, whole.pixelColor(60, 72).a) - 192) <= 1)
    for y in region.height
    {
        for x in region.width
        {
            Swag.require(region.pixelColor(x, y) == whole.pixelColor(x + 55, y + 30))
        }
    }
}

// Tiled monochrome masks preserve CPU coverage at every supersampling factor.
#test
{
    var cpu: RenderCpu
    cpu.begin(91, 75)
    let renderer: IRenderer = ref cpu
    defer renderer.end()
    assertSvgMaskRaster(renderer, 64, "white")
    assertSvgMaskRaster(renderer, 64, "black")
}

// CPU target access preserves both mattes at clipped overlaps and partial edge tiles.
#test
{
    const Source = #raw """
        <svg width="91" height="73">
          <defs>
            <clipPath id="c"><ellipse cx="49" cy="34" rx="44" ry="29"/></clipPath>
            <linearGradient id="ink">
              <stop offset="0" stop-color="#e45428" stop-opacity=".5"/>
              <stop offset="1" stop-color="#2164ac"/>
            </linearGradient>
          </defs>
          <g clip-path="url(#c)">
            <rect x="7.5" y="4.25" width="81" height="68" fill="url(#ink)"/>
            <path d="M6 42L82 21L40 62L65 7" fill="none" stroke="#92246d"
                  stroke-width="7" stroke-opacity=".63" stroke-linejoin="round"/>
            <path d="M25 18Q73 4 79 48" fill="none" stroke="url(#ink)"
                  stroke-width="4" stroke-opacity=".47"/>
          </g>
          <rect x="67" y="46" width="24" height="27" fill="#407649" opacity=".4"/>
        </svg>
        """
    var cpu:      RenderCpu
    let renderer: IRenderer = ref cpu
    renderer.init()
    defer renderer.end()

    for samples in [1_u8, 2, 4, 8]
    {
        let drawing   = expect Svg.Drawing.parse(Source)
        let reference = expect Svg.Drawing.parse(Source)
        let direct    = drawing.rasterizeWithSampleTileSide(renderer, 91, 73, samples, 32, ref cpu)
        let readback  = reference.rasterizeWithSampleTileSide(renderer, 91, 73, samples, 32)
        Swag.require(direct.isValid() and readback.isValid())
        Swag.require(direct.pixelColor(0, 0).a == 0)
        if samples <= 2
        {
            Swag.require(direct.pixelColor(89, 72).a == 102)
        }

        for byte, index in direct.pixels
        {
            Swag.require(byte == readback.pixels[index], Format.toString("SVG matte sample count %, byte %, got %, expected %.", samples, index, byte, readback.pixels[index]))
        }
    }
}

// An intersected clip must remain visible in every raster tile, including tiles whose origin
// lies beyond the generated contour's first vertex.
#test
{
    let drawing = expect Svg.Drawing.parse("<svg width='96' height='96'><rect width='96' height='96' fill='white'/><defs><clipPath id='outer'><rect x='4' y='4' width='88' height='88'/></clipPath><clipPath id='inner'><circle cx='48' cy='48' r='40'/></clipPath></defs><g clip-path='url(#outer)'><g clip-path='url(#inner)'><rect width='48' height='96' fill='#204060'/><rect x='48' width='48' height='96' fill='#806040'/></g></g></svg>")
    var cpu:      RenderCpu
    let renderer: IRenderer = ref cpu
    cpu.begin(96, 96)
    defer renderer.end()
    let tiled = drawing.rasterizeWithSampleTileSide(renderer, 96, 96, 2, 64)
    let whole = drawing.rasterize(renderer, 96, 96, 2)
    Swag.require(tiled.pixelColor(24, 48).argb == 0xFF204060)
    Swag.require(tiled.pixelColor(72, 48).argb == 0xFF806040)
    Swag.require(tiled.pixelColor(48, 24).argb == 0xFF806040)
    Swag.require(tiled.pixelColor(48, 72).argb == 0xFF806040)
    for value, index in tiled.pixels
    {
        Swag.require(Math.abs(cast(s32, value) - cast(s32, whole.pixels[index])) <= 1)
    }
}

// An ancestor clip intersects the descendant's own clip instead of replacing it.
#test
{
    let drawing = expect Svg.Drawing.parse("<svg width='40' height='40'><rect width='40' height='40' fill='white'/><defs><clipPath id='outer'><rect x='2' y='2' width='36' height='36'/></clipPath><clipPath id='inner'><circle cx='20' cy='20' r='8'/></clipPath></defs><g clip-path='url(#outer)'><g clip-path='url(#inner)'><rect width='40' height='40' fill='green' transform='rotate(25 20 20)'/></g></g></svg>")
    let image   = drawing.rasterize(40, 40, 2)
    Swag.require(image.pixelColor(5, 20).argb == 0xFFFFFFFF)
    Swag.require(image.pixelColor(20, 20).argb == 0xFF008000)
}

// Both clips constrain the result, and disjoint clips leave no coverage.
#test
{
    for outer in ["<rect width='20' height='40'/>", "<rect width='4' height='40'/>"]
    {
        let source  = Format.toString("<svg width='40' height='40'><defs><clipPath id='outer'>%</clipPath><clipPath id='inner'><circle cx='20' cy='20' r='8'/></clipPath></defs><g clip-path='url(#outer)'><rect width='40' height='40' fill='red' clip-path='url(#inner)'/></g></svg>", outer)
        let drawing = expect Svg.Drawing.parse(source.toString())
        let image   = drawing.rasterize(40, 40, 2)
        Swag.require(image.pixelColor(24, 20).a == 0)
        Swag.require(image.pixelColor(2, 20).a == 0)
        Swag.require(image.pixelColor(16, 20).a == (outer == "<rect width='20' height='40'/>" ? 255 : 0))
    }
}

// Authored opacity must affect colors once, including when a stroke needs alpha scratch.
#test
{
    let drawing = expect Svg.Drawing.parse("<svg width='32' height='24'><rect width='32' height='24' fill='white'/><rect x='4' y='4' width='24' height='16' fill='#204060' fill-opacity='0.25'/><path d='M1 1H3' fill='none' stroke='black'/></svg>")
    for samples in [1_u8, 2_u8, 4_u8]
    {
        let image = drawing.rasterize(32, 24, samples)
        let color = image.pixelColor(16, 12)
        Swag.require(Math.abs(cast(s32, color.r) - 199) <= 2)
        Swag.require(Math.abs(cast(s32, color.g) - 207) <= 2)
        Swag.require(Math.abs(cast(s32, color.b) - 215) <= 2)
        Swag.require(color.a == 255)
    }
}

// The exported image holds straight RGB and source-over coverage, not the maximum shape alpha.
#test
{
    let drawing = expect Svg.Drawing.parse("<svg width='24' height='16'><rect x='2' y='2' width='14' height='12' fill='red' fill-opacity='0.5'/><rect x='8' y='2' width='14' height='12' fill='blue' fill-opacity='0.5'/></svg>")
    let image   = drawing.rasterize(24, 16, 2)
    let single  = image.pixelColor(4, 8)
    Swag.require(single.r >= 253 and single.g == 0 and single.b == 0)
    Swag.require(Math.abs(cast(s32, single.a) - 128) <= 2)
    let overlap = image.pixelColor(12, 8)
    Swag.require(Math.abs(cast(s32, overlap.a) - 192) <= 2)
    Swag.require(Math.abs(cast(s32, overlap.r) - 85) <= 3)
    Swag.require(Math.abs(cast(s32, overlap.b) - 170) <= 3)
    Swag.require(image.pixelColor(0, 0).a == 0)
}

// Rotated content cannot contribute coverage outside its clip, or the hidden rectangle reappears.
#test
{
    let drawing = expect Svg.Drawing.parse("<svg width='32' height='32'><defs><clipPath id='c'><circle cx='16' cy='16' r='8'/></clipPath></defs><g clip-path='url(#c)'><rect x='3' y='3' width='26' height='26' transform='rotate(25 16 16)' fill='#806040' fill-opacity='0.3'/></g><path d='M15 15H17' stroke='red'/></svg>")
    let image   = drawing.rasterize(32, 32, 2)
    Swag.require(image.pixelColor(5, 5).a == 0)
    Swag.require(image.pixelColor(5, 16).a == 0)
    Swag.require(Math.abs(cast(s32, image.pixelColor(16, 20).a) - 77) <= 2)
}
