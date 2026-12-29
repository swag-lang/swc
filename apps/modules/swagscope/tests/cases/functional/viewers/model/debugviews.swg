#global private

using Core, Core.Math

// Returns a scene of one triangle with normals, placed by a node, by a node of three instances,
// and by a hidden node that also places a second mesh.
func debugViewScene()->Prism.Scene
{
    var result: #returntype

    var triangle: Prism.Primitive
    let corners:  [3] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]
    let normals:  [3] Vector3 = [{0, 0, 1}, {0, 0, 1}, {0, 0, 1}]
    let indices:  [3] u32     = [0, 1, 2]
    triangle.positions.add(corners)
    triangle.normals.add(normals)
    triangle.indices.add(indices)
    var mesh: Prism.Mesh
    mesh.primitives.add(#move triangle)
    result.meshes.add(#move mesh)

    var hiddenPrimitive: Prism.Primitive
    hiddenPrimitive.positions.add(corners)
    hiddenPrimitive.indices.add(indices)
    var hiddenMesh: Prism.Mesh
    hiddenMesh.primitives.add(#move hiddenPrimitive)
    result.meshes.add(#move hiddenMesh)

    result.nodes.add(Prism.Node{mesh: 0, translation: {4, 0, 0}})
    with var instanced = Prism.Node{mesh: 0}
    {
        for i in 3
        {
            var instance = Transform3.Identity
            instance.position.y = cast(f32, i) * 2
            .instances.add(instance)
        }
    }

    result.nodes.add(#move instanced)
    result.nodes.add(Prism.Node{mesh: 1, visible: false})
    let roots: [3] u32 = [0, 1, 2]
    result.roots.add(roots)
    return result
}

// The views place a box on each mesh the scene draws and one on the whole scene, a normal on
// each of their vertices and a wire shape on each of their primitives, registering a mesh once;
// what a hidden node places is left out.
#test
{
    let overlay = Memory.new!{Prism.DebugDraw.Overlay}()
    defer Memory.delete(overlay)
    let wires = Memory.new!{Prism.DebugDraw.Overlay}()
    defer Memory.delete(wires)
    var views: Viewers.Model.DebugViews
    views.attach(overlay, wires)

    var scene = debugViewScene()

    // A primitive with no geometry available should not allocate a retained wire shape.
    scene.meshes[0].primitives.add(Prism.Primitive{})
    let placed = Viewers.Model.placements(scene)
    Swag.require(placed.count == 4 and placed[0].transform.transformPoint({0, 0, 0}) == Vector3{4, 0, 0})
    Swag.require(placed[3].transform.transformPoint({0, 0, 0}) == Vector3{0, 4, 0})

    var settings: Viewers.Model.ViewerSettings
    views.build(scene, scene.bounds().radius(), settings)
    Swag.require(views.bounds.id == 1 and views.normals.id == 2 and views.wireframe.id == 1)
    Swag.require(views.counts.boxes == 5 and views.counts.normals == 12 and views.counts.normalStride == 1)
    Swag.require(views.counts.wires == 4 and views.counts.shapes == 1 and views.shapes.count == 1)
    Swag.require(views.counts.dropped == 0)
    Swag.require(views.shapes[0].id >= Prism.DebugDraw.Shape.Plane.id + 1)

    // A new scene replaces the batches and the shapes of the previous one.
    let first = views.shapes[0]
    views.build(scene, scene.bounds().radius(), settings)
    Swag.require(views.bounds.id == 3 and views.wireframe.id == 2 and views.shapes[0].id == first.id + 1)

    views.release()
    Swag.require(views.bounds.id == 0 and views.normals.id == 0 and views.wireframe.id == 0)
    Swag.require(views.shapes.isEmpty() and views.counts.boxes == 0)
    views.release()
}

// A dense scene draws one vertex normal out of every few, spread over the whole scene, within
// the budget of the normals.
#test
{
    let overlay = Memory.new!{Prism.DebugDraw.Overlay}()
    defer Memory.delete(overlay)
    let wires = Memory.new!{Prism.DebugDraw.Overlay}()
    defer Memory.delete(wires)
    var views: Viewers.Model.DebugViews
    views.attach(overlay, wires)

    const Vertices = 200000
    var cloud: Prism.Primitive
    cloud.positions.resize(Vertices)
    cloud.normals.resize(Vertices)
    for i in Vertices
    {
        cloud.positions[i] = {cast(f32, i % 500), cast(f32, i / 500), 0}
        cloud.normals[i]   = {0, 0, 1}
    }

    var scene: Prism.Scene
    var mesh:  Prism.Mesh
    mesh.primitives.add(#move cloud)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Prism.Node{mesh: 0})
    scene.roots.add(0)

    views.build(scene, scene.bounds().radius(), {})
    Swag.require(views.counts.normalStride == 4 and views.counts.normals == Vertices / 4)
    Swag.require(views.counts.normals <= Viewers.Model.DebugViews.MaxNormals and views.counts.dropped == 0)
}

// Every switch of the model viewer turns its own setting on and off, and has its own toggle
// label, lens commands and binding.
#test
{
    let switches: [?] Viewers.Model.ViewSwitch = [.EnvironmentBackground, .Grid, .Wireframe, .Bounds, .Normals]
    var bindings: Array!{String}
    for option in switches
    {
        var settings: Viewers.Model.ViewerSettings
        for other in switches
        {
            settings.setOn(other, other == option)
        }

        Swag.require(settings.isOn(option))
        settings.setOn(option, false)
        Swag.require(not settings.isOn(option))

        let wording = Viewers.Model.switchWording(option)
        Swag.require(wording.label.count and
                     wording.show.count and
                     wording.hide.count and
                     wording.show != wording.hide)
        Swag.require(not bindings.contains(wording.bindId))
        bindings.add(wording.bindId)
    }

    // The lens lists the drawings in the order of the options: the grid and the wireframe of the
    // first page, then the bounds and the normals of the Inspect page.
    Swag.require(Viewers.Model.DisplaySwitches.count == 4 and
                 Viewers.Model.DisplaySwitches[0] == .Grid and
                 Viewers.Model.DisplaySwitches[1] == .Wireframe)
    for option, index in Viewers.Model.InspectionSwitches
    {
        Swag.require(Viewers.Model.DisplaySwitches[index + 2] == option)
    }
}

// Every drawing starts hidden and is shown by its own switch alone.
#test
{
    var settings: Viewers.Model.ViewerSettings
    for option in Viewers.Model.DisplaySwitches
    {
        Swag.require(not settings.isOn(option))
    }

    settings.setOn(.Grid, true)
    Swag.require(settings.isOn(.Grid) and not settings.isOn(.Wireframe))
}

// Each diagnostic of the renderer has one name, and the first shows the shaded model.
#test
{
    let first = Viewers.Model.Diagnostics[0]
    Swag.require(first.name == "normal" and
                 first.screen == .None and
                 first.probe == .None and
                 first.lighting == "")
    for entry, index in Viewers.Model.Diagnostics
    {
        Swag.require(Viewers.Model.diagnosticNamed(entry.name) == ref Viewers.Model.Diagnostics[index])
    }

    Swag.require(Viewers.Model.diagnosticNamed("bvh")!.probe == .InstanceBvh)
    Swag.require(Viewers.Model.diagnosticNamed("reflection-hits")!.screen == .ReflectionHits)
    Swag.require(Viewers.Model.diagnosticNamed("unknown") == null)
}

// The inspection budget never trims the source instances handed to Prism.
#test
{
    var scene = debugViewScene()
    let placed = Viewers.Model.placements(ref scene, 2)
    Swag.require(placed.count == 2 and Viewers.Model.placements(ref scene).count == 4)
}
