#global namespace SoftGpu.Spirv

using Swag, Core

// Execution of every image instruction: OpImageSample*, OpImageFetch, OpImageGather, OpImageRead,
// OpImageWrite and the OpImageQuery* family.
//
// This file is the only place of the interpreter that names the texture, the sampler and the
// sampling functions of SoftGpu.Image.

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

// Returns the value of a coordinate component for lane `lane` of a quad, divided by the lane's
// projection divisor when `divisor` names a slot.
func quadCoordinate(m: *Machine, lane, slot, divisor: u32)->f32
{
    let words = asF32(m.lanes[lane].mem.storage())
    if divisor == NoValue
    {
        return words[slot]
    }

    return words[slot] / words[divisor]
}

// Returns the derivative of a coordinate component across the lanes of a quad.
//
// The value is the one that lane `laneIndex` and its neighbor along one axis hold at `slot`.
func quadDerivative(m: *Machine, laneIndex, slot, divisor: u32, vertical: bool)->f32
{
    if not m.quad or laneIndex >= 4
    {
        return 0.0
    }

    let far  = vertical ? (laneIndex & 1) + 2 : (laneIndex | 1)
    let near = vertical ? (laneIndex & 1) : (laneIndex & ~1_u32)
    return quadCoordinate(m, far, slot, divisor) - quadCoordinate(m, near, slot, divisor)
}

// Returns a sampler whose comparison flag is set as the instruction asks.
//
// A depth-reference instruction compares and every other instruction does not, whatever the
// descriptor says: the descriptor flag only matters to code that calls the sampler directly.
func samplerFor(sampler: *const Image.Sampler, compare: bool)->Image.Sampler
{
    var result: Image.Sampler
    result.addressU      = sampler.addressU
    result.addressV      = sampler.addressV
    result.addressW      = sampler.addressW
    result.magFilter     = sampler.magFilter
    result.minFilter     = sampler.minFilter
    result.mipFilter     = sampler.mipFilter
    result.maxAnisotropy = sampler.maxAnisotropy
    result.compare       = compare
    result.lodBias       = sampler.lodBias
    result.minLod        = sampler.minLod
    result.maxLod        = sampler.maxLod
    result.borderColor   = sampler.borderColor
    return result
}

// Builds the sampling request of a sample, gather or level of detail query instruction.
//
// Derivatives are those of the normalized coordinates: the quad difference of the coordinates (after
// the projective divide) or the explicit gradients, with no texture size applied.
#[Swag.Safety(.All, false)]
func makeRequest(m: *Machine, mem: [*] u32, laneIndex: u32, rec: [*] u32, dims: u32, arrayed: bool)->Image.SampleRequest
{
    let f     = asF32(mem)
    let s     = asS32(mem)
    let op    = cast(SpvOp, rec[ImgSpvOp])
    let coord = rec[ImgCoord]
    let mask  = rec[ImgMask]
    var req: Image.SampleRequest

    let projective = op == SpvOp.ImageSampleProjImplicitLod or
                     op == SpvOp.ImageSampleProjExplicitLod or
                     op == SpvOp.ImageSampleProjDrefImplicitLod or
                     op == SpvOp.ImageSampleProjDrefExplicitLod
    var divisorSlot = NoValue
    var divisor     = 1.0_f32
    if projective
    {
        divisorSlot = coord + rec[ImgCoordWords] - 1
        divisor     = f[divisorSlot]
    }

    var point = [0.0_f32, 0.0, 0.0]
    for i in dims
    {
        point[i] = f[coord + i] / divisor
    }

    if dims == 1
    {
        // An image of one dimension is a texture of height one, read at the center of its row.
        point[1] = 0.5
    }

    req.coord = {point[0], point[1], point[2]}
    if arrayed
    {
        req.layer = f[coord + dims]
    }

    if rec[ImgDref] != NoValue
    {
        req.reference = f[rec[ImgDref]]
    }

    if op == SpvOp.ImageGather or op == SpvOp.ImageDrefGather
    {
        req.component = rec[ImgComponent] == NoValue ? 0 : mem[rec[ImgComponent]]
    }

    if (mask & 0x1) != 0
    {
        req.bias = f[rec[ImgBias]]
    }

    let implicit = op == SpvOp.ImageSampleImplicitLod or
                   op == SpvOp.ImageSampleDrefImplicitLod or
                   op == SpvOp.ImageSampleProjImplicitLod or
                   op == SpvOp.ImageSampleProjDrefImplicitLod or
                   op == SpvOp.ImageQueryLod
    if (mask & 0x2) != 0
    {
        req.lodMode = .Explicit
        req.lod     = f[rec[ImgLod]]
    }
    else if (mask & 0x4) != 0
    {
        req.lodMode = .Gradient
        var dx = [0.0_f32, 0.0, 0.0]
        var dy = [0.0_f32, 0.0, 0.0]
        for i in dims
        {
            dx[i] = f[rec[ImgGradX] + i]
            dy[i] = f[rec[ImgGradY] + i]
        }

        req.dPdx = {dx[0], dx[1], dx[2]}
        req.dPdy = {dy[0], dy[1], dy[2]}
    }
    else if implicit
    {
        req.lodMode = .Implicit
        var dx = [0.0_f32, 0.0, 0.0]
        var dy = [0.0_f32, 0.0, 0.0]
        for i in dims
        {
            dx[i] = quadDerivative(m, laneIndex, coord + i, divisorSlot, false)
            dy[i] = quadDerivative(m, laneIndex, coord + i, divisorSlot, true)
        }

        req.dPdx = {dx[0], dx[1], dx[2]}
        req.dPdy = {dy[0], dy[1], dy[2]}
    }
    else
    {
        req.lodMode = .Explicit
    }

    if (mask & 0x80) != 0
    {
        req.minLod = f[rec[ImgMinLod]]
    }

    let offsetSlot = (mask & 0x8) != 0 ? rec[ImgConstOffset] : ((mask & 0x10) != 0 ? rec[ImgOffset] : NoValue)
    if offsetSlot != NoValue
    {
        for i in Math.min(rec[ImgOffsetWords], 3)
        {
            req.offset[i] = s[offsetSlot + i]
        }
    }

    return req
}

