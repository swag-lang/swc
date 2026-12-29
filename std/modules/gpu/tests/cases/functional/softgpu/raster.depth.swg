#global namespace SoftGpu
#global #[Swag.StrictSafety]

using Swag, Core

// A nearer triangle drawn later wins under Less, a farther one loses, and depth is written.
#test
{
    var color       = MemoryAttachment.create(8, 8, 1)
    var depth       = depthTarget(8, 1)
    var attachments = colorAndDepth(ref color, ref depth)
    var state: RasterState
    state.depthTest  = true
    state.depthWrite = true

    var runner = SolidRunner{color: {1, 0, 0, 1}}
    drawChecked(ref state, rectangle(8, 0, 0, 8, 8, 0.5), ref attachments, ref runner)
    Swag.require(red(ref color, 4, 4) == 1)
    Swag.require(depth.depths[depth.slot(4, 4, 0)] == 0.5)

    runner.color = Math.Vector4{0.25, 0, 0, 1}
    drawChecked(ref state, rectangle(8, 2, 2, 6, 6, 0.75), ref attachments, ref runner)
    Swag.require(red(ref color, 4, 4) == 1)
    Swag.require(depth.depths[depth.slot(4, 4, 0)] == 0.5)

    runner.color = Math.Vector4{0.5, 0, 0, 1}
    drawChecked(ref state, rectangle(8, 2, 2, 6, 6, 0.25), ref attachments, ref runner)
    Swag.require(red(ref color, 4, 4) == 0.5)
    Swag.require(red(ref color, 1, 1) == 1)
    Swag.require(depth.depths[depth.slot(4, 4, 0)] == 0.25)
    Swag.require(depth.depths[depth.slot(1, 1, 0)] == 0.5)
}

// Every compare operation against a stored depth of 0.5 and fragments in front, equal and behind.
#test
{
    const Fragments: [3] f32 = [0.25, 0.5, 0.75]

    // Rows: Never, Less, Equal, LessEqual, Greater, NotEqual, GreaterEqual, Always; columns: in front, equal, behind.
    const Expected: [8] [3] bool = [
        [false, false, false],
        [true, false, false],
        [false, true, false],
        [true, true, false],
        [false, false, true],
        [true, false, true],
        [false, true, true],
        [true, true, true]]

    const Ops: [8] Raster.CompareOp = [.Never, .Less, .Equal, .LessEqual, .Greater, .NotEqual, .GreaterEqual, .Always]
    for op in 8
    {
        for frag in 3
        {
            var color       = MemoryAttachment.create(2, 2, 1)
            var depth       = depthTarget(2, 1, 0.5)
            var attachments = colorAndDepth(ref color, ref depth)
            var state: RasterState
            state.depthTest    = true
            state.depthWrite   = true
            state.depthCompare = Ops[op]
            var runner = SolidRunner{color: {1, 0, 0, 1}}
            drawChecked(ref state, rectangle(2, 0, 0, 2, 2, Fragments[frag]), ref attachments, ref runner)
            let passed = red(ref color, 0, 0) == 1
            Swag.require(passed == Expected[op][frag])
            Swag.require(depth.depths[depth.slot(0, 0, 0)] == (passed ? Fragments[frag] : 0.5))
        }
    }
}

// Without depth writing the stored depth stays, and without the test every fragment is written.
#test
{
    var color       = MemoryAttachment.create(2, 2, 1)
    var depth       = depthTarget(2, 1, 0.5)
    var attachments = colorAndDepth(ref color, ref depth)
    var state: RasterState
    state.depthTest  = true
    state.depthWrite = false
    var runner = SolidRunner{color: {1, 0, 0, 1}}
    drawChecked(ref state, rectangle(2, 0, 0, 2, 2, 0.25), ref attachments, ref runner)
    Swag.require(red(ref color, 0, 0) == 1)
    Swag.require(depth.depths[depth.slot(0, 0, 0)] == 0.5)

    state.depthTest  = false
    state.depthWrite = true
    runner.color     = Math.Vector4{0.5, 0, 0, 1}
    drawChecked(ref state, rectangle(2, 0, 0, 2, 2, 0.75), ref attachments, ref runner)
    Swag.require(red(ref color, 0, 0) == 0.5)
    Swag.require(depth.depths[depth.slot(0, 0, 0)] == 0.5)
}

