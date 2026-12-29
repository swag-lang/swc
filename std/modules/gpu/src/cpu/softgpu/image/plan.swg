#global #[Swag.StrictSafety]
#global namespace SoftGpu.Image
#global internal

using Core

const MaxSamplerAnisotropy = 16

// Everything the sampler decided before reading texels.
internal struct Plan
{
    probe:  Probe
    u:      f32     // Coordinate used by taps: face `s` for a cube.
    v:      f32     // Face `t` for a cube.
    w:      f32
    lod:    f32     // Level of detail clamped to the sampler range.
    rawLod: f32     // Level of detail before the clamp to the sampler range.
    count:  u32     // Anisotropic taps along the major axis, at least one.
    du:     f32     // Normalized step along the major axis of the footprint.
    dv:     f32
}

// Projection of a cube direction on its face.
internal struct CubeCoord
{
    face: u32
    s:    f32
    t:    f32
    ds:   Math.Vector2     // Derivatives of `s` along screen x and y, in that order.
    dt:   Math.Vector2     // Derivatives of `t` along screen x and y.
}

// Selects the face of a cube direction and its derivatives. The face is the one of the largest
// magnitude; X wins a tie with Y or Z and Y wins a tie with Z.
func projectCube(direction, dx, dy: Math.Vector3)->CubeCoord
{
    let r: [3] f32 = [direction.x, direction.y, direction.z]
    let ax         = Math.abs(direction.x)
    let ay         = Math.abs(direction.y)
    let az         = Math.abs(direction.z)
    var face       = 0_u32
    if ax >= ay and ax >= az
    {
        face = r[0] < 0 ? 1 : 0
    }
    else if ay >= az
    {
        face = r[1] < 0 ? 3 : 2
    }
    else
    {
        face = r[2] < 0 ? 5 : 4
    }

    let mAxis     = CubeMajorAxis[face]
    let sAxis     = CubeSAxis[face]
    let tAxis     = CubeTAxis[face]
    let msign     = cast(f32, CubeMajorSign[face])
    let ssign     = cast(f32, CubeSSign[face])
    let tsign     = cast(f32, CubeTSign[face])
    let magnitude = msign * r[mAxis]
    let sc        = ssign * r[sAxis]
    let tc        = tsign * r[tAxis]

    var result: CubeCoord = {face: face, s: 0.5, t: 0.5}
    if Math.isNaN(magnitude) or magnitude <= 0
    {
        return result
    }

    result.s = (sc / magnitude + 1) * 0.5
    result.t = (tc / magnitude + 1) * 0.5

    let derivatives: [2] [3] f32 = [[dx.x, dx.y, dx.z], [dy.x, dy.y, dy.z]]
    let squared = magnitude * magnitude
    for index in 2
    {
        let dm   = msign * derivatives[index][mAxis]
        let ds   = ssign * derivatives[index][sAxis]
        let dt   = tsign * derivatives[index][tAxis]
        let dsdx = Math.mulAdd(ds, magnitude, -(sc * dm)) / squared * 0.5
        let dtdx = Math.mulAdd(dt, magnitude, -(tc * dm)) / squared * 0.5
        if index == 0
        {
            result.ds.x = dsdx
            result.dt.x = dtdx
        }
        else
        {
            result.ds.y = dsdx
            result.dt.y = dtdx
        }
    }

    return result
}

// Returns the layer that a coordinate selects among `count`: rounded to the nearest even, then clamped.
#[Swag.Inline]
func layerOf(coordinate: f32, count: u32)->u32
{
    return cast(u32, Math.clamp(cast(s32, Math.roundEven(coordinate)), 0, cast(s32, count) - 1))
}

// Decides the filtering of a sample: the coordinates and face, the level of detail and the
// anisotropic taps.
func makePlan(texture: *const Texture, sampler: *const Sampler, request: SampleRequest)->Plan
    where result from texture or sampler
{
    var probe: Probe = {
        texture: texture,
        sampler: sampler,
        layer: 0,
        cube: texture.dimension == .Cube or texture.dimension == .CubeArray,
        volume: texture.dimension == .Texture3D,
        reference: request.reference,
        offsetX: request.offset[0],
        offsetY: request.offset[1],
        offsetZ: request.offset[2]}

    // Gradient of the normalized coordinates along screen x and y, in texels of level zero.
    let width  = cast(f32, texture.width)
    let height = cast(f32, texture.height)
    let depth  = probe.volume ? cast(f32, texture.depth) : 1
    var dudx   = request.dPdx.x
    var dvdx   = request.dPdx.y
    var dwdx   = request.dPdx.z
    var dudy   = request.dPdy.x
    var dvdy   = request.dPdy.y
    var dwdy   = request.dPdy.z
    var u      = request.coord.x
    var v      = request.coord.y
    if probe.cube
    {
        let projected = projectCube(request.coord, request.dPdx, request.dPdy)
        probe.layer = projected.face
        if texture.dimension == .CubeArray
        {
            probe.first = layerOf(request.layer, texture.layers / 6) * 6
        }

        u    = projected.s
        v    = projected.t
        dudx = projected.ds.x
        dvdx = projected.dt.x
        dudy = projected.ds.y
        dvdy = projected.dt.y
        dwdx = 0
        dwdy = 0
    }
    else if texture.dimension == .Array2D
    {
        probe.layer = layerOf(request.layer, texture.layers)
    }

    var base  = request.lod
    var count = 1_u32
    var du    = 0.0_f32
    var dv    = 0.0_f32
    if request.lodMode != .Explicit
    {
        let mux    = dudx * width
        let mvx    = dvdx * height
        let mwx    = dwdx * depth
        let muy    = dudy * width
        let mvy    = dvdy * height
        let mwy    = dwdy * depth
        let rhoX   = Math.sqrt(Math.mulAdd(mwx, mwx, Math.mulAdd(mvx, mvx, mux * mux)))
        let rhoY   = Math.sqrt(Math.mulAdd(mwy, mwy, Math.mulAdd(mvy, mvy, muy * muy)))
        let rhoMax = rhoX > rhoY ? rhoX : rhoY
        let rhoMin = rhoX > rhoY ? rhoY : rhoX
        let planar = texture.dimension == .Texture2D or texture.dimension == .Array2D
        if sampler.maxAnisotropy >= 2 and planar and rhoMax > 0
        {
            let cap  = Math.clamp(Math.floorS32(sampler.maxAnisotropy), 1, MaxSamplerAnisotropy)
            var taps = cap
            if rhoMin > 0
            {
                taps = Math.clamp(Math.ceilS32(rhoMax / rhoMin), 1, cap)
            }

            count = cast(u32, taps)
            base  = Math.log2(rhoMax / cast(f32, taps))
            du    = rhoX > rhoY ? dudx : dudy
            dv    = rhoX > rhoY ? dvdx : dvdy
        }
        else
        {
            base = Math.log2(rhoMax)
        }
    }

    var rawLod = base + sampler.lodBias
    if request.lodMode == .Implicit
    {
        rawLod += request.bias
    }

    // A sampler that ends below the level that the request asks for gives that level.
    var lod = Math.clamp(rawLod, sampler.minLod, sampler.maxLod)
    if request.minLod > lod
    {
        lod = request.minLod
    }

    return {
        probe: probe,
        u: u,
        v: v,
        w: request.coord.z,
        lod: lod,
        rawLod: rawLod,
        count: count,
        du: du,
        dv: dv}
}
