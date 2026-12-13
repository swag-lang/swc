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
    let switches: [?] Viewers.Model.ViewSwitch = [.EnvironmentBackground, .DebugDisplay, .Grid, .Bounds, .Normals, .Wireframe, .FrameRate, .Mode, .Log]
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

    // The inspection switches start with the grid, whose steppers follow it in the options.
    Swag.require(Viewers.Model.DisplaySwitches[0] == .FrameRate and Viewers.Model.DisplaySwitches.count == 7)
}

// The frame rate keeps CPU and GPU times on one line and exposes unavailable measurements.
#test
{
    Swag.require(Viewers.Model.frameRateText({frameMs: 16, cpuMs: 4, jobsMs: 2.5, gpuMs: 6, gpuTimed: true}) == "62.5 FPS | CPU 2.5 ms | GPU 6.0 ms")
    Swag.require(Viewers.Model.frameRateText({}) == "-- FPS | CPU -- ms | GPU -- ms")
    Swag.require(Viewers.Model.frameRateText({frameMs: 20, cpuMs: 4, jobsMs: 3}) == "50.0 FPS | CPU 3.0 ms | GPU -- ms")
}

// Debug Display hides inspection readings and the grid while retaining their settings.
#test
{
    let overlay = Memory.new!{Prism.DebugDraw.Overlay}()
    defer Memory.delete(overlay)
    var views: Viewers.Model.DebugViews
    views.attach(overlay)

    var settings: Viewers.Model.ViewerSettings
    Swag.require(not settings.shows(.Grid) and settings.shows(.FrameRate))
    Swag.require(not settings.shows(.Mode) and not settings.shows(.Log))
    settings.setOn(.EnvironmentBackground, true)
    settings.setOn(.Grid, true)
    settings.setOn(.Mode, true)
    settings.setOn(.Log, true)

    var context: Prism.OverlayContext
    context.width  = 800
    context.height = 600
    let emitter: Prism.DebugDraw.IEmitter = ref views.display
    var frame: Prism.DebugDraw.Frame
    frame.reset({})
    var writer = frame.writer()
    settings.setOn(.DebugDisplay, false)
    views.show(settings)
    let labels: [1] Viewers.Model.DebugLabel = [{String.from("Orbit"), false}]
    views.display.setLayout({}, labels)
    views.display.post(.BottomRight, "A message")
    emitter.emit(ref context, ref writer)
    Swag.require(frame.recordCount() == 0 and not settings.shows(.Grid) and settings.shows(.FrameRate))
    Swag.require(not settings.shows(.Mode) and not settings.shows(.Log) and settings.shows(.EnvironmentBackground))

    settings.setOn(.DebugDisplay, true)
    views.show(settings)
    views.display.setLayout({}, labels)
    emitter.emit(ref context, ref writer)
    Swag.require(frame.recordCount() > 0 and settings.shows(.Grid))
    Swag.require(views.display.modes and views.display.logs)
}

// Insets and text alignment follow all six anchors as the viewport changes.
#test
{
    using Viewers.Model
    let width: f32  = 800
    let height: f32 = 600
    let margin: f32 = 12
    let anchors: [TextAnchorCount] TextAnchor = [.TopLeft, .TopCenter, .TopRight, .BottomLeft, .BottomCenter, .BottomRight]
    let x: [3] f32 = [12, 400, 788]
    let align: [3] Prism.DebugDraw.TextAlign = [.Left, .Center, .Right]
    for anchor, index in anchors
    {
        let placed = textPlacement(anchor, width, height, margin, {})
        let bottom = index >= 3
        Swag.require(placed.point == Vector2{x[index % 3], bottom ? 588 : 12})
        Swag.require(placed.style.align == align[index % 3] and placed.style.vertical == (bottom ? .Bottom : .Top))
    }

    Swag.require(textPlacement(.BottomRight, 200, 300, margin, {}).point == Vector2{188, 288})
}

