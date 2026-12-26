#global internal
#global namespace Shading

const GpuParticleGroup         = 64_u32
const GpuParticleSurvivors     = 0_u32
const GpuParticleEmitted       = 1_u32
const GpuParticleDispatchWord  = 2_u32
const GpuParticleSpawnRejected = GpuParticleDispatchWord + 3
const GpuParticleControlWords  = GpuParticleSpawnRejected + 1

// The first four words are the indirect draw; the remaining words describe that draw.
const GpuParticleDrawLive         = 4_u32
const GpuParticleDrawSpawnReject  = 5_u32
const GpuParticleDrawBudgetReject = 6_u32
const GpuParticleDrawCoverage     = 7_u32
const GpuParticleDrawWords        = 8_u32

// The first three vectors match the sprite draw record. In simulation, effect.zw
// hold the final radius and remaining lifetime.
struct GpuParticleState
{
    sphere:   F32x4
    color:    F32x4
    effect:   F32x4
    velocity: F32x4
}

struct GpuParticleReset
{
    counts: u32
}

struct GpuParticleStep
{
    wind:         WindSample
    acceleration: F32x4
    seconds:      f32
    dragStep:     f32
    capacity:     u32
    input:        u32
    inputCounts:  u32
    output:       u32
    outputCounts: u32
    spawnCount:   u32
}

struct GpuParticleCull
{
    projection: Columns4x4
    size:       U32x2
    state:      u32
    counts:     u32
    records:    u32
    arguments:  u32
    capacity:   u32
    budget:     u32
    scratch:    u32
}

private func liveParticleCount(descriptor: u32)->u32
{
    let counts = bufferAt!{u32}(descriptor)
    return counts[GpuParticleSurvivors] + counts[GpuParticleEmitted]
}

#[Swag.Shader(.Compute), Swag.Workgroup(1)]
func resetGpuParticlePool(push: GpuParticleReset)
{
    let counts = writableAt!{u32}(push.counts)
    counts[GpuParticleSurvivors]        = 0
    counts[GpuParticleEmitted]          = 0
    counts[GpuParticleDispatchWord]     = 0
    counts[GpuParticleDispatchWord + 1] = 1
    counts[GpuParticleDispatchWord + 2] = 1
    counts[GpuParticleSpawnRejected]    = 0
}

#[Swag.Shader(.Compute), Swag.Workgroup(GpuParticleGroup)]
func stepGpuParticles(push: GpuParticleStep)
{
    let id       = Swag.Gpu.globalInvocationId().x
    let emitting = push.spawnCount != 0
    let counts   = writableAt!{u32}(push.outputCounts)
    var base:  u32
    var limit: u32
    if emitting
    {
        // The survivor pass has finished before emission. Its count stays fixed
        // through this dispatch, so the accepted prefix is independent of lane order.
        base  = counts[GpuParticleSurvivors]
        limit = Swag.min(push.spawnCount, push.capacity - base)
        if id == 0
        {
            counts[GpuParticleSpawnRejected] = push.spawnCount - limit
        }
    }
    else
    {
        limit = liveParticleCount(push.inputCounts)
    }

    if id >= limit
    {
        return
    }

    var particle  = bufferAt!{GpuParticleState}(push.input)[id]
    let remaining = particle.effect.w - push.seconds
    if remaining <= 0
    {
        return
    }

    if push.seconds > 0
    {
        var velocity = particle.velocity.xyz + push.acceleration.xyz * push.seconds
        if push.dragStep > 0
        {
            velocity += (sampleWind(push.wind, particle.sphere.xyz) - velocity) * push.dragStep
        }

        let position = particle.sphere.xyz + velocity * push.seconds
        let ratio    = remaining / particle.effect.w
        let radius   = particle.sphere.w * ratio + particle.effect.z * (1 - ratio)
        if not (Swag.abs(position.x) <= Swag.F32.Max and
                Swag.abs(position.y) <= Swag.F32.Max and
                Swag.abs(position.z) <= Swag.F32.Max and
                radius > 0 and
                radius <= Swag.F32.Max)
        {
            return
        }

        particle.velocity = withAlpha(velocity, 0)
        particle.sphere   = withAlpha(position, radius)
        particle.color.w  *= ratio
        particle.effect.w = remaining
    }

    let counter = emitting ? GpuParticleEmitted : GpuParticleSurvivors
    let slot    = base + Swag.Gpu.atomicAdd(ref counts[counter], 1)
    writableAt!{GpuParticleState}(push.output)[slot] = particle
    if slot % GpuParticleGroup == 0
    {
        // One slot publishes the indirect size of each group the live list reaches.
        discard Swag.Gpu.atomicMax(ref counts[GpuParticleDispatchWord], slot / GpuParticleGroup + 1)
    }
}

#[Swag.Shader(.Compute), Swag.Workgroup(1)]
func resetGpuParticleDraw(push: GpuParticleCull)
{
    let args = writableAt!{u32}(push.arguments)
    args[0]                           = 0
    args[1]                           = 1
    args[2]                           = 0
    args[3]                           = 0
    args[GpuParticleDrawLive]         = 0
    args[GpuParticleDrawSpawnReject]  = 0
    args[GpuParticleDrawBudgetReject] = 0
    args[GpuParticleDrawCoverage]     = 0
    if push.counts != 0
    {
        args[GpuParticleDrawLive]        = liveParticleCount(push.counts)
        args[GpuParticleDrawSpawnReject] = bufferAt!{u32}(push.counts)[GpuParticleSpawnRejected]
    }
}

