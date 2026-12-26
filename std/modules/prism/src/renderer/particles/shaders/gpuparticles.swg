#global internal
#global namespace Shading

const GpuParticleGroup         = 64_u32
const GpuParticleSurvivors     = 0_u32
const GpuParticleEmitted       = 1_u32
const GpuParticleDispatchWord  = 2_u32
const GpuParticleControlWords  = GpuParticleDispatchWord + 3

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
    state:      u32
    counts:     u32
    records:    u32
    arguments:  u32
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
    counts[GpuParticleDispatchWord]    = 0
    counts[GpuParticleDispatchWord + 1] = 1
    counts[GpuParticleDispatchWord + 2] = 1
}

#[Swag.Shader(.Compute), Swag.Workgroup(GpuParticleGroup)]
func stepGpuParticles(push: GpuParticleStep)
{
    let id = Swag.Gpu.globalInvocationId().x
    let emitting = push.spawnCount != 0
    let counts   = writableAt!{u32}(push.outputCounts)
    var base: u32
    var limit: u32
    if emitting
    {
        // The survivor pass has finished before emission. Its count stays fixed
        // through this dispatch, so the accepted prefix is independent of lane order.
        base  = counts[GpuParticleSurvivors]
        limit = Swag.min(push.spawnCount, push.capacity - base)
    }
    else
    {
        limit = liveParticleCount(push.inputCounts)
    }

    if id >= limit
    {
        return
    }

    var particle = bufferAt!{GpuParticleState}(push.input)[id]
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
        if not (Swag.abs(position.x) <= Swag.F32.Max and Swag.abs(position.y) <= Swag.F32.Max and
                Swag.abs(position.z) <= Swag.F32.Max and radius > 0 and radius <= Swag.F32.Max)
        {
            return
        }

        particle.velocity = withAlpha(velocity, 0)
        particle.sphere   = withAlpha(position, radius)
        particle.color.w *= ratio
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
    args[0] = 0
    args[1] = 1
    args[2] = 0
    args[3] = 0
}

private func particleOutside(plane: F32x4, sphere: F32x4)->bool
{
    // Match the CPU's world-space bounding box, which encloses the billboard.
    let reach = Swag.vecReduceAdd(Swag.abs(plane.xyz)) * sphere.w
    let value = Swag.vecDot(plane.xyz, sphere.xyz) + plane.w
    return value < -reach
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
    if particle.color.w <= 0
    {
        return
    }

    let m = push.projection
    let x: F32x4 = [m[0].x, m[1].x, m[2].x, m[3].x]
    let y: F32x4 = [m[0].y, m[1].y, m[2].y, m[3].y]
    let z: F32x4 = [m[0].z, m[1].z, m[2].z, m[3].z]
    let w: F32x4 = [m[0].w, m[1].w, m[2].w, m[3].w]
    if particleOutside(w + x, particle.sphere) or particleOutside(w - x, particle.sphere) or
       particleOutside(w + y, particle.sphere) or particleOutside(w - y, particle.sphere) or
       particleOutside(w + z, particle.sphere) or particleOutside(w - z, particle.sphere)
    {
        return
    }

    let vertex = Swag.Gpu.atomicAdd(ref writableAt!{u32}(push.arguments)[0], 6)
    writableAt!{ParticleRecord}(push.records)[vertex / 6] = {particle.sphere, particle.color, [particle.effect.x, particle.effect.y, 0, 0]}
}
