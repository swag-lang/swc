// The two traversals of `raytrace.glsl` and of `transparentvisibility.rays.glsl` that follow a ray with a query, whose
// comments explain them: the nearest hit, and the part of the light that goes through the transparent surfaces.
using Swag

alias F32x2 = #simd [2] f32
alias F32x3 = #simd [3] f32
alias F32x4 = #simd [4] f32
alias U32x2 = #simd [2] u32
alias U32x3 = #simd [3] u32
alias U32x4 = #simd [4] u32

struct TracePush
{
    sceneTables: U32x4     // Primitive nodes, vertices, triangles, primitives
    worldTables: U32x4     // Instance nodes, instances, materials, frame constants
    lightTables: U32x4     // The last one is the page shift of the vertices
    passTables:  U32x4     // Rays, results
    passParams:  U32x4     // Number of rays
}

struct TraceFrame
{
    inverseViewProjection, viewProjection, previousViewProjection, environmentRotation: [4] F32x4
    cameraPosition, environment: F32x4
    counts:     U32x4
    topAddress: u64
    jitterStep: F32x2
    lens:       F32x4
}

struct TraceHit
{
    t:            f32
    instance:     u32
    triangle:     u32
    barycentrics: F32x2
}

const TraceNone            = 0xFFFF_FFFF_u32
const TraceProxyBit        = 0x80_0000_u32
const TraceGuardParallel   = 0.5_f32
const TraceMaterialMasked  = 4_u32
const TraceMaterialBlended = 32_u32
const TraceMaterialAlpha   = TraceMaterialMasked | TraceMaterialBlended
const TraceTextureMapping  = 256_u32
const TraceMaterialStride  = 23_u32
const TraceMapBaseColor    = 0_u32
const TraceMapOpacity      = 4_u32

func words(v: F32x4)->U32x4     => cast #bit(U32x4, v)
func cross(a, b: F32x3)->F32x3  => a.yzx * b.zxy - a.zxy * b.yzx
func normalize(v: F32x3)->F32x3 => v * (1 / Swag.sqrt(Swag.vecDot(v, v)))

func traceTriangleRecord(push: *const TracePush, i: u32)->U32x4 => Shader.readBuffer!{U32x4}(0, 2, push.sceneTables.z)[i]
func tracePrimitive(push: *const TracePush, i: u32)->U32x4      => Shader.readBuffer!{U32x4}(0, 2, push.sceneTables.w)[2 * i]
func traceInstance(push: *const TracePush, i: u32)->F32x4       => Shader.readBuffer!{F32x4}(0, 2, push.worldTables.y)[i]
func traceMaterial(push: *const TracePush, i: u32)->F32x4       => Shader.readBuffer!{F32x4}(0, 2, push.worldTables.z)[i]

func traceVertex(push: *const TracePush, index: u32)->F32x4
{
    let shift = push.lightTables.w
    if shift == 0
    {
        return Shader.readBuffer!{F32x4}(0, 2, push.sceneTables.y)[index]
    }

    let descriptor = Shader.readBuffer!{U32x4}(0, 2, push.sceneTables.y)[index >> shift].x
    return Shader.readBuffer!{F32x4}(0, 2, descriptor)[index & ((1_u32 << shift) - 1)]
}

// ------------------------------------------------------------------------------------------------
// Coverage of a surface

func tracePcgStep(state: u32)->u32 => state * #wrap 747796405 + #wrap 2891336453

func tracePcgOutput(state: u32)->u32
{
    let word = ((state >> ((state >> 28) + 4)) ^ state) * #wrap 277803737
    return (word >> 22) ^ word
}

func tracePcg(value: u32)->u32 => tracePcgOutput(tracePcgStep(value))

func traceSampleTexture(texture, sampler: u32, uv: F32x2)->F32x4
{
    return Shader.sampleLevel(Shader.texture2D(0, 0, texture), Shader.sampler(0, 1, sampler), uv, 0)
}

