#global #[Swag.StrictSafety]
using Core, Pixel

func buildDetailCropImage(source: Image)->Image
{
    let x = cast(s32, (cast(f32, source.width) * 0.21))
    let y = cast(s32, (cast(f32, source.height) * 0.24))
    let w = cast(s32, (cast(f32, source.width) * 0.38))
    let h = cast(s32, (cast(f32, source.height) * 0.52))

    var result = source.cropped(x, y, w, h)
    result.expand(14, 14, 14, 14, Color.fromArgb(255, 245, 240, 230))
    return result
}

func buildPanoramaCropImage(source: Image)->Image
{
    let x = cast(s32, (cast(f32, source.width) * 0.16))
    let y = cast(s32, (cast(f32, source.height) * 0.22))
    let w = cast(s32, (cast(f32, source.width) * 0.58))
    let h = cast(s32, (cast(f32, source.height) * 0.30))

    var result = source.cropped(x, y, w, h)
    result.expand(12, 12, 12, 12, Color.fromArgb(255, 240, 244, 248))
    return result
}

func buildTransformCards(source: Image)
{
    setImageCard(ref g_TransformCards[0], "Detail crop", "cropped(...) + expand(...)", buildDetailCropImage(source))
    setImageCard(ref g_TransformCards[1], "Wide crop", "cropped(...) + expand(...)", buildPanoramaCropImage(source))
    setImageCard(ref g_TransformCards[2], "Mirror", "mirrored()", source.mirrored())
    setImageCard(ref g_TransformCards[3], "Flip", "flipped()", source.flipped())
    setImageCard(ref g_TransformCards[4], "Rotate 90", "rotated(.Clockwise90)", source.rotated(.Clockwise90))
    setImageCard(ref g_TransformCards[5], "Rotate 180", "rotated(.HalfTurn)", source.rotated(.HalfTurn))
    setImageCard(ref g_TransformCards[6],
                 "Rotate 270",
                 "rotated(.Clockwise270)",
                 source.rotated(.Clockwise270))
    setImageCard(ref g_TransformCards[7],
                 "Expand frame",
                 "expanded(30, 18, 30, 18)",
                 source.expanded(30, 18, 30, 18, Color.fromArgb(255, 249, 244, 234)))
}

func drawTransformPage(painter: *Pixel.Painter)
    where waits
{
    drawPageHeader(painter,
                   "Pixel image transforms",
                   "Page 3 : crop, mirror, flip, turn and expand done directly on image buffers.")
    for i in CardsPerPage
    {
        drawCard(painter, getCardRect(i), g_TransformCards[i])
    }
}
