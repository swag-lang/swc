#global #[Swag.StrictSafety]
#global private

using Core

#test
{
    let bytes = makeTypeFaceCollection()
    let path  = makeTempImagePath(".ttc")
    discard expect File.writeAllBytes(path, bytes.toSlice())
    defer discard catch File.delete(path)
    let ordinary = expect TypeFace.loadAt(path, 0)
    let bold     = expect TypeFace.loadStyledAt(path, 0, .Bold)
    let italic   = expect TypeFace.loadStyledAt(path, 0, .Italic)
    let combined = expect TypeFace.loadStyledAt(path, 0, .BoldItalic)
    Swag.require(ordinary != bold and bold != italic and combined != bold)
    Swag.require(not ordinary.forceBold and not ordinary.forceItalic)
    Swag.require(bold.forceBold and not bold.forceItalic)
    Swag.require(not italic.forceBold and italic.forceItalic)
    Swag.require(combined.forceBold and combined.forceItalic)
    let ownedPath = String.from(path.toString())
    Swag.require((expect TypeFace.loadStyledAt(ownedPath, 0, .Bold)) == bold)
    Swag.require((expect TypeFace.loadAt(path, 0)) == ordinary)
    let realBold = expect TypeFace.loadStyledAt(path, 1, .Bold)
    Swag.require(realBold.isBold() and not realBold.forceBold)

    // Rasterizing a variant cannot overwrite what the ordinary face rasterized.
    let originalBitmap = expect ordinary.renderGlyph('A', 16)
    let width          = originalBitmap.width
    let height         = originalBitmap.height
    discard expect combined.renderGlyph('W', 40)
    Swag.require(originalBitmap.width == width and originalBitmap.height == height)
    Swag.require(not ordinary.forceBold and not ordinary.forceItalic)

    requireError(try TypeFace.loadStyledAt(path, 2, .Bold))
    Swag.require((expect TypeFace.loadStyledAt(path, 0, .Bold)) == bold)
    discard expect File.delete(path)
    Swag.require((expect TypeFace.loadStyledAt(path, 0, .Bold)) == bold)
}
