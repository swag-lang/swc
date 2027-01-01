#global #[Swag.StrictSafety]
#global internal

using Core, Gui, Pixel

const ViewerThumbnailWidth  = 960
const ViewerThumbnailHeight = 720

// Captures the same view tree as opening the file, at the proportions of an Explorer tile.
func renderViewerThumbnail(side: u32, colors: *const ThemeColors, populate: func||(*Wnd))->Image fail
    where waits
{
    if not side or Swag.isCancelled()
    {
        return {}
    }

    var image = try renderViewImage(ViewerThumbnailWidth, ViewerThumbnailHeight, colors, populate)
    if not image.isValid() or Swag.isCancelled()
    {
        return {}
    }

    let size = cast(s32, Math.min(side, 320))
    image.resize(size, Math.max(1, size * 3 / 4), .Bilinear)
    return image
}
