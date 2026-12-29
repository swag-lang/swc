#global #[Swag.StrictSafety]
//! Format: JPEG 2000 palette and component mappings.
//! Role: Expands indexed components and packs them alongside direct components.

#global namespace Jp2
#global private

using Core

private func writePaletteRow!{T}(target: [..] u8, start: u64, width, stride: u32, plane: *const OutputPlane, signedSample: bool, scale: OutputScale, palette: *const Palette, column: u32) fail
{
    const TargetMax = (1_u32 << (#sizeof(T) * 8)) - 1
    let sourceBias = signedSample ? 0_s64 : scale.midpoint
    let range      = (1_u32 << palette.precision[column]) - 1
    let last       = cast(s64, palette.entries - 1)
    let values     = palette.samples.toSlice()
    for x in width
    {
        var centered: s64
        if let source = plane.samples53
        {
            centered = source[start + x]
        }
        else
        {
            centered = try scale.roundedReal((unwrap plane.samples97)[start + x])
        }

        let index = cast(u32, Math.clamp(centered + sourceBias, 0_s64, last))
        let value = cast(u32, values[column + index * palette.columns])
        Slice.storeAt(target, cast(u64, x) * stride * #sizeof(T), cast(T, range == TargetMax ? value : (value * TargetMax + range / 2) / range))
    }
}

private func writeMappedRows!{T}(image: *Image, planes: [..] const OutputPlane, stream: *const Stream, left, top, width, height: u32) fail
{
    const TargetMax = (1_u32 << (#sizeof(T) * 8)) - 1
    let stride = cast(u32, planes.count)
    var scales: [4] OutputScale
    for plane, channel in planes
    {
        let bits = plane.precision
        scales[channel] = {1_s64 << (bits - 1), (1_u32 << bits) - 1, TargetMax}
    }

    for y in height
    {
        try Jpg.checkDecodeCancellation()
        let bottom = cast(u32, image.height) - 1 - top - y
        let first  = cast(u64, bottom) * cast(u64, image.rowStride) + cast(u64, left) * stride * #sizeof(T)
        let target = image.pixels.toSlice()[first to]
        let start  = cast(u64, y) * width
        for ref plane, channel in planes
        {
            let index  = stream.channels[channel]
            let column = stream.paletteColumns[channel]
            if column == DirectChannel
            {
                try writePlaneRow!{T}(target[channel * #sizeof(T) to], start, width, stride, plane, scales[channel])
            }
            else
            {
                try writePaletteRow!{T}(target[channel * #sizeof(T) to], start, width, stride, plane,
                                        stream.geometry.signedSamples[index], scales[channel], ref stream.palette, column)
            }
        }
    }
}

internal func writeMappedTile(image: *Image, planes: [..] const OutputPlane, stream: *const Stream, left, top, width, height: u32) fail
{
    if image.pixelFormat.bitsPerPixel() / planes.count == 8
    {
        try writeMappedRows!{u8}(image, planes, stream, left, top, width, height)
    }
    else
    {
        try writeMappedRows!{u16}(image, planes, stream, left, top, width, height)
    }
}
