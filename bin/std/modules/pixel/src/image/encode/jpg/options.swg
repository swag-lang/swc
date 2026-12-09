#global #[Swag.Proven(.BoundCheck | .Overflow)]
//! Format: Joint Photographic Experts Group (JPEG) encoder component.
//! Supported: Sequential and progressive Huffman-coded output from 8-bit RGB/BGR and grayscale images.
//! Not supported: Arithmetic, lossless, CMYK/YCCK, and alpha output.
//! Role: This file owns public encoder options.
//
#global public
#global namespace Jpg

// Chroma sampling for color JPEG output.
enum EncodeChromaMode: u8
{
    Yuv444     // Preserve one sample of each chroma component per pixel.
    Yuv422     // Average each aligned horizontal pair of chroma samples.
    Yuv420     // Average each aligned 2×2 group of chroma samples.
}

// Configures JPEG lossy compression.
struct EncodeOptions
{
    public quality = 95_u8     // Quality in `[1, 100]`; higher values preserve more detail and produce larger files.

    // Output chroma sampling, with 4:4:4 by default. Partial groups repeat the last pixel or row.
    // Grayscale input uses one component and ignores this setting.
    public chroma = EncodeChromaMode.Yuv444

    // Writes the DC coefficients first and the AC coefficients in one scan per component.
    public progressive = false
}
