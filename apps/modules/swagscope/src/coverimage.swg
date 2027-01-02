#global internal
#global namespace Viewers

using Core, Pixel

// Stands a decoded cover upright, as its EXIF orientation asks, and fits it within `maxSide`.
func reduceCover(image: *Image, maxSide: u32)
{
    image.orient(Exif.orientationOf(image.metadata.toSlice()))
    let largest = Math.max(image.width, image.height)
    if largest > maxSide
    {
        let scale = cast(f32, maxSide) / cast(f32, largest)
        image.resize(Math.max(1, cast(s32, cast(f32, image.width) * scale)),
                     Math.max(1, cast(s32, cast(f32, image.height) * scale)),
                     .Bilinear)
    }
}