// Divides the coordinates of a rectangle image, which count texels, by its size.
func normalizeRectangle(texture: *const Image.Texture, req: *Image.SampleRequest)
{
    let width  = cast(f32, texture.width)
    let height = cast(f32, texture.height)
    req.coord = {req.coord.x / width, req.coord.y / height, 0}
    req.dPdx  = {req.dPdx.x / width, req.dPdx.y / height, 0}
    req.dPdy  = {req.dPdy.x / width, req.dPdy.y / height, 0}
}

// Gathers one channel of four texels, each at its own offset (`ConstOffsets`): the texel `(i0, j0)` of the footprint
// that each offset moves.
func gatherOffsets(texture: *const Image.Texture, sampler: *const Image.Sampler, request: Image.SampleRequest, offsets: [*] s32)->Math.Vector4
{
    var req = request
    var values: [4] f32
    for i in 4
    {
        req.offset = [offsets[i * 2], offsets[i * 2 + 1], 0]
        values[i]  = Image.Sampling.gather(texture, sampler, req).w
    }

    return {values[0], values[1], values[2], values[3]}
}

// Stores up to four floats in the destination words of an instruction.
func storeTexel(f: [*] f32, dst, dstWords: u32, texel: Math.Vector4)
{
    let lanes = [texel.x, texel.y, texel.z, texel.w]
    for i in Math.min(dstWords, 4)
    {
        f[dst + i] = lanes[i]
    }
}