// Only the newest lines remain, in the order they appeared, expiring independently.
#test
{
    var log: Viewers.Model.DebugLog
    log.post("lost\none\ntwo\nthree\nfour", 100, lifetime: 100)
    log.post("five", 150, lifetime: 200)
    Swag.require(logText(ref log, 150) == "one\ntwo\nthree\nfour\nfive")
    Swag.require(logText(ref log, 200) == "five")
    Swag.require(logText(ref log, 350).isEmpty() and log.lines.isEmpty())

    log.post("still here", 400, lifetime: 200)
    log.post("a\nb\nc\nd", 400, lifetime: 20)
    log.post("new", 420)
    Swag.require(logText(ref log, 420) == "still here\nnew")

    // Keeping work alive neither counts a repeat nor moves the line.
    log.refresh("compiling", 500)
    log.refresh("textures", 510)
    log.refresh("compiling", 520)
    Swag.require(logText(ref log, 520) == "still here\nnew\ncompiling\ntextures")
    Swag.require(logText(ref log, 510 + Viewers.Model.DebugLog.LifetimeMs) == "compiling")
}

// A repeated post counts on its line, and a keyed post rewrites its line in place; the line that
// changed last is the fresh one.
#test
{
    var log: Viewers.Model.DebugLog
    log.post("Compiling shaders", 100)
    log.set("textures", "Textures 1/4", 110)
    log.post("Compiling shaders", 120)
    log.post("Compiling shaders", 130)
    Swag.require(logText(ref log, 130) == "Compiling shaders x3\nTextures 1/4")

    log.set("textures", "Textures 3/4", 140)
    var lines: Array!{Viewers.Model.DebugDisplayLine}
    log.collect(ref lines, 140)
    Swag.require(lines.count == 2 and lines[1].text == "Textures 3/4")
    Swag.require(not lines[0].fresh and lines[1].fresh)

    // A keyed line keeps its place when a newer line arrives, and its lifetime restarts with each update.
    log.post("Model ready", 150)
    log.set("textures", "Textures 4/4", 160)
    Swag.require(logText(ref log, 160) == "Compiling shaders x3\nTextures 4/4\nModel ready")
    Swag.require(logText(ref log, 130 + Viewers.Model.DebugLog.LifetimeMs) == "Textures 4/4\nModel ready")

    // A plain line with the text of a keyed one is a line of its own.
    log.post("Textures 4/4", 170)
    Swag.require(logText(ref log, 170) == "Textures 4/4\nModel ready\nTextures 4/4")
}

// Each line and each label sits on its own band; a state that is on adds its square.
#test
{
    let overlay = Memory.new!{Prism.DebugDraw.Overlay}()
    defer Memory.delete(overlay)
    var views: Viewers.Model.DebugViews
    views.attach(overlay)
    var settings: Viewers.Model.ViewerSettings
    settings.setOn(.Mode, true)
    settings.setOn(.Log, true)
    views.show(settings)

    let labels: [2] Viewers.Model.DebugLabel = [{String.from("Orbit"), false}, {String.from("Wireframe"), true}]
    views.display.setLayout({}, labels)
    views.display.post(.BottomRight, "older\nnewest")

    var context: Prism.OverlayContext
    context.width  = 800
    context.height = 600
    let emitter: Prism.DebugDraw.IEmitter = ref views.display
    var frame: Prism.DebugDraw.Frame
    frame.reset({})
    var writer = frame.writer()
    emitter.emit(ref context, ref writer)

    // Two label bands, one mark and two line bands, then one glyph a visible character.
    Swag.require(frame.recordCount() == 5 + "ORBIT".count + "WIREFRAME".count + "older".count + "newest".count)
}

func logText(log: *Viewers.Model.DebugLog, now: u64)->String
{
    var lines: Array!{Viewers.Model.DebugDisplayLine}
    log.collect(ref lines, now)
    var result: String
    for line, index in lines
    {
        if index
        {
            result += "\n"
        }

        result += line.text
    }

    return result
}
