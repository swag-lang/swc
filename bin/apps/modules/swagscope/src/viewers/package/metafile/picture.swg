#global internal
#global namespace Viewers.Package.Metafile

using Core, Pixel

// The pixels of a rendered picture. The page that shows it scales it, so a small drawing is made larger than it is.
private const LongestSide  = 1280.0_f64
private const ShortestSide = 640.0_f64

// A thin line is as wide as on a picture of this size.
private const LineReference = 640.0_f64

// A metafile drawn into a bitmap, over a transparent ground.
struct Picture
{
    image:       Image
    natural:     Math.Vector2     // The size that the file states, in 96 dpi pixels.
    approximate: bool             // Part of the drawing is left out or simplified.
}

// How a picture catalog names both formats. The signature of the file tells them apart.
const MediaType = "image/x-metafile"

// Whether the extension of a file is that of a metafile.
func isNamed(path: string)->bool
{
    let extension = Path.lowercaseExtension(path)
    return extension == ".wmf" or extension == ".emf"
}

// Draws a WMF or an EMF file. The image is not valid when the file is damaged before its first drawing, or draws
// nothing. The records are data only: nothing outside `bytes` is read, and escapes and comments are not followed.
func draw(bytes: [..] const u8)->Picture
{
    let enhanced = isEmf(bytes)
    let natural  = enhanced ? emfSize(bytes) : wmfSize(bytes)
    if not Math.isFinite(natural.x) or
       not Math.isFinite(natural.y) or
       natural.x <= 0 or
       natural.y <= 0
    {
        return {}
    }

    let longest = Math.max(natural.x, natural.y)
    let target  = Math.clamp(longest * 3, ShortestSide, LongestSide)
    let factor  = target > 900 ? 3 : 4
    let width   = cast(s32, Math.clamp(Math.round(natural.x / longest * target), 2, LongestSide))
    let height  = cast(s32, Math.clamp(Math.round(natural.y / longest * target), 2, LongestSide))

    var device = Device{surface: Surface.create(width * factor, height * factor)}
    device.unit       = Math.max(target * factor / LineReference, 1)
    device.state.clip = device.surface.wholeClip()
    if enhanced
    {
        playEmf(ref device, bytes)
    }
    else
    {
        playWmf(ref device, bytes)
    }

    if not device.surface.touched
    {
        return {}
    }

    return {device.surface.reduced(factor), {cast(f32, natural.x), cast(f32, natural.y)}, device.approximate}
}
