#global if #command == Swag.CompilerCommand.Test
#global private

using Core

internal const SvgFocalGradientProbe = """\
    <svg xmlns='http://www.w3.org/2000/svg' width='192' height='64'>\
      <defs>\
        <radialGradient id='inside' gradientUnits='userSpaceOnUse' cx='32' cy='32' r='20' fx='44'>\
          <stop stop-color='white'/><stop offset='1' stop-color='black'/>\
        </radialGradient>\
        <radialGradient id='edge' href='#inside' fx='52'/>\
        <radialGradient id='outside' href='#inside' fx='60'/>\
      </defs>\
      <rect width='64' height='64' fill='url(#inside)'/>\
      <g transform='translate(64)'><rect width='64' height='64' fill='url(#edge)'/></g>\
      <g transform='translate(128)'><rect width='64' height='64' fill='url(#outside)'/></g>\
    </svg>"""

internal const SvgFocalAffineProbe = """\
    <svg xmlns='http://www.w3.org/2000/svg' width='100' height='50'>\
      <defs><radialGradient id='g' cx='.5' cy='.4' r='.5' fx='.8'\
             gradientTransform='matrix(.6 .1 -.2 .8 .05 .1)'>\
        <stop stop-color='white'/><stop offset='1' stop-color='black'/>\
      </radialGradient></defs>\
      <rect width='100' height='50' fill='url(#g)'/>\
    </svg>"""

// Chromium 154 probes the near side, the tangent limit and the larger covering root.
#test
{
    let drawing = expect Svg.Drawing.parse(SvgFocalGradientProbe)
    let image   = drawing.rasterize(192, 64, 1)
    Swag.require(Math.abs(cast(s32, image.pixelColor(32, 32).r) - 163) <= 2)
    Swag.require(Math.abs(cast(s32, image.pixelColor(115, 32).r) - 249) <= 2)
    Swag.require(image.pixelColor(116, 32).a == 0)
    let outside = image.pixelColor(184, 32)
    Swag.require(outside.a == 255 and Math.abs(cast(s32, outside.r) - 143) <= 2)
    Swag.require(image.pixelColor(188, 32).a == 0 and image.pixelColor(181, 20).a == 0)
}

// Inherit a stated focal coordinate and default its other component to the final center.
#test
{
    const Source = """\
        <svg xmlns='http://www.w3.org/2000/svg' width='48' height='48'>\
        <defs>\
          <radialGradient id='base' gradientUnits='userSpaceOnUse' cx='18.5' cy='12.5' r='15' fx='25.5'>\
            <stop stop-color='white'/><stop offset='1' stop-color='black'/>\
          </radialGradient>\
          <radialGradient id='derived' href='#base' cy='30.5'/>\
        </defs><rect width='48' height='48' fill='url(#derived)'/></svg>"""

    let drawing = expect Svg.Drawing.parse(Source)
    let image   = drawing.rasterize(48, 48, 1)
    Swag.require(image.pixelColor(25, 30) == Color.fromArgb(Argb.White))
    Swag.require(image.pixelColor(18, 30).r < 220 and image.pixelColor(25, 12).r < 50)
}

// The focus follows both the authored affine transform and the object-bounds stretch.
#test
{
    let drawing = expect Svg.Drawing.parse(SvgFocalAffineProbe)
    let image   = drawing.rasterize(100, 50, 1)
    Swag.require(Math.abs(cast(s32, image.pixelColor(44, 24).r) - 248) <= 2)
    Swag.require(Math.abs(cast(s32, image.pixelColor(27, 23).r) - 162) <= 2)
}
