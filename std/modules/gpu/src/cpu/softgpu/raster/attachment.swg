#global #[Swag.StrictSafety]
#global public
#global namespace SoftGpu

using Core

// Storage class of a color or depth attachment, as the output merger needs to know it.
//
// The attachment converts values to and from its texel storage itself, rounding to nearest even.
// The class only tells the merger how to prepare a value before blending.
enum AttachmentFormat
{
    Unorm8      // Normalized 8-bit channels: source values are clamped to 0..1 before blending.
    Unorm10     // Normalized packed channels such as 10-10-10-2: clamped like `Unorm8`.
    Srgb8       // 8-bit channels with sRGB encoded color: `loadFloat` decodes, `storeFloat` encodes; clamped.
    Float16     // 16-bit float channels, not clamped.
    Float32     // 32-bit float channels, and the 32-bit float depth format; not clamped.
    Packed      // Packed float channels such as 11-11-10, not clamped.
    Uint32      // Unsigned integer channels: they are written with `storeUint` and are never blended.
}

// A render target the rasterizer draws into, one image of one level and one layer.
//
// The device implements it over its texture storage. A color attachment answers `loadFloat` and
// `storeFloat` in linear float (or `loadUint` and `storeUint` for [[Gpu.SoftGpu.AttachmentFormat.Uint32]]),
// a depth attachment answers `loadDepth` and `storeDepth`, and one holding stencil answers
// `loadStencil` and `storeStencil`. Coordinates start at the top left. `sample` is below
// [[Gpu.SoftGpu.IAttachment.samples]]; an attachment of one sample is addressed with sample zero.
//
// `storeFloat` converts the four channels to the storage format with round-to-nearest-even and
// ignores channels the format lacks. `loadFloat` returns a missing channel as zero and a missing
// alpha as one. The merger applies write masks by loading the old value and storing the merged one,
// so a conversion followed by the opposite conversion must return a stored value unchanged.
interface IAttachment
{
    // Returns the width in pixels.
    mtd width()->u32

    // Returns the height in pixels.
    mtd height()->u32

    // Returns the number of samples per pixel: 1, 2, 4 or 8.
    mtd samples()->u32

    // Returns the storage class of the color or depth channels.
    mtd formatClass()->AttachmentFormat

    // Reads the linear float color of one sample.
    mtd loadFloat(x, y, sample: u32)->Math.Vector4

    // Writes the linear float color of one sample.
    mtd storeFloat(x, y, sample: u32, value: Math.Vector4)

    // Reads the unsigned integer channels of one sample.
    mtd loadUint(x, y, sample: u32)->[4] u32

    // Writes the unsigned integer channels of one sample.
    mtd storeUint(x, y, sample: u32, value: [4] u32)

    // Reads the depth of one sample.
    mtd loadDepth(x, y, sample: u32)->f32

    // Writes the depth of one sample.
    mtd storeDepth(x, y, sample: u32, value: f32)

    // Reads the stencil value of one sample.
    mtd loadStencil(x, y, sample: u32)->u8

    // Writes the stencil value of one sample.
    mtd storeStencil(x, y, sample: u32, value: u8)
}

// The images one draw writes to.
//
// Every attachment has the size and sample count of the draw. A draw whose `depth` is null
// skips the depth and stencil tests.
struct Attachments
{
    public
    {
        colors:     [4] maybe IAttachment     // Color images by output location; only the first `colorCount` are used.
        colorCount: u32     // Number of color images, from zero to four.
        depth:      maybe IAttachment         // Depth and stencil image, or null for a draw without them.
    }
}