func traceExtraUv(push: *const TracePush, index, coord: u32)->F32x2
{
    let pair = traceVertex(push, index * 3 + (coord == 3 ? 1_u32 : 0))
    return coord == 2 ? pair.zw : pair.xy
}

func traceVertexColor(push: *const TracePush, vertices: U32x3, extra: u32, weights: F32x3)->F32x4
{
    if extra == 0
    {
        return [1, 1, 1, 1]
    }

    let at = (vertices + extra) * 3 + 2
    return traceVertex(push, at.x) * weights.x + traceVertex(push, at.y) * weights.y + traceVertex(push, at.z) * weights.z
}

struct TraceCoordinates
{
    vertices: U32x3
    extra:    u32
    weights:  F32x3
    uv:       F32x2
}

func traceMapCoordinates(push: *const TracePush, hit: TraceCoordinates, coord: u32)->F32x2
{
    if coord == 0 or hit.extra == 0
    {
        return hit.uv
    }

    let at = hit.vertices + hit.extra
    let a  = traceExtraUv(push, at.x, coord)
    let b  = traceExtraUv(push, at.y, coord)
    let c  = traceExtraUv(push, at.z, coord)
    return a * hit.weights.x + b * hit.weights.y + c * hit.weights.z
}

func tracePointUv(push: *const TracePush, coords: TraceCoordinates, material, flags, slot: u32)->F32x2
{
    if flags & (TraceTextureMapping << slot) == 0
    {
        return coords.uv
    }

    let index        = material * TraceMaterialStride + 8 + slot * 2
    let row          = traceMaterial(push, index)
    let uv           = traceMapCoordinates(push, coords, cast(u32, row.w))
    let point: F32x3 = [uv.x, uv.y, 1]
    return [Swag.vecDot(row.xyz, point), Swag.vecDot(traceMaterial(push, index + 1).xyz, point)]
}

func traceVertexUv(push: *const TracePush, index: u32)->F32x2
{
    return [traceVertex(push, index * 3).w, traceVertex(push, index * 3 + 1).w]
}

func traceAlphaCoverage(push: *const TracePush, primitive: U32x4, flags: u32, vertices: U32x3, weights: F32x2)->F32x2
{
    let material       = primitive.z
    let record         = material * TraceMaterialStride
    let first          = 1 - weights.x - weights.y
    let bary: F32x3    = [first, weights.x, weights.y]
    var alpha          = traceMaterial(push, record).w * traceVertexColor(push, vertices, primitive.w, bary).w
    let baseColorEntry = words(traceMaterial(push, record + 3)).x
    let opacity        = traceMaterial(push, record + 5)
    let map            = words(opacity).yz
    if baseColorEntry == 0 and map.x == 0
    {
        return [alpha, opacity.x]
    }

    let uv     = traceVertexUv(push, vertices.x) * first + traceVertexUv(push, vertices.y) * weights.x + traceVertexUv(push, vertices.z) * weights.y
    let coords = TraceCoordinates{vertices, primitive.w, bary, uv}
    if baseColorEntry != 0
    {
        let at = tracePointUv(push, coords, material, flags, TraceMapBaseColor)
        alpha *= traceSampleTexture(baseColorEntry, words(traceMaterial(push, record + 4)).x, at).w
    }

    if map.x != 0
    {
        let at = tracePointUv(push, coords, material, flags, TraceMapOpacity)
        alpha *= traceSampleTexture(map.x, map.y, at).x
    }

    return [alpha, opacity.x]
}

