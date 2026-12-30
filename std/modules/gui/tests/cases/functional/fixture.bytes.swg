#global #[Swag.StrictSafety]
#global private

using Core

#test
{
    let image = Testing.indexedImage(3, 2)
    let bytes: [24] u8 = [8, 4, 1, 255, 9, 5, 2, 255, 10, 6, 3, 255,
                           25, 21, 18, 255, 26, 22, 19, 255, 27, 23, 20, 255]
    Swag.require(Slice.equals(image.pixels.toSlice(), bytes))
}
