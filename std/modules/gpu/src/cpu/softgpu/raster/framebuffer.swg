#global #[Swag.StrictSafety]
#global public
#global namespace SoftGpu

using Core

namespace Raster
{
    // Returns `rect` clamped to an attachment of `width` by `height`; a zero size means the whole attachment.
    internal func clampRect(rect: Rect, width, height: u32)->Rect
    {
        var result = rect
        if rect.width == 0 or rect.height == 0
        {
            return Rect{0, 0, width, height}
        }

        let left   = Math.max(rect.x, 0)
        let top    = Math.max(rect.y, 0)
        let right  = Math.min(rect.x + cast(s32, rect.width), cast(s32, width))
        let bottom = Math.min(rect.y + cast(s32, rect.height), cast(s32, height))
        result.x      = left
        result.y      = top
        result.width  = right > left ? cast(u32, right - left) : 0
        result.height = bottom > top ? cast(u32, bottom - top) : 0
        return result
    }

    // Clears the float channels of `target` selected by `writeMask` inside `rect`, for every sample.
    //
    // A zero-sized `rect` clears the whole attachment. Channels outside the mask keep their value.
    func clearColor(target: IAttachment, rect: Rect, value: Math.Vector4, writeMask: u32 = MaskAll)
    {
        let area    = clampRect(rect, target.width(), target.height())
        let samples = target.samples()
        for y in area.height
        {
            for x in area.width
            {
                let px = cast(u32, area.x) + x
                let py = cast(u32, area.y) + y
                for s in samples
                {
                    var texel = value
                    if writeMask != MaskAll
                    {
                        texel = target.loadFloat(px, py, s)
                        if writeMask & MaskR
                        {
                            texel.x = value.x
                        }

                        if writeMask & MaskG
                        {
                            texel.y = value.y
                        }

                        if writeMask & MaskB
                        {
                            texel.z = value.z
                        }

                        if writeMask & MaskA
                        {
                            texel.w = value.w
                        }
                    }

                    target.storeFloat(px, py, s, texel)
                }
            }
        }
    }

    // Clears the unsigned integer channels of `target` selected by `writeMask` inside `rect`.
    func clearColorUint(target: IAttachment, rect: Rect, value: [4] u32, writeMask: u32 = MaskAll)
    {
        let area    = clampRect(rect, target.width(), target.height())
        let samples = target.samples()
        for y in area.height
        {
            for x in area.width
            {
                let px = cast(u32, area.x) + x
                let py = cast(u32, area.y) + y
                for s in samples
                {
                    var texel = value
                    if writeMask != MaskAll
                    {
                        texel = target.loadUint(px, py, s)
                        for c in 4
                        {
                            if writeMask & (1_u32 << c)
                            {
                                texel[c] = value[c]
                            }
                        }
                    }

                    target.storeUint(px, py, s, texel)
                }
            }
        }
    }

    // Clears the depth of `target` inside `rect`, for every sample.
    func clearDepth(target: IAttachment, rect: Rect, value: f32)
    {
        let area    = clampRect(rect, target.width(), target.height())
        let samples = target.samples()
        for y in area.height
        {
            for x in area.width
            {
                for s in samples
                {
                    target.storeDepth(cast(u32, area.x) + x, cast(u32, area.y) + y, s, value)
                }
            }
        }
    }

    // Clears the stencil bits of `target` selected by `writeMask` inside `rect`, for every sample.
    func clearStencil(target: IAttachment, rect: Rect, value: u32, writeMask: u32 = 255)
    {
        let area    = clampRect(rect, target.width(), target.height())
        let samples = target.samples()
        for y in area.height
        {
            for x in area.width
            {
                let px = cast(u32, area.x) + x
                let py = cast(u32, area.y) + y
                for s in samples
                {
                    let stored = cast(u32, target.loadStencil(px, py, s))
                    let merged = (stored & ~writeMask) | (value & writeMask)
                    target.storeStencil(px, py, s, cast(u8, merged & 255))
                }
            }
        }
    }

    // Resolves the samples of `source` into sample zero of `target`, pixel by pixel.
    //
    // Float channels are summed in sample order and divided by the sample count, then converted
    // by the destination; the sRGB class averages decoded linear values. An integer attachment
    // takes the first sample. `target` has one sample and the size of `source`.
    func resolveColor(source, target: IAttachment)
    {
        let samples = source.samples()
        let count   = cast(f32, samples)
        let isUint  = source.formatClass() == .Uint32
        for y in source.height()
        {
            for x in source.width()
            {
                if isUint
                {
                    target.storeUint(x, y, 0, source.loadUint(x, y, 0))
                    continue
                }

                var sum = source.loadFloat(x, y, 0)
                for s in 1 until samples
                {
                    let texel = source.loadFloat(x, y, s)
                    sum.x += texel.x
                    sum.y += texel.y
                    sum.z += texel.z
                    sum.w += texel.w
                }

                target.storeFloat(x, y, 0, Math.Vector4{sum.x / count, sum.y / count, sum.z / count, sum.w / count})
            }
        }
    }

    // Resolves a depth attachment by taking sample zero of each pixel.
    func resolveDepth(source, target: IAttachment)
    {
        for y in source.height()
        {
            for x in source.width()
            {
                target.storeDepth(x, y, 0, source.loadDepth(x, y, 0))
            }
        }
    }
}
