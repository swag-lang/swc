#global internal

using Core, Core.Math

// Share of light the dielectric part of a material reflects at normal incidence with the default
// index of refraction. [[Prism.SpecularParameters.color]] multiplies it, so a reflectance given by a
// file is divided by it.
const DielectricReflectance = 0.04_f32

// How a value from 0 to 1 becomes a factor of a material.
struct ScalarCurve
{
    // The factor is `offset` plus `scale` times the value, clamped from 0 to 1. A glossiness, for
    // example, gives a roughness with an offset of 1 and a scale of -1.
    offset: f32
    scale:  f32 = 1

    // A positive number makes the value a share of this Phong exponent, and the factor its roughness.
    exponent: f32
}

// One channel of an image, read as a factor of a material. An image that is not valid reads one.
struct ScalarSource
{
    image:   *const Pixel.Image
    channel: Obj.MapChannel
    curve:   ScalarCurve
}

private impl ScalarSource
{
    // Returns the stored factor of each value the channel can hold.
    mtd const levels()->[256] u8
    {
        var result: #returntype
        for ref level, value in result
        {
            let share  = cast(f32, value) / 255
            let factor = .curve.exponent > 0 ? Obj.roughnessFromShininess(share * .curve.exponent) :
                         .curve.offset + .curve.scale * share
            deref level = cast(u8, Math.round(Math.saturate(factor) * 255))
        }

        return result
    }

    // Returns the channel at the column `x` and row `y` of an image of `width` by `height`.
    #[Swag.Inline]
    mtd const sample(x, y, width, height: s32)->u8
    {
        if not .image.isValid()
        {
            return 255
        }

        let column = cast(s32, cast(s64, x) * .image.width / width)
        let line   = cast(s32, cast(s64, y) * .image.height / height)
        return Obj.scalarChannel(.image.pixelColor(column, line), .channel)
    }
}

// Packs two scalar images in the channels [[Prism.TextureSlot.MetallicRoughness]] reads, roughness
// in green and metalness in blue, at the size of the larger one.
//
// The result is not valid when neither image is, when it would exceed `limits`, and when the import
// is cancelled.
func packMetallicRoughness(metalness, roughness: ScalarSource, limits: Pixel.DecodeOptions)->Pixel.Image
{
    let width  = Math.max(metalness.image.width, roughness.image.width)
    let height = Math.max(metalness.image.height, roughness.image.height)
    if not metalness.image.isValid() and not roughness.image.isValid()
    {
        return {}
    }

    catch limits.checkImage(width, height, .RGB8) { return {} }
    let metalLevels = metalness.levels()
    let roughLevels = roughness.levels()
    var result      = Pixel.Image.create(width, height, .RGB8)
    for y in height
    {
        if Swag.isCancelled()
        {
            return {}
        }

        // Rows are stored bottom up and pixels are read top down.
        let row = result.pixels.storage() + cast(u64, height - 1 - y) * cast(u64, result.rowStride)
        for x in width
        {
            let pixel = row + cast(u64, x) * 3
            pixel[0] = 255
            pixel[1] = roughLevels[roughness.sample(x, y, width, height)]
            pixel[2] = metalLevels[metalness.sample(x, y, width, height)]
        }
    }

    return result
}
