#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// The curve of sRGB gives the codes back, a number as a lane of a vector does, and the tables hold it rounded once.
#test
{
    for code in 256
    {
        let encoded = cast(f32, code) / 255
        let linear  = Shading.decodeSrgb(encoded)
        let lanes   = Shading.decodeSrgb(Shading.splat3(encoded))
        Swag.require(Math.abs(Shading.encodeSrgb(linear) - encoded) < 1e-6)
        Swag.require(Math.abs(lanes.y - linear) < 1e-6 and Math.abs(Shading.encodeSrgb(lanes).z - encoded) < 1e-6)
        Swag.require(Math.abs(Gpu.CpuTexel.SrgbToLinear[code] - linear) < 1e-6)
    }

    // The bits that every host must have: those of the exact curve, at both sides of its joint, inside, and at its end.
    func bits(code: u32)->u32 => cast #bit (u32, Gpu.CpuTexel.SrgbToLinear[code])
    Swag.require(bits(0) == 0 and bits(1) == 0x399F22B4 and bits(10) == 0x3B46EB61 and bits(11) == 0x3B5B518E)
    Swag.require(bits(253) == 0x3F7B74C6 and bits(254) == 0x3F7DB8DE and bits(255) == 0x3F800000)
}

// The points of a disk have its extent, each keeps its distance from the others, and none of them is at the center.
#test
{
    const Points = #run Shading.goldenDisk!{24}()
    for point, index in Points
    {
        let reach = Swag.vecDot(point, point)
        Swag.require(Math.abs(reach - (cast(f32, index) + 0.5) / 24) < 1e-6)
        for other in Points[index + 1 to]
        {
            let apart = point - other
            Swag.require(Swag.vecDot(apart, apart) > 0.08)
        }
    }
}
