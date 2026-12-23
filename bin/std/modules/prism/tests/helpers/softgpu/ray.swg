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

// Words that `rayquery.comp` writes for each ray.
const RayWords = 52_u32

// Rows of a transform that moves by `x`, `y` and `z` after a uniform scale.
func placed(x, y, z: f32, scale: f32 = 1)->[12] f32 => [scale, 0, 0, x, 0, scale, 0, y, 0, 0, scale, z]

// Builds the hierarchy of the CPU device.
func buildTree(boxes: [..] const SoftGpu.Ray.Box, nodes: *Array!{SoftGpu.Ray.Node}, order: *Array!{u32})
{
    Prism.buildCpuHierarchy(boxes, nodes, order)
}

// Puts every item in one leaf, in reverse, so that a query tests them all.
func buildList(boxes: [..] const SoftGpu.Ray.Box, nodes: *Array!{SoftGpu.Ray.Node}, order: *Array!{u32})
{
    var root = SoftGpu.Ray.Node{count: cast(u32, boxes.count)}
    for index in reversed(boxes.count)
    {
        root.box.add(boxes[index])
        order.add(cast(u32, index))
    }

    nodes.add(root)
}

// Traces `rays` with `rayquery.comp` in a checked module, and returns its results.
func traceRays(scene: *const SoftGpu.Ray.TopLevel, rays: [..] const TestRay, loc: Swag.SourceCodeLocation = #callerlocation)->Array!{u32}
{
    let count = cast(u32, rays.count)
    var binds = TestBindings{scene: scene}
    discard binds.addBuffer(0, 0, 0, Swag.makeSlice(cast([*] const u32, rays.buffer), rays.count * 12))
    let out = binds.addZeroBuffer(0, 1, 0, count * RayWords)
    discard runCompute(ref binds, "rayquery.spv", [(count + 3) / 4 + 1, 1, 1], loc)
    var result: Array!{u32}
    for i in count * RayWords
    {
        result.add(binds.word(out, i))
    }

    return result
}
