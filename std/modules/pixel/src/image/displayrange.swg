#global #[Swag.StrictSafety]

//! Maps grayscale measurements to displayable values and records the original range.
//

using Core, Core.Math

private const DisplayRangeSignature = 0x474E_4152_u32     // RANG
private const DisplayRangeTag       = "DisplayRange"

// Copies the finite physical endpoints used by [[Pixel.DecodeOptions.useDisplayRange]].
// Returns false without writing the endpoints if display metadata was disabled, the image
// did not use the projection, or the source had no finite values.
#[Swag.Safety(.NaN, false)]
public func readDisplayRange(metadata: [..] const ImageMetadata, minimum, maximum: *f32)->bool
{
    for ref record in metadata
    {
        if record.signature != DisplayRangeSignature or
           not record.isTag(DisplayRangeTag) or
           record.value.count != 8
        {
            continue
        }

        let low  = cast #bit(f32, Math.readLittleEndian!{u32}(record.value.toSlice(), 0))
        let high = cast #bit(f32, Math.readLittleEndian!{u32}(record.value.toSlice(), 4))
        if Math.isFinite(low) and Math.isFinite(high) and low <= high
        {
            deref minimum = low
            deref maximum = high
            return true
        }
    }

    return false
}

// Maps finite samples of a GrayF32 image to [0, 1]. Other samples and those equal to `missing` become zero.
#[Swag.Safety(.NaN, false)]
internal func applyDisplayRange(image: *Image, preserveRange: bool, missing: f32 = Swag.F32.NaN)
    where ends image
{
    let samples = image.pixels.toSlice()
    let count   = image.byteCount / 4
    var low     = Swag.F32.Max
    var high    = -Swag.F32.Max
    for index in count
    {
        let value = Slice.loadAt!{f32}(samples, index * 4)
        if Math.isFinite(value) and value != missing
        {
            low  = Math.min(low, value)
            high = Math.max(high, value)
        }
    }

    // Compute in double precision so values spanning the full finite f32 range
    // do not overflow. Undefined and constant images have no visible contrast.
    if low < high
    {
        let origin = cast(f64, low)
        let width  = cast(f64, high) - origin
        for index in count
        {
            let value = Slice.loadAt!{f32}(samples, index * 4)
            Slice.storeAt(samples, index * 4, Math.isFinite(value) and value != missing ? cast(f32, (cast(f64, value) - origin) / width) : 0.0_f32)
        }
    }
    else
    {
        Slice.clear(samples[until image.byteCount])
    }

    if preserveRange and low <= high
    {
        let bounds: [2] u32 = [Math.nativeToLittleEndian(cast #bit(u32, low)), Math.nativeToLittleEndian(cast #bit(u32, high))]
        var record: ImageMetadata
        record.signature = DisplayRangeSignature
        record.tag       = DisplayRangeTag
        record.value.add(Slice.asBytes(bounds))
        image.metadata.add(#move record)
    }
}
