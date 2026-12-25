#global private

using Core, Core.Math

// The culling of the debug drawing writes the same arguments in GLSL and in Swag: every kind of block, on the view, in the
// scene and past its sides, with a transform and without.
#test
{
    const Blocks = 1000_u32
    const Shapes = 5_u32
    var random: Random.Generator
    random.seedU32(12345)
    var bounds: Array!{u32}
    for i in Blocks
    {
        let isScreen = i % 11 == 0
        bounds.add([(i % 7) | (isScreen ? 1_u32 << 16 : 0), i % (Shapes + 1), i % 257, 0])
        let center = [random.nextF32(-40, 40), random.nextF32(-40, 40), random.nextF32(-40, 40)]
        for side in [-1.0_f32, 1]
        {
            for value in center
            {
                bounds.add(cast #bit (u32, value + side * random.nextF32(0, 1)))
            }

            bounds.add(cast #bit (u32, random.nextF32(0, 4)))
        }
    }

    var ranges: Array!{u32}
    for i in Shapes
    {
        ranges.add([i * 10, i + 3, i * 7, i + 5, cast #bit (u32, 0.5_f32 + cast(f32, i)), 0, 0, 0])
    }

    let turned = Matrix4x4.createTRS({1, 2, 3}, {0, 0.34202015, 0, 0.93969262}, {1, 2, 1})
    var rows: Array!{Vector4}
    rows.add({})
    for k in 3_u64
    {
        rows.add({turned.m[0, k], turned.m[1, k], turned.m[2, k], turned.m[3, k]})
    }

    for placement in 2_u32
    {
        var twins: ShaderTwins
        twins.add(bounds.toSlice())
        twins.add(ranges.toSlice())
        twins.add(rows.toSlice())
        twins.addEmpty((Blocks + 3) * 16)
        var camera: OrbitCamera
        camera.fit({{-5, -5, -5}, {5, 5, 5}})
        let matrix = camera.viewMatrix().multiplied(camera.projectionMatrix(1.5))
        var push   = Shading.CullPush{viewport: [640, 360, 0.1, 0], count: Blocks, first: 3, shapes: Shapes, placement: placement}
        push.viewProjection = deref cast(*const Shading.Columns4x4, ref matrix)
        twins.compare(DebugDraw.CullRecorder.Shaders,
                      push,
                      func||(push, tables)
                      {
                          push.bounds = tables[0]
                          push.ranges = tables[1]
                          push.styles = tables[2]
                          push.args   = tables[3]
                      },
                      [(Blocks + 63) / 64, 1, 1])

        // Some are drawn, and some are not.
        var drawn, hidden: u32
        let args = cast([*] const u32, twins.swag[3].toSlice().buffer)
        for i in Blocks where args[(i + 3) * 4] != 0
        {
            if args[(i + 3) * 4 + 1] != 0
            {
                drawn += 1
            }
            else
            {
                hidden += 1
            }
        }

        Swag.require(drawn > 50 and hidden > 50, Format.toString("% drawn, % hidden", drawn, hidden))
    }
}
