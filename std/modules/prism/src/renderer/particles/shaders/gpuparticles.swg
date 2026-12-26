#global internal
#global namespace Shading

// The first three vectors match the sprite draw record. In simulation, effect.zw
// hold the final radius and the remaining lifetime, which is zero for a free slot.
struct GpuParticleState
{
    sphere:   F32x4
    color:    F32x4
    effect:   F32x4
    velocity: F32x4
}

struct GpuParticleStep
{
    wind:         WindSample
    acceleration: F32x4
    seconds:      f32
    dragStep:     f32
    capacity:     u32
    initialize:   u32
    state:        u32
    spawns:       u32
    firstSpawn:   u32
    spawnCount:   u32
}

struct GpuParticleCull
{
    projection: Columns4x4
    capacity:   u32
    state:      u32
    records:    u32
    arguments:  u32
}

#[Swag.Shader(.Compute), Swag.Workgroup(64)]
func stepGpuParticles(push: GpuParticleStep)
{
    let id = Swag.Gpu.globalInvocationId().x
    if id >= push.capacity
    {
        return
    }

    var particle: GpuParticleState
    let spawn = (id + push.capacity - push.firstSpawn) % push.capacity
    let state = writableAt!{GpuParticleState}(push.state)
    if spawn < push.spawnCount
    {
        particle = bufferAt!{GpuParticleState}(push.spawns)[spawn]
    }
    else if push.initialize == 0
    {
        particle = state[id]
        if particle.effect.w <= 0
        {
            return
        }
    }

    let remaining = particle.effect.w - push.seconds
    if remaining <= 0
    {
        particle.effect.w = 0
    }
    else if push.seconds > 0
    {
        var velocity = particle.velocity.xyz + push.acceleration.xyz * push.seconds
        if push.dragStep > 0
        {
            velocity += (sampleWind(push.wind, particle.sphere.xyz) - velocity) * push.dragStep
        }

        let position = particle.sphere.xyz + velocity * push.seconds
        let ratio    = remaining / particle.effect.w
        let radius   = particle.sphere.w * ratio + particle.effect.z * (1 - ratio)
        particle.velocity = withAlpha(velocity, 0)
        particle.sphere   = withAlpha(position, radius)
        particle.color.w *= ratio
        particle.effect.w = remaining
        if not (Swag.abs(position.x) <= Swag.F32.Max and Swag.abs(position.y) <= Swag.F32.Max and
                Swag.abs(position.z) <= Swag.F32.Max and radius > 0 and radius <= Swag.F32.Max)
        {
            particle.effect.w = 0
        }
    }

    state[id] = particle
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

#[Swag.Shader(.Compute), Swag.Workgroup(64)]
func compactGpuParticles(push: GpuParticleCull)
{
    let id = Swag.Gpu.globalInvocationId().x
    if id >= push.capacity
    {
        return
    }

    let particle = bufferAt!{GpuParticleState}(push.state)[id]
    if particle.effect.w <= 0 or particle.color.w <= 0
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
