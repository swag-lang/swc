#global #[Swag.StrictSafety]
using Swag, Core

// Command-stream goldens for the renderer configuration a drawing asks for: blending, color
// masks, texture sampling, overlap-safe stroking and custom shaders. None of it changes the
// geometry, so these goldens are the contract between the painter and the renderer.
// See [[Testing.assertGolden]].

// Every blending mode in order, each separating two fills. A mode that stopped being emitted, or
// that started coalescing with its neighbor, shows up as a missing line.
#[Swag.TestTag("golden")]
#test
{
    var painter: Painter
    painter.begin()
    painter.setBlendingMode(.Copy)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.setBlendingMode(.Alpha)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.setBlendingMode(.Add)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.setBlendingMode(.Sub)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.setBlendingMode(.SubDst)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.setBlendingMode(.Min)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.setBlendingMode(.Max)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.setBlendingMode(.DstIn)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.setBlendingMode(.Multiply)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.setBlendingMode(.Screen)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.setBlendingMode(.Overlay)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.setBlendingMode(.Darken)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.setBlendingMode(.Lighten)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.setBlendingMode(.ColorDodge)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.setBlendingMode(.ColorBurn)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.setBlendingMode(.HardLight)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.setBlendingMode(.SoftLight)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.setBlendingMode(.Difference)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.setBlendingMode(.Exclusion)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.setBlendingMode(.Hue)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.setBlendingMode(.Saturation)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.setBlendingMode(.Color)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.setBlendingMode(.Luminosity)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.end()
    Testing.assertGolden(ref painter, "blend.allmodes")
}

// Setting the same blending mode twice must collapse into a single command.
#[Swag.TestTag("golden")]
#test
{
    var painter: Painter
    painter.begin()
    painter.setBlendingMode(.Add)
    painter.setBlendingMode(.Add)
    painter.end()
    Testing.assertGolden(ref painter, "blend.redundant")
}

// The sampler mode travels with the brush, not with the painter state, so it has to reach
// BindTexture0 for a texture but never for a hatch (which is always sampled per pixel).
#[Swag.TestTag("golden")]
#test
{
    var painter: Painter
    let texture = makeTestTexture(7, 64, 32)

    painter.begin()
    painter.setInterpolationMode(.Linear)
    painter.drawTexture(0, 0, 64, 32, texture)
    painter.setInterpolationMode(.Pixel)
    painter.drawTexture(0, 40, 64, 32, texture)
    painter.end()
    Testing.assertGolden(ref painter, "blend.interpolation")
}

// A translucent thick stroke enters overlap-safe mode so that self-overlapping segments do not
// accumulate alpha. Losing the StartNoOverlap / StopNoOverlap pair is a visible regression on
// every dashed or joined translucent line.
#[Swag.TestTag("golden")]
#test
{
    var painter: Painter
    var path:    LinePath
    let pen = Pen.createSolid(Color.fromArgb(128_u8, Argb.Red), 8)

    path.start(10, 80)
    path.lineTo(50, 10)
    path.lineTo(90, 80)

    painter.begin()
    painter.drawPath(ref path, pen)
    painter.end()
    Testing.assertGolden(ref painter, "blend.nooverlap.translucent")
}

// An opaque, non-antialiased stroke needs no overlap pass at all.
#[Swag.TestTag("golden")]
#test
{
    var painter: Painter
    var path:    LinePath
    let pen = Pen.createSolid(Color.fromArgb(Argb.Red), 8)

    path.start(10, 80)
    path.lineTo(50, 10)
    path.lineTo(90, 80)

    painter.begin()
    painter.setAntialiased(false)
    painter.drawPath(ref path, pen)
    painter.end()
    Testing.assertGolden(ref painter, "blend.nooverlap.opaque")
}

#[Swag.TestTag("golden")]
#test
{
    var painter: Painter
    painter.begin()
    painter.setColorMask(true, false, false, true)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.setColorMask(false, true, false, false)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.end()
    Testing.assertGolden(ref painter, "blend.colormask.channels")
}
