using Swag

alias F32x3 = #simd [3] f32
alias F32x4 = #simd [4] f32

struct Light
{
    position:  F32x3
    range:     f32
    color:     F32x3
    cone:      f32
    direction: F32x3
    bias:      f32
}

struct Surface
{
    position:  F32x3
    roughness: f32
    normal:    F32x3
    metal:     f32
    albedo:    F32x3
    occlusion: f32
}

struct LightPush
{
    matrix:      [16] f32
    eye:         F32x4
    lights:      u32
    count:       u32
    surfaces:    u32
    destination: u32
}

func shade(light: Light, surface: Surface, view: F32x3)->F32x3
{
    let offset   = light.position - surface.position
    let distance = Swag.vecLength(offset)
    if distance > light.range
    {
        return [0, 0, 0]
    }

    let direction = Swag.vecNormalized(offset)
    let nl        = Swag.vecDot(surface.normal, direction)
    if nl <= 0
    {
        return [0, 0, 0]
    }

    let half        = Swag.vecNormalized(direction + view)
    let nh          = Swag.max(Swag.vecDot(surface.normal, half), 0)
    let vh          = Swag.max(Swag.vecDot(view, half), 0)
    let nv          = Swag.max(Swag.vecDot(surface.normal, view), 1e-4)
    let a           = surface.roughness * surface.roughness
    let a2          = a * a
    let t           = nh * nh * (a2 - 1) + 1
    let d           = a2 / (3.14159265 * t * t)
    let k           = a * 0.5
    let g           = 1 / ((nl * (1 - k) + k) * (nv * (1 - k) + k) * 4)
    let f           = 1 - vh
    let f5          = f * f * f * f * f
    let base: F32x3 = [0.04, 0.04, 0.04]
    let one:  F32x3 = [1, 1, 1]
    let f0          = base * (1 - surface.metal) + surface.albedo * surface.metal
    let specular    = (f0 + (one - f0) * f5) * (d * g)
    let diffuse     = surface.albedo * (1 - surface.metal) * (1 / 3.14159265_f32)
    let spot        = (Swag.vecDot(-direction, light.direction) - light.cone) * light.bias
    let fall        = 1 / (distance * distance + 1) * Swag.min(Swag.max(spot, 0), 1)
    return (specular + diffuse) * light.color * (nl * fall)
}

#[Swag.Shader(.Compute), Swag.Workgroup(64)]
func lights(push: LightPush)
{
    let index   = Gpu.globalInvocationId().x
    let surface = Gpu.readBuffer!{Surface}(0, 2, push.surfaces)[index]
    let view    = Swag.vecNormalized(push.eye.xyz - surface.position)
    let lights  = Gpu.readBuffer!{Light}(0, 2, push.lights)
    var sum: F32x3
    for i in push.count
    {
        sum += shade(lights[i], surface, view)
    }

    Gpu.buffer!{F32x4}(0, 2, push.destination)[index] = [sum * surface.occlusion, 1]
}
