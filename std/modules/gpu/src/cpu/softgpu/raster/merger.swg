#global #[Swag.StrictSafety]
#global internal
#global namespace SoftGpu

using Core, Core.Math

// Returns whether `a op b` holds.
func compareFloat(op: Raster.CompareOp, a, b: f32)->bool
{
    switch op
    {
    case .Never:        return false
    case .Less:         return a < b
    case .Equal:        return a == b
    case .LessEqual:    return a <= b
    case .Greater:      return a > b
    case .NotEqual:     return a != b
    case .GreaterEqual: return a >= b
    default:            return true
    }
}

// Returns whether `a op b` holds.
func compareUint(op: Raster.CompareOp, a, b: u32)->bool
{
    switch op
    {
    case .Never:        return false
    case .Less:         return a < b
    case .Equal:        return a == b
    case .LessEqual:    return a <= b
    case .Greater:      return a > b
    case .NotEqual:     return a != b
    case .GreaterEqual: return a >= b
    default:            return true
    }
}

// Returns `value` after `op`, before the write mask applies.
func applyStencilOp(op: Raster.StencilOp, value, reference: u32)->u32
{
    switch op
    {
    case .Zero:           return 0
    case .Replace:        return reference & 255
    case .IncrementClamp: return value < 255 ? value + 1 : 255
    case .DecrementClamp: return value > 0 ? value - 1 : 0
    case .Invert:         return (~value) & 255
    case .IncrementWrap:  return (value + 1) & 255
    case .DecrementWrap:  return (value - 1) & 255
    default:              return value
    }
}

// Clamps to the range zero to one; a NaN becomes zero.
#[Swag.Inline]
func saturate(v: f32)->f32
{
    if v > 0
    {
        return v < 1 ? v : 1
    }

    return 0
}

// The per-sample part of the pipeline: stencil and depth tests, depth and stencil writes, blending
// and the write of color values.
//
// Every sample is handled independently and in the order of its index, so the result does not
// depend on how fragments were grouped into quads.
struct Merger
{
    state:      RasterState
    colors:     [4] maybe IAttachment
    classes:    [4] AttachmentFormat
    normalized: [4] bool             // Whether the color is clamped to zero to one before blending.
    constants:  [4] Math.Vector4     // The blend constants as each color attachment sees them.
    colorCount: u32
    depth:      maybe IAttachment
    hasDepth:   bool
    samples:    u32
}

impl Merger
{
    // Binds the merger to a draw.
    mtd bind(state: *const RasterState, colorCount: u32, depth: maybe IAttachment)
        where .depth keeps depth
    {
        .state      = deref state
        .colorCount = colorCount
        .depth      = depth
        .hasDepth   = depth != null
        .samples    = state.samples
    }

    // Binds one active color attachment and sets its blend state.
    mtd bindColor(index: u32, color: IAttachment, state: *const RasterState)
        where me keeps color
    {
        .colors[index]  = color
        .classes[index] = color.formatClass()
        let normalized = .classes[index] == .Unorm8 or .classes[index] == .Unorm10 or .classes[index] == .Srgb8
        var constants  = state.blendConstants
        if normalized
        {
            constants.x = saturate(constants.x)
            constants.y = saturate(constants.y)
            constants.z = saturate(constants.z)
            constants.w = saturate(constants.w)
        }

        .normalized[index] = normalized
        .constants[index]  = constants
    }

    // Returns whether the stencil or depth test is active for this draw.
    mtd const testsDepthOrStencil()->bool => .hasDepth and (.state.depthTest or .state.stencilTest)