// Executes one image instruction for a lane.
//
// `laneIndex` is the position of the lane in its quad, used to find the neighbors that an
// implicit level of detail compares. A descriptor that the bindings leave null reads as zero,
// ignores writes and reports zero sizes.
#[Swag.Safety(.All, false)]
func execImage(mod: *const Module, bindings: IBindings, m: *Machine, lane: *Lane, laneIndex: u32, rec: [*] u32)
{
    let mem       = lane.mem.storage()
    let f         = asF32(mem)
    let s         = asS32(mem)
    let op        = cast(SpvOp, rec[ImgSpvOp])
    let typeIndex = rec[ImgImageType]
    var image     = ref mod.types[typeIndex]
    if image.kind == .SampledImage
    {
        image = ref mod.types[image.elem]
    }

    let dims     = dimensionComponents(image.imageDim)
    let arrayed  = image.imageArrayed != 0
    let sampled  = mod.types[image.sampledType]
    let floating = sampled.kind == .Float
    let handle   = mem + rec[ImgImage]
    let dst      = rec[ImgDst]
    let dstWords = rec[ImgDstWords]

    let imageRes = ref mod.resources[handle[0] >> 4]
    var view: StorageImageView
    if image.imageSampled == 2 or op == SpvOp.ImageRead or op == SpvOp.ImageWrite
    {
        view = resolveStorageImage(bindings, imageRes.set, imageRes.binding, handle[1])
    }
    else
    {
        view.texture = bindings.texture(imageRes.set, imageRes.binding, handle[1])
    }
    let textureMaybe = view.texture
    switch op
    {
    case SpvOp.ImageSampleImplicitLod, SpvOp.ImageSampleExplicitLod,
         SpvOp.ImageSampleDrefImplicitLod, SpvOp.ImageSampleDrefExplicitLod,
         SpvOp.ImageSampleProjImplicitLod, SpvOp.ImageSampleProjExplicitLod,
         SpvOp.ImageSampleProjDrefImplicitLod, SpvOp.ImageSampleProjDrefExplicitLod,
         SpvOp.ImageGather, SpvOp.ImageDrefGather:
        let samplerRes          = ref mod.resources[handle[2] >> 4]
        let samplerMaybe        = bindings.sampler(samplerRes.set, samplerRes.binding, handle[3])
        var texel: Math.Vector4 = {0, 0, 0, 0}
        if textureMaybe != null and samplerMaybe != null
        {
            var req = makeRequest(m, mem, laneIndex, rec, dims, arrayed)
            if image.imageDim == 4
            {
                normalizeRectangle(textureMaybe, ref req)
            }

            let compare = rec[ImgDref] != NoValue
            let sampler = samplerFor(samplerMaybe, compare)
            if (rec[ImgMask] & 0x20) != 0
            {
                texel = gatherOffsets(textureMaybe, ref sampler, req, s + rec[ImgConstOffset])
            }
            else if op == SpvOp.ImageGather or op == SpvOp.ImageDrefGather
            {
                texel = Image.Sampling.gather(textureMaybe, ref sampler, req)
            }
            else
            {
                texel = Image.Sampling.sample(textureMaybe, ref sampler, req)
            }
        }

        if floating
        {
            storeTexel(f, dst, dstWords, texel)
        }
        else
        {
            // An integer image sampled without filtering: the floats hold integers.
            let lanes = [texel.x, texel.y, texel.z, texel.w]
            for i in Math.min(dstWords, 4)
            {
                if sampled.signed
                {
                    s[dst + i] = cast(s32, lanes[i])
                }
                else
                {
                    mem[dst + i] = cast(u32, lanes[i])
                }
            }
        }

    case SpvOp.ImageFetch, SpvOp.ImageRead:
        let coord   = rec[ImgCoord]
        let mask    = rec[ImgMask]
        var texelAt = texelPosition(image, mem, coord)

        var level = 0_u32
        if op == SpvOp.ImageRead
        {
            level = view.level
            texelAt.layer = view.arrayLayer(texelAt.layer)
        }
        else if (mask & 0x2) != 0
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
            var texel: Math.Vector4 = {0, 0, 0, 0}
            if textureMaybe != null
            {
                texel = Image.Sampling.fetch(textureMaybe, texelAt.x, texelAt.y, texelAt.z, level, texelAt.layer, sample)
            }

            storeTexel(f, dst, dstWords, texel)
        }
        else
        {
            var texel = [0_u32, 0, 0, 0]
            if textureMaybe != null
            {
                let texture = textureMaybe
                texel = texture.fetchUint(texelAt.x, texelAt.y, texelAt.z, level, texelAt.layer, sample)
            }

            for i in Math.min(dstWords, 4)
            {
                mem[dst + i] = texel[i]
            }
        }

    case SpvOp.ImageWrite:
        if lane.helper or textureMaybe == null
        {
            return
        }

        let texture = textureMaybe
        let coord   = rec[ImgCoord]
        var texelAt = texelPosition(image, mem, coord)
        texelAt.layer = view.arrayLayer(texelAt.layer)

        var sample = 0_u32
        if (rec[ImgMask] & 0x40) != 0
        {
            sample = mem[rec[ImgSample]]
        }

        let level = view.level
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

            texture.storeFloat(texelAt.x, texelAt.y, texelAt.z, level, texelAt.layer, sample, value)
        }
        else
        {
            var value: [4] u32
            for i in Math.min(dstWords, 4)
            {
                value[i] = mem[texel + i]
            }

            texture.storeUint(texelAt.x, texelAt.y, texelAt.z, level, texelAt.layer, sample, value)
        }

    case SpvOp.ImageQuerySizeLod, SpvOp.ImageQuerySize:
        var size = [0_u32, 0, 0, 0]
        if textureMaybe != null
        {
            var level = 0_u32
            if op == SpvOp.ImageQuerySizeLod
            {
                level = mem[rec[ImgLod]]
            }
            else
            {
                level = view.level
            }

            size = Image.Sampling.size(textureMaybe, level)
            if arrayed and view.layerCount
            {
                size[2] = view.layerCount
            }
        }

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
            mem[dst + at] = size[2]
        }

    case SpvOp.ImageQueryLevels:
        mem[dst] = textureMaybe == null ? 0 : Image.Sampling.levels(textureMaybe)

    case SpvOp.ImageQuerySamples:
        mem[dst] = textureMaybe == null ? 0 : Image.Sampling.samples(textureMaybe)

    case SpvOp.ImageQueryLod:
        var result: Math.Vector2 = {0, 0}
        let samplerRes           = ref mod.resources[handle[2] >> 4]
        let samplerMaybe         = bindings.sampler(samplerRes.set, samplerRes.binding, handle[3])
        if textureMaybe != null and samplerMaybe != null
        {
            let req = makeRequest(m, mem, laneIndex, rec, dims, arrayed)
            result = Image.Sampling.queryLod(textureMaybe, samplerMaybe, req)
        }

        f[dst]     = result.x
        f[dst + 1] = result.y

    default:
        break
    }
}
