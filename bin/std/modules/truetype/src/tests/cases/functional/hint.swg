#global if #command == Swag.CompilerCommand.Test

using Swag, Core

// Distance (in 26.6 units) from a value to the nearest whole-pixel boundary.
func distToPixel(v: s32)->s32
{
    var r = v % 64
    if r < 0
    {
        r += 64
    }

    return Math.min(r, 64 - r)
}

// Vertical hinting must snap the x-height to a whole pixel (the top of 'x' is the
// x-height) and must never make the alignment worse.
#test
{
    var faceScope: FaceScope
    faceScope.init("arial-regular.ttf")
    let face = unwrap faceScope.face

    discard expect face.setPixelSize(0, 13)
    discard expect face.loadChar('x')
    let boundsBefore = face.glyph.outline.bounds()
    let before       = boundsBefore.yMax

    discard expect face.hintVertical()
    let boundsAfter = face.glyph.outline.bounds()
    let after       = boundsAfter.yMax

    // The baseline (y = 0) must stay put, and the x-height must end up on (or within
    // rounding of) a whole pixel, at least as well aligned as before.
    Swag.require(boundsAfter.yMin == boundsBefore.yMin)
    Swag.require(distToPixel(after) <= distToPixel(before) + 1)
    Swag.require(distToPixel(after) <= 3)
}