private func particleOutside(plane: F32x4, sphere: F32x4)->bool
{
    // Match the CPU's world-space bounding box, which encloses the radial sprite.
    let reach = Swag.vecReduceAdd(Swag.abs(plane.xyz)) * sphere.w
    let value = Swag.vecDot(plane.xyz, sphere.xyz) + plane.w
    return value < -reach
}

private func visibleGpuParticle(particle: GpuParticleState, m: Columns4x4)->bool
{
    if particle.color.w <= 0
    {
        return false
    }

    let x: F32x4 = [m[0].x, m[1].x, m[2].x, m[3].x]
    let y: F32x4 = [m[0].y, m[1].y, m[2].y, m[3].y]
    let z: F32x4 = [m[0].z, m[1].z, m[2].z, m[3].z]
    let w: F32x4 = [m[0].w, m[1].w, m[2].w, m[3].w]
    return not (particleOutside(w + x, particle.sphere) or
                particleOutside(w - x, particle.sphere) or
                particleOutside(w + y, particle.sphere) or
                particleOutside(w - y, particle.sphere) or
                particleOutside(w + z, particle.sphere) or
                particleOutside(w - z, particle.sphere))
}

private func particlePixelCost(sphere: F32x4, view: Columns4x4, size: U32x2)->u32
{
    let right       = normalize([view[0].x, view[1].x, view[2].x])
    let up          = normalize([view[0].y, view[1].y, view[2].y])
    let center      = transform(view, withAlpha(sphere.xyz, 1))
    let x           = transform(view, withAlpha(right * sphere.w, 0))
    let y           = transform(view, withAlpha(up * sphere.w, 0))
    let corners     = [center - x - y, center + x - y, center + x + y, center - x + y]
    var low:  F32x2 = [1, 1]
    var high: F32x2 = [-1, -1]
    for corner in corners
    {
        // The clipped footprint may cover the view if the sprite crosses the near plane.
        if not (corner.w > 1e-5 and corner.w < 1e25 and corner.z > -corner.w)
        {
            return size.x * size.y
        }

        let ndc = corner.xy / corner.w
        low  = Swag.min(low, ndc)
        high = Swag.max(high, ndc)
    }

    let pixels = cast(F32x2, size)
    let first  = clamp(Swag.floor((low * 0.5 + 0.5) * pixels) - 1, splat2(0), pixels)
    let last   = clamp(Swag.ceil((high * 0.5 + 0.5) * pixels) + 1, splat2(0), pixels)
    let extent = cast(U32x2, Swag.max(last - first, splat2(0)))
    return extent.x * extent.y
}

// Each slot stores its cost and exclusive local prefix. The tail stores one sum per group.
private groupshared var ParticleCosts: [GpuParticleGroup] u32

#[Swag.Shader(.Compute), Swag.Workgroup(GpuParticleGroup)]
func measureGpuParticleCoverage(push: GpuParticleCull)
{
    let id   = Swag.Gpu.globalInvocationId().x
    let lane = Swag.Gpu.localInvocationId().x
    let live = liveParticleCount(push.counts)
    var cost: u32
    if id < live
    {
        let particle = bufferAt!{GpuParticleState}(push.state)[id]
        if visibleGpuParticle(particle, push.projection)
        {
            cost = particlePixelCost(particle.sphere, push.projection, push.size)
        }
    }

    ParticleCosts[lane] = cost <= push.budget ? cost : 0
    Swag.Gpu.workgroupBarrier()
    let scratch = writableAt!{u32}(push.scratch)
    if lane == 0
    {
        var sum = 0_u32
        for i in GpuParticleGroup
        {
            let next = ParticleCosts[i]
            ParticleCosts[i] = sum
            sum += Swag.min(push.budget - sum, next)
        }

        scratch[2 * push.capacity + id / GpuParticleGroup] = sum
    }

    Swag.Gpu.workgroupBarrier()
    if id < live
    {
        scratch[2 * id]     = cost
        scratch[2 * id + 1] = ParticleCosts[lane]
    }
}

#[Swag.Shader(.Compute), Swag.Workgroup(1)]
func prefixGpuParticleCoverage(push: GpuParticleCull)
{
    let groups  = bufferAt!{u32}(push.counts)[GpuParticleDispatchWord]
    let scratch = writableAt!{u32}(push.scratch)
    var sum     = 0_u32
    for group in groups
    {
        let index = 2 * push.capacity + group
        let next  = scratch[index]
        scratch[index] = sum
        sum += Swag.min(push.budget - sum, next)
    }
}

#[Swag.Shader(.Compute), Swag.Workgroup(GpuParticleGroup)]
func compactGpuParticles(push: GpuParticleCull)
{
    let id = Swag.Gpu.globalInvocationId().x
    if id >= liveParticleCount(push.counts)
    {
        return
    }

    let particle = bufferAt!{GpuParticleState}(push.state)[id]
    let args     = writableAt!{u32}(push.arguments)
    if push.budget != 0
    {
        let costs = bufferAt!{u32}(push.scratch)
        let cost  = costs[id * 2]
        if cost == 0
        {
            return
        }

        let local    = costs[id * 2 + 1]
        let previous = costs[2 * push.capacity + id / GpuParticleGroup]
        if cost > push.budget or local > push.budget - cost or previous > push.budget - cost - local
        {
            discard Swag.Gpu.atomicAdd(ref args[GpuParticleDrawBudgetReject], 1)
            return
        }

        discard Swag.Gpu.atomicAdd(ref args[GpuParticleDrawCoverage], cost)
    }
    else if not visibleGpuParticle(particle, push.projection)
    {
        return
    }

    let vertex = Swag.Gpu.atomicAdd(ref args[0], 6)
    writableAt!{ParticleRecord}(push.records)[vertex / 6] = {particle.sphere, particle.color, [particle.effect.x, particle.effect.y, 0, 0]}
}
