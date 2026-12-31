#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    checkWaterSpectrumTime(device)
}

// Compare the phase of each f32 frequency to its product in double precision.
#test
{
    let frequencies = [-21.2_f32, -4.7, -0.26, 0.11, 0.87, 2.8, 24.9]
    for seconds in [0_f64, 86400, 262144, 604800, -604800]
    {
        for frame in 61
        {
            let time = seconds + cast(f64, frame) / 60
            let high = cast(f32, time)
            let low  = cast(f32, time - high)
            for frequency in frequencies
            {
                let expected = Math.wrap(frequency * time, -ConstF64.Pi, ConstF64.Pi)
                let phase    = Shading.waterSpectrumRotation(frequency, high, low)
                Swag.require(Math.abs(Math.cos(expected) - phase.x) < 0.000002 and
                             Math.abs(Math.sin(expected) - phase.y) < 0.000002)
            }
        }
    }
}

// A world point samples the same periodic textures when an ocean ring snaps to another origin.
#test
{
    const Time = 604800.125_f64
    let world   = Vector2{-16.35, -27.15}
    let body    = WaterSurface{geometry: .Ocean, current: {0.32, -0.17}, wind: {0.8, 0.6}}
    let request = RenderView{waterTime: Time}
    var renderWorld: RenderWorld
    var cameraFrame: CameraFrame
    let left    = ViewDraw{world: ref renderWorld, request: ref request, cameraFrame: ref cameraFrame,
                           eye: {-17.6, 2, -28}, width: 56, height: 36}
    let right = ViewDraw{world: ref renderWorld, request: ref request, cameraFrame: ref cameraFrame,
                         eye: {-15.7, 2, -26}, width: 56, height: 36}
    let a        = WaterPass.of(ref body, ref left, {}, {}, {false, false}, 0)
    let b        = WaterPass.of(ref body, ref right, {}, {}, {false, false}, 0)
    let causticA = a.causticBody(Time)
    let causticB = b.causticBody(Time)
    let localA   = world - Vector2{a.constants.origin.x, a.constants.origin.z}
    let localB   = world - Vector2{b.constants.origin.x, b.constants.origin.z}
    Swag.require(localA != localB)

    func sameRepeat(a, b: f32)->bool => Math.abs(Math.wrap(a - b, -0.5_f32, 0.5_f32)) < 0.000002
    Swag.require(sameRepeat(localA.x / 3.2 + a.constants.ripplePhases.x, localB.x / 3.2 + b.constants.ripplePhases.x))
    Swag.require(sameRepeat(localA.y / 3.2 + a.constants.ripplePhases.y, localB.y / 3.2 + b.constants.ripplePhases.y))
    Swag.require(sameRepeat(localA.x / 1.47 + causticA.flow.x, localB.x / 1.47 + causticB.flow.x))
    Swag.require(sameRepeat(localA.y / 1.47 + causticA.flow.y, localB.y / 1.47 + causticB.flow.y))
    Swag.require(sameRepeat(localA.x * 0.76 + a.constants.streamPhases.x, localB.x * 0.76 + b.constants.streamPhases.x))
    Swag.require(sameRepeat(localA.y * 0.76 + a.constants.streamPhases.y, localB.y * 0.76 + b.constants.streamPhases.y))
    let sizes = [a.constants.cascadeLengths.x, a.constants.cascadeLengths.y, a.constants.cascadeLengths.z]
    for size, index in sizes
    {
        let originA = a.constants.cascadeOrigins[index]
        let originB = b.constants.cascadeOrigins[index]
        Swag.require(sameRepeat(localA.x / size + originA.x, localB.x / size + originB.x))
        Swag.require(sameRepeat(localA.y / size + originA.y, localB.y / size + originB.y))
    }
}
