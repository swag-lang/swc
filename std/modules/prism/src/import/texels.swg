#global #[Swag.StrictSafety]
#global internal

using Core

// Decodes an image that materials read as numbers.
//
// Samplers interpret the stored samples themselves, so linear light must not be encoded for display
// on the way to a texture.
func decodeTexels(name: string, bytes: [..] const u8, options: Pixel.DecodeOptions)->Pixel.Image fail
    where waits
{
    var result: #returntype = name.count ? try Pixel.Image.decode(name, bytes, options) : try Pixel.Image.decode(bytes, options)
    result.setColorEncoding(.Unspecified)
    return #move result
}