// An early depth test skips the shader for hidden quads; a shader that can discard runs first.
#test
{
    var color       = MemoryAttachment.create(8, 8, 1)
    var depth       = depthTarget(8, 1, 0.25)
    var attachments = colorAndDepth(ref color, ref depth)
    var state: RasterState
    state.depthTest  = true
    state.depthWrite = true

    var runner = SolidRunner{color: {1, 0, 0, 1}}
    drawChecked(ref state, rectangle(8, 0, 0, 8, 8, 0.5), ref attachments, ref runner)
    Swag.require(runner.quads == 0)

    state.shaderMayDiscard = true
    drawChecked(ref state, rectangle(8, 0, 0, 8, 8, 0.5), ref attachments, ref runner)

    // Sixteen quads, plus the four on the shared diagonal that both triangles reach.
    Swag.require(runner.quads == 20)
    Swag.require(red(ref color, 0, 0) == 0)
}

// A shader that discards writes neither color nor depth with a late test, but a forced early test already wrote depth.
#test
{
    var color       = MemoryAttachment.create(2, 2, 1)
    var depth       = depthTarget(2, 1)
    var attachments = colorAndDepth(ref color, ref depth)
    var state: RasterState
    state.depthTest        = true
    state.depthWrite       = true
    state.shaderMayDiscard = true
    var runner = SolidRunner{color: {1, 0, 0, 1}, discardOdd: true}
    drawChecked(ref state, rectangle(2, 0, 0, 2, 2, 0.5), ref attachments, ref runner)
    Swag.require(red(ref color, 0, 0) == 1)
    Swag.require(red(ref color, 1, 0) == 0)
    Swag.require(depth.depths[depth.slot(0, 0, 0)] == 0.5)
    Swag.require(depth.depths[depth.slot(1, 0, 0)] == 1)

    var forced            = depthTarget(2, 1)
    var forcedColor       = MemoryAttachment.create(2, 2, 1)
    var forcedAttachments = colorAndDepth(ref forcedColor, ref forced)
    state.earlyFragmentTests = true
    drawChecked(ref state, rectangle(2, 0, 0, 2, 2, 0.5), ref forcedAttachments, ref runner)
    Swag.require(red(ref forcedColor, 1, 0) == 0)
    Swag.require(forced.depths[forced.slot(1, 0, 0)] == 0.5)
}

// A shader that writes depth replaces the interpolated depth in the test and in the buffer.
#test
{
    var color       = MemoryAttachment.create(2, 2, 1)
    var depth       = depthTarget(2, 1, 0.5)
    var attachments = colorAndDepth(ref color, ref depth)
    var state: RasterState
    state.depthTest         = true
    state.depthWrite        = true
    state.shaderWritesDepth = true
    var runner = SolidRunner{color: {1, 0, 0, 1}, writeDepth: true, depth: 0.125}

    // The interpolated depth would fail against 0.5; the written one passes.
    drawChecked(ref state, rectangle(2, 0, 0, 2, 2, 0.75), ref attachments, ref runner)
    Swag.require(red(ref color, 0, 0) == 1)
    Swag.require(depth.depths[depth.slot(0, 0, 0)] == 0.125)
}

// Constant depth bias is measured in units of the smallest depth step of the triangle: 2^-24 at 0.5.
#test
{
    var color       = MemoryAttachment.create(2, 2, 1)
    var depth       = depthTarget(2, 1)
    var attachments = colorAndDepth(ref color, ref depth)
    var state: RasterState
    state.depthTest  = true
    state.depthWrite = true
    state.depthBias  = 2
    var runner = SolidRunner{color: {1, 0, 0, 1}}
    drawChecked(ref state, rectangle(2, 0, 0, 2, 2, 0.5), ref attachments, ref runner)
    Swag.require(depth.depths[depth.slot(0, 0, 0)] == 0.5 + 2.0 / 16777216.0)

    // The bias clamp limits the added value.
    var clamped            = depthTarget(2, 1)
    var clampedColor       = MemoryAttachment.create(2, 2, 1)
    var clampedAttachments = colorAndDepth(ref clampedColor, ref clamped)
    state.depthBiasClamp = 1.0 / 16777216.0
    drawChecked(ref state, rectangle(2, 0, 0, 2, 2, 0.5), ref clampedAttachments, ref runner)
    Swag.require(clamped.depths[clamped.slot(0, 0, 0)] == 0.5 + 1.0 / 16777216.0)
}

