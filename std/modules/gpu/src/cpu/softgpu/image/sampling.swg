#global #[Swag.StrictSafety]
#global namespace SoftGpu.Image
#global export

using Core

// How [[Gpu.SoftGpu.Image.Sampling.sample]] picks the level of detail.
enum LodMode
{
    Implicit     // From `dPdx` and `dPdy`, the derivatives of the coordinates between neighbouring pixels, plus `bias`.
    Explicit     // `lod` is the level of detail, as `textureLod`.
    Gradient     // From `dPdx` and `dPdy` given by the caller, as `textureGrad`.
}

// One sampling operation: where to read a texture and how to choose the mip level.
//
// The coordinate is `(coord.x, coord.y)` for a 2D image or array, `coord` for a 3D texture, and a
// direction `coord` for a cube or an array of cubes. Coordinates and derivatives are normalized: the texture size is
// applied by the sampler. Unused fields stay zero.
struct SampleRequest
{
    public
    {
        coord:     Math.Vector3                  // Normalized coordinates, or the direction for a cube.
        layer:     f32                           // Layer of an array texture, or cube of a cube array, rounded to nearest even and clamped.
        lodMode:   LodMode = .Implicit           // How the level of detail is chosen.
        lod:       f32                           // Level of detail of the `Explicit` mode.
        bias:      f32                           // Level of detail bias of the `Implicit` mode.
        minLod:    f32     = Swag.F32.NegInf     // Smallest level of detail that the operation uses, besides the one of the sampler.
        dPdx:      Math.Vector3                  // Derivative of `coord` along screen x, for `Implicit` and `Gradient`.
        dPdy:      Math.Vector3                  // Derivative of `coord` along screen y, for `Implicit` and `Gradient`.
        reference: f32                           // Depth reference of a comparing sampler.
        offset:    [3] s32                       // Constant texel offset added to every tap; not for a cube.
        component: u32                           // Channel `gather` returns, from zero to three.
    }
}

// Reads textures the way a shader does, following the Vulkan 1.3 sampling rules.
//
// Floating-point operations use Core.Math. Texel weights are exact `f32` fractions, not the
// 8-bit fixed-point weights of a GPU. The derivatives of a request are those of the normalized
// coordinates.
namespace Sampling
{
    // Samples a texture at the coordinates of a request.
    //
    // The level of detail is `log2` of the larger footprint axis, plus the sampler and request bias,
    // clamped to the sampler range. With `maxAnisotropy` of two or more on a 2D texture, `n`
    // taps are spread along the major axis of the footprint, at `(i / (n + 1) - 1/2)` of its length
    // for `i` from one to `n` in this order, with `n = min(ceil(major / minor), floor(maxAnisotropy))`
    // (at most 16) and the level of detail of `major / n`; their results are summed in order and
    // divided by `n`. Cube faces are filtered seamlessly across edges.
    //
    // A comparing sampler compares the reference with each texel before filtering and returns the
    // filtered comparison results in the first channel. A texture of an integer format returns its
    // integers converted to floats and should be read with [[Gpu.SoftGpu.Image.Texture.fetchUint]].
    func sample(texture: *const Texture, sampler: *const Sampler, request: SampleRequest)->Math.Vector4
    {
        let plan = makePlan(texture, sampler, request)
        if plan.count == 1
        {
            return plan.probe.mip(plan.u, plan.v, plan.w, plan.lod)
        }

        var sum: Math.Vector4 = {0, 0, 0, 0}
        let count = cast(f32, plan.count)
        for index in 1 to plan.count
        {
            let step  = cast(f32, index) / (count + 1) - 0.5
            let texel = plan.probe.mip(Math.mulAdd(plan.du, step, plan.u), Math.mulAdd(plan.dv, step, plan.v), plan.w, plan.lod)
            sum.x += texel.x
            sum.y += texel.y
            sum.z += texel.z
            sum.w += texel.w
        }

        return {sum.x / count, sum.y / count, sum.z / count, sum.w / count}
    }

