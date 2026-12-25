using Swag, Core

private func checkTypeFaceCreation(name: string, bytes: [..] const u8) fail { discard try TypeFace.create(name, bytes) }

// A rejected face must not try to destroy the uninitialized native face during failure cleanup.
#test
{
    const truncated: [4] u8 = [0, 1, 0, 0]
    requireError(try checkTypeFaceCreation("pixel-test-truncated-font", truncated))
}

// A typeface remains usable after its caller releases the source bytes: TrueType.Face owns the
// only retained copy, so the Pixel cache does not need to keep the complete font a second time.
#test
{
    var bytes = expect File.readAllBytes(getTestFixturePath("segoeui.ttf"))
    let face  = expect TypeFace.create("pixel-test-owned-font-bytes", bytes.toSlice())
    bytes.fill(0)
    bytes.free()

    Swag.require((face.familyName()).count != 0)
    let bitmap = expect face.renderGlyph('A', 16, false)
    Swag.require(bitmap.width != 0)
}

private func hasSamePixels(first, second: *const Image)->bool =>
    first.width == second.width and
    first.height == second.height and
    first.pixelFormat == second.pixelFormat and
    Memory.compare(first.pixels.storage(), second.pixels.storage(), first.byteCount) == 0

// The image of a glyph belongs to its caller: the next glyph of the same face leaves it as it is.
#test
{
    let face   = expect TypeFace.load(getTestFixturePath("segoeui.ttf"))
    let letter = expect face.renderGlyph('A', 40)
    let copy   = letter
    let field  = expect face.renderGlyphMsdf('A', 40, 8)
    let kept   = field

    discard expect face.renderGlyph('W', 60)
    discard expect face.renderGlyphMsdf('i', 20, 4)
    Swag.require(hasSamePixels(ref letter, ref copy))
    Swag.require(hasSamePixels(ref field, ref kept))

    Swag.require(letter.pixelFormat == .Gray8 and field.pixelFormat == .RGBA8)
    Swag.require(field.width > letter.width and field.height > letter.height)

    // The first row of an image is the bottom one: the feet of an 'A' are wider than its top.
    var bottom, top: u32
    for x in letter.width
    {
        bottom += letter.pixels[x]
        top    += letter.pixels[(letter.height - 1) * letter.width + x]
    }

    Swag.require(bottom > top and top > 0)

    let space = expect face.renderGlyph(' ', 40)
    Swag.require(space.width == 0 and space.pixels.isEmpty())
}

// Threads that rasterize with one face receive the glyph that each of them asked for.
#test
{
    const Letters = "AWijgM%Q"
    let face = expect TypeFace.load(getTestFixturePath("segoeui.ttf"))

    var references: [8] Image
    for i in 8
    {
        references[i] = expect face.renderGlyph(cast(rune, Letters[i]), 24)
    }

    var wrong: u32
    parallel for |face, ref references, ref wrong| i in 400
    {
        let image = expect face.renderGlyph(cast(rune, Letters[i % 8]), 24)
        if not hasSamePixels(ref image, ref references[i % 8])
        {
            discard Swag.atomicAdd(ref wrong, 1)
        }
    }

    Swag.require(wrong == 0)
}