    // Applies the stencil and depth tests of the samples in `mask` and writes depth and stencil.
    //
    // `depths` holds the fragment depth of each sample. The result is the mask of samples that
    // passed both tests. A sample that fails the stencil test updates the stencil with `failOp`; one
    // that passes it and fails the depth test with `depthFailOp`; one that passes both with
    // `passOp` and, with depth writing on, stores its depth.
    mtd testSamples(x, y, mask: u32, depths: [..] f32, frontFace: bool)->u32
    {
        if not .hasDepth or not (.state.depthTest or .state.stencilTest)
        {
            return mask
        }

        let stencil = frontFace ? ref .state.stencilFront : ref .state.stencilBack
        var passed  = 0_u32
        for s in .samples
        {
            if not (mask & (1_u32 << s))
            {
                continue
            }

            var stored = 0_u32
            var keep   = true
            if .state.stencilTest
            {
                stored = cast(u32, .depth!.loadStencil(x, y, s))
                let lhs = stencil.reference & stencil.compareMask
                let rhs = stored & stencil.compareMask
                keep = compareUint(stencil.compare, lhs, rhs)
                if not keep
                {
                    .writeStencil(x, y, s, stored, applyStencilOp(stencil.failOp, stored, stencil.reference), stencil.writeMask)
                    continue
                }
            }

            var depthOk = true
            if .state.depthTest
            {
                depthOk = compareFloat(.state.depthCompare, depths[s], .depth!.loadDepth(x, y, s))
            }

            if .state.stencilTest
            {
                let op = depthOk ? stencil.passOp : stencil.depthFailOp
                .writeStencil(x, y, s, stored, applyStencilOp(op, stored, stencil.reference), stencil.writeMask)
            }

            if depthOk
            {
                if .state.depthTest and .state.depthWrite
                {
                    .depth!.storeDepth(x, y, s, depths[s])
                }

                passed |= 1_u32 << s
            }
        }

        return passed
    }

    // Stores `value` under `writeMask` when it differs from `stored`.
    mtd writeStencil(x, y, sample, stored, value, writeMask: u32)
    {
        let merged = (stored & ~writeMask) | (value & writeMask)
        if merged != stored
        {
            .depth!.storeStencil(x, y, sample, cast(u8, merged & 255))
        }
    }

    // Writes the color outputs of one fragment to the samples in `mask`.
    mtd writeColors(x, y, mask: u32, result: *const FragmentLaneResult)
    {
        if not mask
        {
            return
        }

        for i in .colorCount
        {
            let blend = ref .state.blend[i]
            if not blend.writeMask
            {
                continue
            }

            if .classes[i] == .Uint32
            {
                .writeUint(i, x, y, mask, blend.writeMask, result.colorsUint[i])
                continue
            }

            .writeFloat(i, x, y, mask, blend, result.colors[i])
        }
    }

    // Writes an unsigned integer output under a channel write mask.
    mtd writeUint(index, x, y, mask, writeMask: u32, value: [4] u32)
    {
        for s in .samples
        {
            if not (mask & (1_u32 << s))
            {
                continue
            }

            var texel = value
            if writeMask != Raster.MaskAll
            {
                texel = .colors[index]!.loadUint(x, y, s)
                for c in 4
                {
                    if writeMask & (1_u32 << c)
                    {
                        texel[c] = value[c]
                    }
                }
            }

            .colors[index]!.storeUint(x, y, s, texel)
        }
    }

    // Blends a float output with the stored color of each covered sample and stores it.
    mtd writeFloat(index, x, y, mask: u32, blend: *const Raster.BlendState, value: Math.Vector4)
    {
        var source = value
        if .normalized[index]
        {
            source.x = saturate(source.x)
            source.y = saturate(source.y)
            source.z = saturate(source.z)
            source.w = saturate(source.w)
        }

        // Opaque write of every channel: the stored color is the source.
        let target = unwrap .colors[index]
        if not blend.enable and blend.writeMask == Raster.MaskAll
        {
            for s in .samples
            {
                if mask & (1_u32 << s)
                {
                    target.storeFloat(x, y, s, source)
                }
            }

            return
        }

        let constants        = .constants[index]
        let needsDestination = blend.enable or blend.writeMask != Raster.MaskAll
        for s in .samples
        {
            if not (mask & (1_u32 << s))
            {
                continue
            }

            var destination: Math.Vector4
            if needsDestination
            {
                destination = target.loadFloat(x, y, s)
            }

            var result = source
            if blend.enable
            {
                result = blendColor(blend, source, destination, constants)
            }

            let channels = blend.writeMask
            if channels != Raster.MaskAll
            {
                if not (channels & Raster.MaskR)
                {
                    result.x = destination.x
                }

                if not (channels & Raster.MaskG)
                {
                    result.y = destination.y
                }

                if not (channels & Raster.MaskB)
                {
                    result.z = destination.z
                }

                if not (channels & Raster.MaskA)
                {
                    result.w = destination.w
                }
            }

            target.storeFloat(x, y, s, result)
        }
    }
}

