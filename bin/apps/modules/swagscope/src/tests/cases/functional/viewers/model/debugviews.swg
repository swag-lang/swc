#global if #command == Swag.CompilerCommand.Test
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
    var views: Viewers.Model.DebugViews
    views.attach(overlay)

    let scene  = debugViewScene()
    let placed = Viewers.Model.placements(scene)
    Swag.require(placed.count == 4 and placed[0].transform.transformPoint({0, 0, 0}) == Vector3{4, 0, 0})
    Swag.require(placed[3].transform.transformPoint({0, 0, 0}) == Vector3{0, 4, 0})

    var settings: Viewers.Model.ViewerSettings
    views.build(scene, scene.bounds().radius(), settings)
    Swag.require(views.bounds.id == 1 and views.normals.id == 2 and views.wireframe.id == 3)
    Swag.require(views.counts.boxes == 5 and views.counts.normals == 12 and views.counts.normalStride == 1)
    Swag.require(views.counts.wires == 4 and views.counts.shapes == 1 and views.shapes.count == 1)
    Swag.require(views.counts.dropped == 0)
    Swag.require(views.shapes[0].id >= Prism.DebugDraw.Shape.Plane.id + 1)

    // A new scene replaces the batches and the shapes of the previous one.
    let first = views.shapes[0]
    views.build(scene, scene.bounds().radius(), settings)
    Swag.require(views.bounds.id == 4 and views.wireframe.id == 6 and views.shapes[0].id == first.id + 1)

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
    var views: Viewers.Model.DebugViews
    views.attach(overlay)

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
    let switches: [?] Viewers.Model.ViewSwitch = [.EnvironmentBackground, .Grid, .Bounds, .Normals, .Wireframe, .FrameRate]
    var bindings: Array!{String}
    for option in switches
    {
        var settings: Viewers.Model.ViewerSettings
        settings.setOn(option, true)
        for other in switches
        {
            Swag.require(settings.isOn(other) == (other == option))
        }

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

    // The inspection switches start with the grid, whose steppers follow it in the options.
    Swag.require(Viewers.Model.InspectionSwitches[0] == .Grid and Viewers.Model.InspectionSwitches.count == 5)
}

// The frame rate reads frames per second and milliseconds a frame, smoothed over the frames: a
// slow frame moves it a tenth of the way.
#test
{
    Swag.require(Viewers.Model.frameRateText(16) == "fps      62.5\nms       16.0")
    Swag.require(Viewers.Model.frameRateText(0) == "fps      0.0\nms       0.0")

    let overlay = Memory.new!{Prism.DebugDraw.Overlay}()
    defer Memory.delete(overlay)
    var views: Viewers.Model.DebugViews
    views.attach(overlay)
    views.frameRate.addPeriod(20)
    Swag.require(views.frameRate.period == 20)
    views.frameRate.addPeriod(30)
    Swag.require(Math.isEqualEpsilon(views.frameRate.period, 21, 1e-4))

    // The enabled frame rate writes its two-line readout in the corner of the view.
    var context: Prism.OverlayContext
    context.height = 600
    var frame: Prism.DebugDraw.Frame
    frame.reset({})
    var writer = frame.writer()
    let emitter:  Prism.DebugDraw.IEmitter = ref views.frameRate
    var settings: Viewers.Model.ViewerSettings
    settings.setOn(.FrameRate, true)
    views.show(settings)
    Swag.require(views.frameRate.isVisible())
    emitter.emit(ref context, ref writer)
    let alone = frame.recordCount()
    Swag.require(alone > 10)
}
