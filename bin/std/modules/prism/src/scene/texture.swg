#global public

using Core

// An image index that names no image.
const NoImage = Swag.U32.Max

// A sampler index that selects the default sampler.
const NoSampler = Swag.U32.Max

// How texture coordinates outside the image map back onto it.
enum TextureWrap
{
    Repeat             // The image tiles.
    ClampToEdge        // Coordinates stop at the edge texels.
    MirroredRepeat     // The image tiles, mirrored on every other repetition.
}

// How texels combine when a texture is read between them.
enum TextureFilter
{
    Linear      // Neighboring texels blend.
    Nearest     // The closest texel is taken.
}

// How mipmap levels combine when a texture is minified.
enum MipmapFilter
{
    None        // Only the full-size image is read.
    Nearest     // The closest level is read.
    Linear      // The two closest levels blend.
}

// Describes how a texture is read: filtering and wrapping, after a glTF sampler.
//
// The defaults are the ones glTF leaves to the implementation: trilinear filtering and repeat.
struct Sampler
{
    public
    {
        magFilter:    TextureFilter = .Linear     // Filter when a texel covers several pixels.
        minFilter:    TextureFilter = .Linear     // Filter when a pixel covers several texels.
        mipmapFilter: MipmapFilter = .Linear      // Filter between mipmap levels while minifying.
        wrapS:        TextureWrap = .Repeat       // Wrapping along the first coordinate, U.
        wrapT:        TextureWrap = .Repeat       // Wrapping along the second coordinate, V.
    }
}

// A texture: an image read through a sampler.
struct Texture
{
    public
    {
        name:    String                    // Name given by the source file, possibly empty.
        image:   u32 = NoImage             // Index in [[Prism.Scene.images]], or `NoImage` when no source could be read.
        sampler: u32 = NoSampler           // Index in [[Prism.Scene.samplers]], or `NoSampler` for the defaults.
    }
}
