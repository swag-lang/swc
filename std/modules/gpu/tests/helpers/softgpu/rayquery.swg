#global #[Swag.StrictSafety]
#global internal
#global namespace SoftGpu

using Swag, Core

// A ray of `rayquery.comp`, with the layout of its buffer.
struct TestRay
{
    origin:    [3] f32
    tMin:      f32
    direction: [3] f32 = [0, 0, 1]
    tMax:      f32     = 100
    flags:     u32
    mask:      u32     = 0xFF
    policy:    u32     // What the shader does with the candidates: ignores them, or a constant below.
    generated: f32     // Distance of the hits that it generates in boxes.
}

// Policies of `rayquery.comp`.
const ConfirmAll  = 1_u32
const ConfirmOdd  = 2_u32
const StopAtFirst = 3_u32

// Words that `rayquery.comp` reads and writes for each ray.
const RayInputWords = 12_u32
const RayWords      = 52_u32
#assert(#sizeof(TestRay) == RayInputWords * #sizeof(u32))

// Traces `rays` with `rayquery.comp` in a checked module, and returns its results.
func traceRays(scene: *const Gpu.SoftGpu.Ray.TopLevel, rays: [..] const TestRay, loc: Swag.SourceCodeLocation = #callerlocation)->Array!{u32}
{
    let count = cast(u32, rays.count)
    var binds = TestBindings{scene: scene}
    let input = binds.addZeroBuffer(0, 0, 0, cast(u32, rays.count * RayInputWords))
    Slice.copy(binds.buffers[input].data.toSlice(), Slice.asBytes(rays))
    let out = binds.addZeroBuffer(0, 1, 0, count * RayWords)
    discard runCompute(ref binds, "rayquery.spv", [(count + 3) / 4 + 1, 1, 1], loc)
    return binds.words(out, count * RayWords)
}