// Returns the weight of the color terms for `factor`; the alpha weight is `w`.
func blendFactor(factor: Raster.BlendFactor, src, dst, constants: Math.Vector4, alpha: bool)->Math.Vector4
{
    switch factor
    {
    case .Zero:
        return Math.Vector4{0, 0, 0, 0}

    case .One:
        return Math.Vector4{1, 1, 1, 1}

    case .SrcColor:
        return alpha ? Math.Vector4{src.w, src.w, src.w, src.w} : src

    case .OneMinusSrcColor:
        if alpha
        {
            let f = 1 - src.w
            return Math.Vector4{f, f, f, f}
        }

        return Math.Vector4{1 - src.x, 1 - src.y, 1 - src.z, 1 - src.w}

    case .DstColor:
        return alpha ? Math.Vector4{dst.w, dst.w, dst.w, dst.w} : dst

    case .OneMinusDstColor:
        if alpha
        {
            let f = 1 - dst.w
            return Math.Vector4{f, f, f, f}
        }

        return Math.Vector4{1 - dst.x, 1 - dst.y, 1 - dst.z, 1 - dst.w}

    case .SrcAlpha:
        return Math.Vector4{src.w, src.w, src.w, src.w}

    case .OneMinusSrcAlpha:
        let f = 1 - src.w
        return Math.Vector4{f, f, f, f}

    case .DstAlpha:
        return Math.Vector4{dst.w, dst.w, dst.w, dst.w}

    case .OneMinusDstAlpha:
        let f = 1 - dst.w
        return Math.Vector4{f, f, f, f}

    case .ConstantColor:
        return alpha ? Math.Vector4{constants.w, constants.w, constants.w, constants.w} : constants

    case .OneMinusConstantColor:
        if alpha
        {
            let f = 1 - constants.w
            return Math.Vector4{f, f, f, f}
        }

        return Math.Vector4{1 - constants.x, 1 - constants.y, 1 - constants.z, 1 - constants.w}

    case .ConstantAlpha:
        return Math.Vector4{constants.w, constants.w, constants.w, constants.w}

    case .OneMinusConstantAlpha:
        let f = 1 - constants.w
        return Math.Vector4{f, f, f, f}

    default:

        // SrcAlphaSaturate: the color terms use min(src alpha, 1 - dst alpha), the alpha term one.
        if alpha
        {
            return Math.Vector4{1, 1, 1, 1}
        }

        let rest = 1 - dst.w
        let f    = src.w < rest ? src.w : rest
        return Math.Vector4{f, f, f, f}
    }
}

// Combines one source and one destination term.
#[Swag.Inline]
func blendTerm(op: Raster.BlendOp, source, destination, sourceFactor, destinationFactor: f32)->f32
{
    // Each product rounds on its own before the sum, as the contract requires.
    switch op
    {
    case .Add:             return Math.mulAdd(source, sourceFactor, destination * destinationFactor)
    case .Subtract:        return Math.mulAdd(source, sourceFactor, -(destination * destinationFactor))
    case .ReverseSubtract: return Math.mulAdd(destination, destinationFactor, -(source * sourceFactor))
    case .Min:             return source < destination ? source : destination
    default:               return source > destination ? source : destination
    }
}

// Evaluates the blend equation of `blend` for one sample.
//
// Each component is `op(src * srcFactor, dst * dstFactor)`, the two products first, then the
// operation; `Min` and `Max` compare the unweighted values.
func blendColor(blend: *const Raster.BlendState, src, dst, constants: Math.Vector4)->Math.Vector4
{
    let sf = blendFactor(blend.srcColor, src, dst, constants, false)
    let df = blendFactor(blend.dstColor, src, dst, constants, false)
    let sa = blendFactor(blend.srcAlpha, src, dst, constants, true)
    let da = blendFactor(blend.dstAlpha, src, dst, constants, true)

    var result: Math.Vector4
    result.x = blendTerm(blend.colorOp, src.x, dst.x, sf.x, df.x)
    result.y = blendTerm(blend.colorOp, src.y, dst.y, sf.y, df.y)
    result.z = blendTerm(blend.colorOp, src.z, dst.z, sf.z, df.z)
    result.w = blendTerm(blend.alphaOp, src.w, dst.w, sa.w, da.w)
    return result
}