func traceBlendRejects(placement: U32x4, alpha: f32, origin, direction: F32x3, triangle: u32)->bool
{
    if alpha >= 1
    {
        return false
    }

    if alpha <= 0
    {
        return true
    }

    let o    = cast #bit(U32x3, origin)
    let d    = cast #bit(U32x3, direction)
    var seed = tracePcg(o.x + #wrap tracePcg(o.y + #wrap tracePcg(o.z)))
    seed = tracePcg(seed + #wrap d.x + #wrap tracePcg(d.y + #wrap tracePcg(d.z)))
    let face  = tracePcg(placement.x + #wrap tracePcg(triangle))
    let state = tracePcgStep(seed + #wrap tracePcg(placement.y + #wrap face))
    return cast(f32, tracePcgOutput(state) >> 8) / 16777216 >= alpha
}

func traceAlphaRejects(push: *const TracePush, placement, primitive: U32x4, flags: u32, triangle: U32x4, weights: F32x2, origin, direction: F32x3)->bool
{
    let coverage = traceAlphaCoverage(push, primitive, flags, triangle.xyz, weights)
    if flags & TraceMaterialMasked != 0
    {
        return coverage.x < coverage.y
    }

    return traceBlendRejects(placement, coverage.x, origin, direction, triangle.w)
}

// ------------------------------------------------------------------------------------------------
// Candidates

func traceCandidateRejected(push: *const TracePush, query: *const Shader.RayQuery, origin, direction: F32x3)->bool
{
    let instance = Shader.hitCustomIndex(query, .Candidate)
    let flags    = Shader.hitTableOffset(query, .Candidate) & (TraceProxyBit - 1)
    if flags & TraceMaterialAlpha == 0
    {
        return false
    }

    let info      = words(traceInstance(push, instance * 7 + 6))
    let primitive = tracePrimitive(push, info.x)
    let triangle  = primitive.y + Shader.hitPrimitive(query, .Candidate)
    let w         = Shader.hitWeights(query, .Candidate)
    return traceAlphaRejects(push, info, primitive, flags, traceTriangleRecord(push, triangle), w, origin, direction)
}

func traceCandidateGuarded(push: *const TracePush, query: *const Shader.RayQuery, direction: F32x3, guard: F32x4)->bool
{
    if guard.w <= 0 or Shader.hitTableOffset(query, .Candidate) & TraceProxyBit == 0
    {
        return false
    }

    let instance = Shader.hitCustomIndex(query, .Candidate)
    let record   = traceInstance(push, instance * 7 + 6)
    let offset   = record.z
    let height   = Shader.hitDistance(query, .Candidate) * Swag.vecDot(direction, guard.xyz)
    if offset <= 0 or height >= offset
    {
        return false
    }

    let tri    = traceTriangleRecord(push, tracePrimitive(push, words(record).x).y + Shader.hitPrimitive(query, .Candidate))
    let a      = traceVertex(push, tri.x * 3).xyz
    let e1     = traceVertex(push, tri.y * 3).xyz - a
    let e2     = traceVertex(push, tri.z * 3).xyz - a
    let across = cross(e1, e2)
    let w0     = traceInstance(push, instance * 7 + 3)
    let w1     = traceInstance(push, instance * 7 + 4)
    let w2     = traceInstance(push, instance * 7 + 5)
    let normal = normalize(w0.xyz * across.x + w1.xyz * across.y + w2.xyz * across.z)
    return Swag.abs(Swag.vecDot(normal, guard.xyz)) > TraceGuardParallel
}

// ------------------------------------------------------------------------------------------------
// Traversals

func traceHardware(push: *const TracePush, origin, direction: F32x3, farthest: f32, guard: F32x4)->TraceHit
{
    let scene = Shader.readBuffer!{TraceFrame}(0, 2, push.worldTables.w)[0].topAddress
    var query: Shader.RayQuery
    Shader.startRay(ref query, scene, .None, 3, origin, Swag.min(farthest, 1e-6), direction, farthest)
    while Shader.nextCandidate(ref query)
    {
        if not traceCandidateGuarded(push, ref query, direction, guard) and
           not traceCandidateRejected(push, ref query, origin, direction)
        {
            Shader.acceptCandidate(ref query)
        }
    }

    if Shader.hitKind(ref query, .Committed) != .Triangle
    {
        return {farthest, TraceNone, 0, [0, 0]}
    }

    let instance = Shader.hitCustomIndex(ref query, .Committed)
    let info     = words(traceInstance(push, instance * 7 + 6))
    return {
        Shader.hitDistance(ref query, .Committed),
        instance,
        tracePrimitive(push, info.x).y + Shader.hitPrimitive(ref query, .Committed),
        Shader.hitWeights(ref query, .Committed)}
}

func traceTransparentVisibility(push: *const TracePush, origin, direction: F32x3, reach, threshold: f32, guard: F32x4)->f32
{
    const ExactHits = 4_u32
    let scene = Shader.readBuffer!{TraceFrame}(0, 2, push.worldTables.w)[0].topAddress
    var query: Shader.RayQuery
    Shader.startRay(ref query, scene, .FirstHit, 3, origin, Swag.min(reach, 1e-6), direction, reach)
    var visibility  = 1.0_f32
    var partialHits = 0_u32
    while Shader.nextCandidate(ref query)
    {
        if traceCandidateGuarded(push, ref query, direction, guard)
        {
            continue
        }

        let flags = Shader.hitTableOffset(ref query, .Candidate) & (TraceProxyBit - 1)
        if flags & TraceMaterialAlpha == 0
        {
            Shader.acceptCandidate(ref query)
            continue
        }

        let instance  = Shader.hitCustomIndex(ref query, .Candidate)
        let primitive = tracePrimitive(push, words(traceInstance(push, instance * 7 + 6)).x)
        let triangle  = primitive.y + Shader.hitPrimitive(ref query, .Candidate)
        let tri       = traceTriangleRecord(push, triangle).xyz
        let coverage  = traceAlphaCoverage(push, primitive, flags, tri, Shader.hitWeights(ref query, .Candidate))
        if flags & TraceMaterialMasked != 0
        {
            if coverage.x >= coverage.y
            {
                Shader.acceptCandidate(ref query)
            }

            continue
        }

        if coverage.x >= 1
        {
            Shader.acceptCandidate(ref query)
            continue
        }

        if coverage.x <= 0
        {
            continue
        }

        visibility  *= 1 - coverage.x
        partialHits += 1
        if partialHits > ExactHits and visibility <= threshold
        {
            Shader.stopRay(ref query)
            return 0
        }
    }

    if Shader.hitKind(ref query, .Committed) != .None
    {
        return 0
    }

    return partialHits <= ExactHits ? visibility : 1.0_f32
}

#[Swag.Shader.Compute(64)]
func traceNearest(push: TracePush)
{
    let i = Shader.globalInvocationId().x
    if i >= push.passParams.x
    {
        return
    }

    let rays = Shader.buffer!{F32x4}(0, 2, push.passTables.x)
    let from = rays[i * 3]
    let hit  = traceHardware(ref push, from.xyz, rays[i * 3 + 1].xyz, from.w, rays[i * 3 + 2])
    Shader.buffer!{F32x4}(0, 2, push.passTables.y)[i] = [
        hit.t,
        cast #bit(f32, hit.instance),
        cast #bit(f32, hit.triangle),
        hit.barycentrics.x + hit.barycentrics.y]
}

#[Swag.Shader.Compute(64)]
func traceVeil(push: TracePush)
{
    let i = Shader.globalInvocationId().x
    if i >= push.passParams.x
    {
        return
    }

    let rays = Shader.buffer!{F32x4}(0, 2, push.passTables.x)
    let from = rays[i * 3]
    let way  = rays[i * 3 + 1]
    Shader.buffer!{F32x4}(0, 2, push.passTables.y)[i].x = traceTransparentVisibility(ref push, from.xyz, way.xyz, from.w, way.w, rays[i * 3 + 2])
}
