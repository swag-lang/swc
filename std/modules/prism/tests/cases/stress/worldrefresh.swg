#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A chain of dirty nodes can be supplied root-first or leaf-first without repeating placements.
#[Swag.TestTag("stress")]
#test
{
    const NodeCount = 10000_u32
    var scene = screenCube()
    for node in 1 until NodeCount
    {
        scene.nodes[node - 1].children.add(cast(u32, node))
        scene.nodes.add(Node{mesh: 0, translation: {1, 0, 0}})
    }

    var world: RenderWorld
    world.extract(ref scene)
    var dirty: Array!{u32}
    dirty.resize(NodeCount)
    for ref node, index in dirty
    {
        deref node = cast(u32, index)
    }

    for height in [1_f32, 2]
    {
        scene.nodes[0].translation.y = height
        let updated = world.refresh(ref scene, dirty.toSlice())
        Swag.require(updated == NodeCount)
        for node in NodeCount
        {
            let placement = world.instanceOf(node)
            let expected  = Vector3{cast(f32, node), height, 0}
            requireVector(world.transform(placement).transformPoint({0, 0, 0}), expected)
        }

        Slice.reverse(dirty.toSlice())
    }
}
