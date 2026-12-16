#global namespace Spirv

using Swag, Core

// Execution of every image instruction: OpImageSample*, OpImageFetch, OpImageGather, OpImageRead,
// OpImageWrite and the OpImageQuery* family.
//
// This file is the only place of the interpreter that names the texture, the sampler and the
// sampling functions of SoftGpu.Image, so wiring the real implementation means editing it alone.

// Returns the number of coordinate components of an image dimension, without the array layer.
func dimensionComponents(dim: u32)->u32
{
    switch dim
    {
    case 0:  return 1
    case 1:  return 2
    case 2:  return 3
    case 3:  return 3
    case 4:  return 2
    case 5:  return 1
    default: return 2
    }
}

// Returns the derivative of a component of a value across the lanes of a quad.
//
// The value is the one that lane `laneIndex` and its neighbor along one axis hold at `slot`.
func quadDerivative(m: *Machine, laneIndex, slot: u32, vertical: bool)->f32
{
    if not m.quad or laneIndex >= 4
    {
        return 0.0
    }
    let far  = vertical ? (laneIndex & 1) + 2 : (laneIndex | 1)
    let near = vertical ? (laneIndex & 1) : (laneIndex & ~1_u32)
    let a    = asF32(m.lanes[far].mem.storage())
    let b    = asF32(m.lanes[near].mem.storage())
    return a[slot] - b[slot]
}

