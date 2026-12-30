#global #[Swag.StrictSafety]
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
        mipmapFilter: MipmapFilter  = .Linear     // Filter between mipmap levels while minifying.
        wrapS:        TextureWrap   = .Repeat     // Wrapping along the first coordinate, U.
        wrapT:        TextureWrap   = .Repeat     // Wrapping along the second coordinate, V.
    }
}

// A texture: an image read through a sampler.
struct Texture
{
    public
    {
        name:    String              // Name given by the source file, possibly empty.
        image:   u32 = NoImage       // Index in [[Prism.Scene.images]], or `NoImage` when no source could be read.
        sampler: u32 = NoSampler     // Index in [[Prism.Scene.samplers]], or `NoSampler` for the defaults.
    }
}

// Where the encoded bytes of a scene image are stored, for a renderer that streams the image
// instead of reading it decoded ([[Prism.ImportOptions.deferImageFiles]]).
struct ImageFile
{
    public
    {
        path:            String     // File holding the encoded image; empty when the image was decoded at import.
        offset:          u64        // First byte of the encoded image in the file.
        size:            u64        // Bytes of the encoded image.
        modified:        Core.Time.DateTime     // When the file was last written; with the path and range, it identifies the cooked copy.
        ktx2:            bool       // Whether this range holds KTX2 levels, even when the file has another extension.
        name:            String     // Source image name, when supplied by the importer.
        maxPixels:       u64        // Additional pixel limit at decode, zero for the decoder's defaults.
        maxDecodedBytes: u64        // Additional decoded byte limit, zero for the decoder's defaults.
        decoder:         ImageDecoder     // Decoder of bytes that are not a standard image file; empty otherwise.
    }
}

// Authored levels of a scene image, as [[Prism.Scene.compressedImages]] holds them.
//
// In a compressed format, `blocks` holds every level, largest first. In RGBA8 it holds only
// the reduced levels, following level zero in [[Prism.Scene.images]]. All levels start at the
// top row. A renderer uses the sRGB variant for color reads. `levels` includes level zero.
struct CompressedImage
{
    public
    {
        format: TextureFormat = .Bc7     // Linear format of the level bytes.
        width:  u32            // Width of the first level, in texels.
        height: u32            // Height of the first level, in texels.
        levels: u32            // Authored levels, or zero when absent.
        blocks: Array!{u8}     // Level bytes, largest first.
    }
}