// Slope bias follows the larger depth change per pixel.
#test
{
    var color       = MemoryAttachment.create(8, 8, 1)
    var depth       = depthTarget(8, 1)
    var attachments = colorAndDepth(ref color, ref depth)
    var state: RasterState
    state.depthTest      = true
    state.depthWrite     = true
    state.depthBiasSlope = 2

    // Depth runs from 0 on the left to 1 on the right: 0.125 per pixel along x, none along y.
    var a      = pixelVertex(0, 0, 8, 0)
    var b      = pixelVertex(8, 0, 8, 1)
    var c      = pixelVertex(0, 8, 8, 0)
    var runner = SolidRunner{color: {1, 0, 0, 1}}
    drawChecked(ref state, [a, b, c], ref attachments, ref runner)

    // Pixel (0, 0) center: depth 0.5 / 8 = 0.0625, plus 2 * 0.125.
    Swag.require(depth.depths[depth.slot(0, 0, 0)] == 0.0625 + 0.25)
}

// Depth clamp keeps geometry beyond the near plane, with its depth clamped into the viewport range.
#test
{
    var color       = MemoryAttachment.create(2, 2, 1)
    var depth       = depthTarget(2, 1)
    var attachments = colorAndDepth(ref color, ref depth)
    var state: RasterState
    state.depthTest  = true
    state.depthWrite = true
    state.depthClamp = true
    var runner = SolidRunner{color: {1, 0, 0, 1}}
    drawChecked(ref state, rectangle(2, 0, 0, 2, 2, -0.5), ref attachments, ref runner)
    Swag.require(red(ref color, 0, 0) == 1)
    Swag.require(depth.depths[depth.slot(0, 0, 0)] == 0)

    // Without the clamp the same geometry is clipped away.
    var clipped = MemoryAttachment.create(2, 2, 1)
    var clippedAttachments = colorOnly(ref clipped)
    var plain: RasterState
    drawChecked(ref plain, rectangle(2, 0, 0, 2, 2, -0.5), ref clippedAttachments, ref runner)
    Swag.require(red(ref clipped, 0, 0) == 0)
}

// Clip depth from -1 to 1 maps -1 to the near plane, so the depth at z = 0 is half way.
#test
{
    var color       = MemoryAttachment.create(2, 2, 1)
    var depth       = depthTarget(2, 1)
    var attachments = colorAndDepth(ref color, ref depth)
    var state: RasterState
    state.depthTest  = true
    state.depthWrite = true
    state.clipDepth  = .NegativeOneToOne
    var runner = SolidRunner{color: {1, 0, 0, 1}}
    drawChecked(ref state, rectangle(2, 0, 0, 2, 2, 0), ref attachments, ref runner)
    Swag.require(depth.depths[depth.slot(0, 0, 0)] == 0.5)
    drawChecked(ref state, rectangle(2, 0, 0, 2, 2, -0.5), ref attachments, ref runner)
    Swag.require(depth.depths[depth.slot(0, 0, 0)] == 0.25)
}

// The viewport depth range scales the window depth.
#test
{
    var color       = MemoryAttachment.create(2, 2, 1)
    var depth       = depthTarget(2, 1)
    var attachments = colorAndDepth(ref color, ref depth)
    var state: RasterState
    state.depthTest         = true
    state.depthWrite        = true
    state.viewport.width    = 2
    state.viewport.height   = 2
    state.viewport.minDepth = 0.25
    state.viewport.maxDepth = 0.75
    var runner = SolidRunner{color: {1, 0, 0, 1}}
    drawChecked(ref state, rectangle(2, 0, 0, 2, 2, 0.5), ref attachments, ref runner)
    Swag.require(depth.depths[depth.slot(0, 0, 0)] == 0.5)
    drawChecked(ref state, rectangle(2, 0, 0, 2, 2, 1), ref attachments, ref runner)
    Swag.require(depth.depths[depth.slot(0, 0, 0)] == 0.5)
}