// Executes one image instruction for a lane.
//
// `laneIndex` is the position of the lane in its quad, used to find the neighbors that an
// implicit level of detail compares.
#[Swag.Safety(.All, false)]
func execImage(mod: *const Module, bindings: IBindings, m: *Machine, lane: *Lane, laneIndex: u32, rec: [*] u32)
{
    let mem = lane.mem.storage()
    let f   = asF32(mem)
    let s   = asS32(mem)
    let op  = cast(SpvOp, rec[ImgSpvOp])
    let typeIndex = rec[ImgImageType]
    var image = ref mod.types[typeIndex]
    if image.kind == .SampledImage
    {
        image = ref mod.types[image.elem]
    }

    let dims    = dimensionComponents(image.imageDim)
    let arrayed = image.imageArrayed != 0
    let floating = mod.types[image.sampledType].kind == .Float
    let handle  = mem + rec[ImgImage]
    let dst     = rec[ImgDst]
    let dstWords = rec[ImgDstWords]

    let imageRes = ref mod.resources[handle[0] >> 4]
    let texture  = bindings.texture(imageRes.set, imageRes.binding, handle[1])
    switch op
    {
    case SpvOp.ImageSampleImplicitLod, SpvOp.ImageSampleExplicitLod, SpvOp.ImageSampleDrefImplicitLod,
         SpvOp.ImageSampleDrefExplicitLod, SpvOp.ImageSampleProjImplicitLod, SpvOp.ImageSampleProjExplicitLod,
         SpvOp.ImageSampleProjDrefImplicitLod, SpvOp.ImageSampleProjDrefExplicitLod, SpvOp.ImageGather,
         SpvOp.ImageDrefGather:
        let samplerRes = ref mod.resources[handle[2] >> 4]
        let sampler    = bindings.sampler(samplerRes.set, samplerRes.binding, handle[3])
        let coord      = rec[ImgCoord]
        let mask       = rec[ImgMask]
        var req: SampleRequest

        var divisor = 1.0_f32
        let projective = op == SpvOp.ImageSampleProjImplicitLod or op == SpvOp.ImageSampleProjExplicitLod or
                         op == SpvOp.ImageSampleProjDrefImplicitLod or op == SpvOp.ImageSampleProjDrefExplicitLod
        if projective
        {
            divisor = f[coord + rec[ImgCoordWords] - 1]
        }
        for i in dims
        {
            req.coord[i] = f[coord + i] / divisor
        }
        if arrayed
        {
            req.layer = f[coord + dims]
        }

        if rec[ImgDref] != NoValue
        {
            req.useCompare = true
            req.depthRef   = f[rec[ImgDref]]
        }

        if op == SpvOp.ImageGather or op == SpvOp.ImageDrefGather
        {
            req.gather = rec[ImgComponent] == NoValue ? 0 : s[rec[ImgComponent]]
        }

        if (mask & 0x1) != 0
        {
            req.bias = f[rec[ImgBias]]
        }

        let size = Sampling.size(texture, 0)
        if (mask & 0x2) != 0
        {
            req.lodMode = .ExplicitLod
            req.lod     = f[rec[ImgLod]]
        }
        else if (mask & 0x4) != 0
        {
            req.lodMode = .ExplicitGrad
            for i in dims
            {
                req.dPdx[i] = f[rec[ImgGradX] + i] * cast(f32, size[i])
                req.dPdy[i] = f[rec[ImgGradY] + i] * cast(f32, size[i])
            }
        }
        else if op == SpvOp.ImageSampleImplicitLod or op == SpvOp.ImageSampleDrefImplicitLod or
             op == SpvOp.ImageSampleProjImplicitLod or op == SpvOp.ImageSampleProjDrefImplicitLod
        {
            req.lodMode = .Implicit
            for i in dims
            {
                req.dPdx[i] = quadDerivative(m, laneIndex, coord + i, false) * cast(f32, size[i])
                req.dPdy[i] = quadDerivative(m, laneIndex, coord + i, true) * cast(f32, size[i])
            }
        }
        else
        {
            req.lodMode = .ExplicitLod
        }

        let offsetSlot = (mask & 0x8) != 0 ? rec[ImgConstOffset] : ((mask & 0x10) != 0 ? rec[ImgOffset] : NoValue)
        if offsetSlot != NoValue
        {
            for i in rec[ImgOffsetWords]
            {
                req.offset[i] = s[offsetSlot + i]
            }
        }

        let texel = Sampling.sample(texture, sampler, req)
        let lanes = [texel.x, texel.y, texel.z, texel.w]
        for i in Math.min(dstWords, 4)
        {
            f[dst + i] = lanes[i]
        }
    case SpvOp.ImageFetch, SpvOp.ImageRead:
        let coord = rec[ImgCoord]
        let mask  = rec[ImgMask]
        var x = 0_u32
        var y = 0_u32
        var z = 0_u32
        var layer = 0_u32
        if dims > 0
        {
            x = mem[coord]
        }
        if dims > 1
        {
            y = mem[coord + 1]
        }
        if dims > 2
        {
            z = mem[coord + 2]
        }
        if arrayed
        {
            layer = mem[coord + dims]
        }
        var level = 0_u32
        if (mask & 0x2) != 0
        {
            level = mem[rec[ImgLod]]
        }
        var sample = 0_u32
        if (mask & 0x40) != 0
        {
            sample = mem[rec[ImgSample]]
        }
        if floating
        {
            let texel = texture.fetchFloat(x, y, z, level, layer, sample)
            let lanes = [texel.x, texel.y, texel.z, texel.w]
            for i in Math.min(dstWords, 4)
            {
                f[dst + i] = lanes[i]
            }
        }
        else
        {
            let texel = texture.fetchUint(x, y, z, level, layer, sample)
            for i in Math.min(dstWords, 4)
            {
                mem[dst + i] = texel[i]
            }
        }
    case SpvOp.ImageWrite:
        if lane.helper
        {
            return
        }
        let coord = rec[ImgCoord]
        var x = 0_u32
        var y = 0_u32
        var z = 0_u32
        var layer = 0_u32
        if dims > 0
        {
            x = mem[coord]
        }
        if dims > 1
        {
            y = mem[coord + 1]
        }
        if dims > 2
        {
            z = mem[coord + 2]
        }
        if arrayed
        {
            layer = mem[coord + dims]
        }
        let texel = rec[ImgTexel]
        if floating
        {
            var value = Math.Vector4{0, 0, 0, 0}
            let count = Math.min(dstWords, 4)
            if count > 0
            {
                value.x = f[texel]
            }
            if count > 1
            {
                value.y = f[texel + 1]
            }
            if count > 2
            {
                value.z = f[texel + 2]
            }
            if count > 3
            {
                value.w = f[texel + 3]
            }
            texture.storeFloat(x, y, z, 0, layer, 0, value)
        }
        else
        {
            var value: [4] u32
            for i in Math.min(dstWords, 4)
            {
                value[i] = mem[texel + i]
            }
            texture.storeUint(x, y, z, 0, layer, 0, value)
        }
    case SpvOp.ImageQuerySizeLod, SpvOp.ImageQuerySize:
        var level = 0_u32
        if op == SpvOp.ImageQuerySizeLod
        {
            level = mem[rec[ImgLod]]
        }
        let size = Sampling.size(texture, level)
        var at = 0_u32
        for i in dims
        {
            if image.imageDim == 3 and i == 2
            {
                break
            }
            mem[dst + at] = size[i]
            at += 1
        }

        if arrayed and at < dstWords
        {
            mem[dst + at] = size[3]
        }
    case SpvOp.ImageQueryLevels:
        mem[dst] = Sampling.levels(texture)
    case SpvOp.ImageQuerySamples:
        mem[dst] = Sampling.samples(texture)
    case SpvOp.ImageQueryLod:
        // TEMP: the level of detail query waits for the sampler of SoftGpu.Image.
        f[dst]     = 0.0
        f[dst + 1] = 0.0
    default:
        break
    }
}
