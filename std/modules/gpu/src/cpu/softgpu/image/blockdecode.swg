#global #[Swag.StrictSafety]
#global namespace SoftGpu.Image
#global internal

using Core

// Decoders of block-compressed formats, run when a block is uploaded.
//
// Each decoder turns one four-by-four block into sixteen `f32` texels, row by row. Color of the
// 8-bit families is decoded to an 8-bit value first, as the formats define, and an sRGB format
// then converts that value to linear light with [[Gpu.SoftGpu.Image.srgbToLinear]] while alpha stays
// linear. A decoder never reads outside its block and never fails: a reserved or invalid encoding
// decodes to the value its format documents for it, so every byte pattern is defined.

// Stores an 8-bit RGBA texel, converting color to linear light for an sRGB format.
func put8(texels: [..] Math.Vector4, index, r, g, b, a: u32, srgb: bool)
{
    if srgb
    {
        texels[index] = {srgbToLinear(r), srgbToLinear(g), srgbToLinear(b), cast(f32, a) / 255}
    }
    else
    {
        texels[index] = {cast(f32, r) / 255, cast(f32, g) / 255, cast(f32, b) / 255, cast(f32, a) / 255}
    }
}

// Decodes one four-by-four block of a compressed format into sixteen texels, row by row.
func decodeBlock(format: Format, block: [..] const u8, texels: [..] Math.Vector4)
{
    switch format
    {
    case .Bc1:          decodeBc1(block, false, texels)
    case .Bc1Srgb:      decodeBc1(block, true, texels)
    case .Bc2:          decodeBc2(block, false, texels)
    case .Bc2Srgb:      decodeBc2(block, true, texels)
    case .Bc3:          decodeBc3(block, false, texels)
    case .Bc3Srgb:      decodeBc3(block, true, texels)
    case .Bc4:          decodeBc4(block, texels)
    case .Bc5:          decodeBc5(block, texels)
    case .Bc6hUfloat:   decodeBc6h(block, false, texels)
    case .Bc6hSfloat:   decodeBc6h(block, true, texels)
    case .Bc7:          decodeBc7(block, false, texels)
    case .Bc7Srgb:      decodeBc7(block, true, texels)
    case .Astc4x4:      decodeAstc(block, false, texels)
    case .Astc4x4Srgb:  decodeAstc(block, true, texels)
    case .Etc2Rgb:      decodeEtc2Rgb(block, false, texels)
    case .Etc2RgbSrgb:  decodeEtc2Rgb(block, true, texels)
    case .Etc2Rgba:     decodeEtc2Rgba(block, false, texels)
    case .Etc2RgbaSrgb: decodeEtc2Rgba(block, true, texels)
    default:            break
    }
}
