#global internal
#global namespace SoftGpu

using Swag, Core

// Rows of a transform that moves by `x`, `y` and `z` after a uniform scale.
func placed(x, y, z: f32, scale: f32 = 1)->[12] f32 => [scale, 0, 0, x, 0, scale, 0, y, 0, 0, scale, z]

// Builds the hierarchy of the CPU device.
func buildTree(boxes: [..] const Gpu.SoftGpu.Ray.Box, nodes: *Array!{Gpu.SoftGpu.Ray.Node}, order: *Array!{u32})
{
    Gpu.buildCpuHierarchy(boxes, nodes, order)
}

// Puts every item in one leaf, in reverse, so that a query tests them all.
func buildList(boxes: [..] const Gpu.SoftGpu.Ray.Box, nodes: *Array!{Gpu.SoftGpu.Ray.Node}, order: *Array!{u32})
{
    var root = Gpu.SoftGpu.Ray.Node{count: cast(u32, boxes.count)}
    for index in reversed(boxes.count)
    {
        root.box.add(boxes[index])
        order.add(cast(u32, index))
    }

    nodes.add(root)
}
