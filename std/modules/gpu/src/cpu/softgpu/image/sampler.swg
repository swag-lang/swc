#global #[Swag.StrictSafety]
#global namespace SoftGpu.Image
#global export

// Coordinate wrapping outside the zero to one range, applied to texel indices.
enum AddressMode
{
    Repeat                // The texture tiles.
    MirroredRepeat        // The texture tiles, mirrored every other time.
    ClampToEdge           // Indices clamp to the edge texels.
    ClampToBorder         // Texels outside the image read as the border color.
    MirrorClampToEdge     // The texture mirrors once around zero, then clamps to the edge texels.
}

// Filter between the texels of one mip level.
enum FilterMode
{
    Nearest     // The nearest texel.
    Linear      // A linear, bilinear or trilinear blend of the nearest texels.
}

// Filter between mip levels.
enum MipFilterMode
{
    None        // Only the first level is sampled.
    Nearest     // The nearest level.
    Linear      // A blend of the two nearest levels.
}

// Color a sampler returns for texels outside the image with [[Gpu.SoftGpu.Image.AddressMode.ClampToBorder]].
enum BorderColor
{
    TransparentBlack     // Zero in every channel.
    OpaqueBlack          // Zero color and an alpha of one.
    OpaqueWhite          // One in every channel.
}

// Describes how a texture is read by [[Gpu.SoftGpu.Image.Sampling.sample]].
//
// The fields mirror a Vulkan sampler. The default tiles the texture and filters it trilinearly.
struct Sampler
{
    public
    {
        addressU:      AddressMode   = .Repeat     // Wrapping of the first coordinate.
        addressV:      AddressMode   = .Repeat     // Wrapping of the second coordinate.
        addressW:      AddressMode   = .Repeat     // Wrapping of the third coordinate of a 3D texture.
        magFilter:     FilterMode    = .Linear     // Filter when the level of detail is zero or less.
        minFilter:     FilterMode    = .Linear     // Filter when the level of detail is above zero.
        mipFilter:     MipFilterMode = .Linear     // Filter between mip levels.
        maxAnisotropy: f32           = 1           // Largest anisotropy ratio filtered; one or less disables it.
        compare:       bool                        // Whether samples compare a reference with the texture, passing with less or equal.
        lodBias:       f32                         // Added to the computed level of detail.
        minLod:        f32                         // Smallest level of detail the sampler uses.
        maxLod:        f32           = 1000        // Largest level of detail the sampler uses.
        borderColor:   BorderColor   = .TransparentBlack     // Color outside the image for `ClampToBorder`.
    }
}
