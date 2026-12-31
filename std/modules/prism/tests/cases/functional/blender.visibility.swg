#global #[Swag.StrictSafety]
#global private

using Core.Math

// The active layer in this Blender 5.3 save is the second layer. The first
// would show the hidden parent and the mesh in the excluded collection.
#test
{
    let scene  = expect Scene.load(testFixturePath("viewport-5.3.blend"))
    let worlds = scene.worldTransforms()
    var child, visible, renderDisabled, parent: bool
    for ref node, index in scene.nodes
    {
        switch node.name.toString()
        {
        case "Visible":
            visible = node.mesh != NoMesh

        case "Hidden parent":
            Swag.require(node.mesh == NoMesh and node.children.count == 1)
            parent = true

        case "Visible child":
            Swag.require(worlds[index].transformPoint({}).isEqualEpsilon({5, 0, 0}, 1e-5))
            child = node.mesh != NoMesh

        case "Render disabled":
            renderDisabled = node.mesh != NoMesh

        default:
            Swag.require(false, "unexpected placement in the saved Blender view layer")
        }
    }

    Swag.require(visible and parent and child and renderDisabled)
    Swag.require(scene.nodes.count == 4 and scene.triangleCount() == 36)
}