    // Gathers one channel of the four texels a bilinear sample would blend.
    //
    // The result is the texels `(i0, j1)`, `(i1, j1)`, `(i1, j0)` and `(i0, j0)` in that order, where
    // `i0 = floor(u * width - 1/2)`, `i1 = i0 + 1` and `j` likewise, so the first is the
    // bottom-left of the footprint. `request.component` picks the channel; a comparing sampler gathers
    // the comparison results instead. The level is zero, or the one an explicit level of detail
    // selects with the nearest mip rule.
    func gather(texture: *const Texture, sampler: *const Sampler, request: SampleRequest)->Math.Vector4
    {
        let plan  = makePlan(texture, sampler, request)
        let last  = cast(s32, texture.levels) - 1
        var level = 0
        if request.lodMode == .Explicit and last > 0 and plan.lod > 0.5
        {
            level = Math.clamp(-floorIndex(-(plan.lod + 0.5)) - 1, 0, last)
        }

        let ul = cast(u32, level)
        let fx = Math.mulAdd(plan.u, cast(f32, texture.levelWidth(ul)), -0.5)
        let fy = Math.mulAdd(plan.v, cast(f32, texture.levelHeight(ul)), -0.5)
        let i0 = floorIndex(fx) + plan.probe.offsetX
        let j0 = floorIndex(fy) + plan.probe.offsetY
        let taps: [4] Math.Vector4 = [
            plan.probe.gatherTap(ul, i0, j0 + 1),
            plan.probe.gatherTap(ul, i0 + 1, j0 + 1),
            plan.probe.gatherTap(ul, i0 + 1, j0),
            plan.probe.gatherTap(ul, i0, j0)]

        let channel = sampler.compare ? 0 : request.component
        var values: [4] f32
        for index in 4
        {
            switch channel
            {
            case 0:  values[index] = taps[index].x
            case 1:  values[index] = taps[index].y
            case 2:  values[index] = taps[index].z
            default: values[index] = taps[index].w
            }
        }

        return {values[0], values[1], values[2], values[3]}
    }

    // Reads one texel without filtering, as `texelFetch`: out-of-range reads give transparent black.
    func fetch(texture: *const Texture, x, y, z: s32, level, layer, sample: u32)->Math.Vector4
    {
        return texture.fetchFloat(x, y, z, level, layer, sample)
    }

    // Returns the size of a level as width, height and depth or layer count, with the fourth value zero.
    //
    // A 3D texture gives its slices in the third value, an array its layers or cubes, and a plain image or
    // a cube one. A level that does not exist gives all zeros.
    func size(texture: *const Texture, level: u32)->[4] u32
    {
        if level >= texture.levels
        {
            return [0, 0, 0, 0]
        }

        var third = 1_u32
        if texture.dimension == .Texture3D
        {
            third = texture.levelDepth(level)
        }
        else if texture.dimension == .Array2D
        {
            third = texture.layers
        }
        else if texture.dimension == .CubeArray
        {
            third = texture.layers / 6
        }

        return [texture.levelWidth(level), texture.levelHeight(level), third, 0]
    }

    // Returns the number of mip levels of a texture.
    func levels(texture: *const Texture)->u32 => texture.levels

    // Returns the number of samples per texel of a texture.
    func samples(texture: *const Texture)->u32 => texture.samples

    // Returns the level of detail a sample would use, as `textureQueryLod`.
    //
    // The first value is the mip level that would be read, as a fraction with a linear mip filter and
    // zero without mip filtering; the second is the level of detail after the sampler bias and
    // clamp but before the limit to the levels of the texture.
    func queryLod(texture: *const Texture, sampler: *const Sampler, request: SampleRequest)->Math.Vector2
    {
        let plan       = makePlan(texture, sampler, request)
        let last       = cast(f32, texture.levels - 1)
        var level: f32 = 0
        if sampler.mipFilter == .Nearest and plan.lod > 0.5
        {
            level = cast(f32, Math.clamp(-floorIndex(-(plan.lod + 0.5)) - 1, 0, cast(s32, last)))
        }
        else if sampler.mipFilter == .Linear
        {
            level = Math.clamp(plan.lod, 0, last)
        }

        return {level, plan.lod}
    }
}