// Stencil: replace on pass, the compare mask and write mask, and the three failure paths.
#test
{
    var color       = MemoryAttachment.create(2, 2, 1)
    var depth       = depthTarget(2, 1, 0.5)
    var attachments = colorAndDepth(ref color, ref depth)
    var state: RasterState
    state.stencilTest            = true
    state.frontFace              = .Clockwise
    state.stencilFront.compare   = .Always
    state.stencilFront.passOp    = .Replace
    state.stencilFront.reference = 0x5A
    var runner = SolidRunner{color: {1, 0, 0, 1}}
    drawChecked(ref state, rectangle(2, 0, 0, 2, 2, 0.5), ref attachments, ref runner)
    Swag.require(depth.stencil[depth.slot(0, 0, 0)] == 0x5A)

    // Equal against the reference under a mask: only bits 0x0F are compared.
    state.stencilFront.compare     = .Equal
    state.stencilFront.compareMask = 0x0F
    state.stencilFront.reference   = 0xFA
    state.stencilFront.passOp      = .IncrementClamp
    state.stencilFront.writeMask   = 0xF0
    drawChecked(ref state, rectangle(2, 0, 0, 2, 2, 0.5), ref attachments, ref runner)

    // 0x5A + 1 = 0x5B, but only the high nibble is written: 0x5A.
    Swag.require(depth.stencil[depth.slot(0, 0, 0)] == 0x5A)

    // A failing stencil test applies failOp and draws nothing.
    state.stencilFront.compare   = .Never
    state.stencilFront.failOp    = .Zero
    state.stencilFront.writeMask = 0xFF
    var shaded = SolidRunner{color: {0.5, 0, 0, 1}}
    let before = red(ref color, 0, 0)
    drawChecked(ref state, rectangle(2, 0, 0, 2, 2, 0.5), ref attachments, ref shaded)
    Swag.require(depth.stencil[depth.slot(0, 0, 0)] == 0)
    Swag.require(red(ref color, 0, 0) == before)

    // A depth failure applies depthFailOp.
    state.stencilTest              = true
    state.depthTest                = true
    state.depthCompare             = .Less
    state.stencilFront.compare     = .Always
    state.stencilFront.compareMask = 0xFF
    state.stencilFront.depthFailOp = .Invert
    state.stencilFront.passOp      = .Replace
    state.stencilFront.reference   = 7
    drawChecked(ref state, rectangle(2, 0, 0, 2, 2, 0.75), ref attachments, ref shaded)
    Swag.require(depth.stencil[depth.slot(0, 0, 0)] == 0xFF)
}

// Back faces use the back stencil state.
#test
{
    var color       = MemoryAttachment.create(2, 2, 1)
    var depth       = depthTarget(2, 1)
    var attachments = colorAndDepth(ref color, ref depth)
    var state: RasterState
    state.stencilTest            = true
    state.stencilFront.passOp    = .Replace
    state.stencilFront.reference = 1
    state.stencilBack.passOp     = .Replace
    state.stencilBack.reference  = 2
    var runner = SolidRunner{color: {1, 0, 0, 1}}
    let quad   = rectangle(2, 0, 0, 2, 2, 0.5)

    // A rectangle wound top left, top right, bottom right goes clockwise on the screen: a back face
    // under the default counter-clockwise front.
    drawChecked(ref state, quad, ref attachments, ref runner)
    Swag.require(depth.stencil[depth.slot(0, 0, 0)] == 2)
    let reversed: [6] VertexOutput = [quad[0], quad[2], quad[1], quad[3], quad[5], quad[4]]
    drawChecked(ref state, reversed, ref attachments, ref runner)
    Swag.require(depth.stencil[depth.slot(0, 0, 0)] == 1)
}
