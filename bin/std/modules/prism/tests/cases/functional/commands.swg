#global private

using Core, Core.Math

// Builds a unit cube primitive with one material and no normals.
func cubePrimitive(material: u32)->Prism.Primitive
{
    var result: #returntype
    for corner in 8
    {
        result.positions.add({(corner & 1) ? 0.5 : -0.5, (corner & 2) ? 0.5 : -0.5, (corner & 4) ? 0.5 : -0.5})
    }

    let faces: [36] u32 = [0, 2, 3, 0, 3, 1, 4, 5, 7, 4, 7, 6, 0, 1, 5, 0, 5, 4,
                           2, 6, 7, 2, 7, 3, 0, 4, 6, 0, 6, 2, 1, 3, 7, 1, 7, 5]
    result.indices.add(faces)
    result.material = material
    return result
}

// Builds two cubes side by side, the second one double-sided, under a node without a mesh.
func twoCubes()->Prism.Scene
{
    var result: #returntype
    for material in 2
    {
        var mesh: Prism.Mesh
        mesh.primitives.add(cubePrimitive(material))
        result.meshes.add(#move mesh)
    }

    result.materials.add(Prism.Material{baseColor: {0.8, 0.1, 0.1, 1}})
    result.materials.add(Prism.Material{baseColor: {0.1, 0.1, 0.8, 1}, doubleSided: true})

    var group: Prism.Node
    group.children.add(1)
    group.children.add(2)
    result.nodes.add(#move group)
    result.nodes.add(Prism.Node{mesh: 0, translation: {-1, 0, 0}})
    result.nodes.add(Prism.Node{mesh: 1, translation: {1, 0, 0}})
    result.roots.add(0)
    return result
}

// Renders `scene` once on `device` into a new target, then releases everything it created.
func renderOnce(device: *RecordingDevice, scene: *const Prism.Scene, background: Vector4)
{
    let gpu: Prism.IDevice = device
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    expect renderer.upload(scene)
    var world: Prism.RenderWorld
    world.extract(scene)

    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 32, height: 24})
    expect renderer.render(ref world, camera, target, background)
    Swag.require(device.commands[0].target.id == target.id)
    gpu.destroyTarget(target)
}

// A scene records a depth prepass that clears an HDR target, a forward pass that resumes it and
// draws each placed primitive after binding its buffers and pushing the indices of its records,
// its frame record among them, then an output pass that clears the target to the background and
// maps the HDR target into it, read through the bindless tables.
#test
{
    var device: RecordingDevice
    let scene = twoCubes()
    renderOnce(ref device, ref scene, {0.1, 0.2, 0.3, 1})
    let passes = device.framePasses()
    Swag.require(passes.count == 3)

    let output = passes[2].commands
    Swag.require(output[0].kind == .BeginPass and output[0].clearColor.z == 0.3)
    Swag.require(output[2].kind == .SetPushConstants)
    var mapped: Prism.OutputConstants
    Memory.copy(ref mapped, (unwrap passes[2].uniforms.buffer) + output[2].dataOffset, #sizeof(Prism.OutputConstants))
    Swag.require(mapped.sceneColor.texture != 0 and mapped.sceneColor.sampler != 0)
    Swag.require(output[3].kind == .Draw and output[3].count == 3)

    let prepass = passes[0].commands
    Swag.require(prepass[0].kind == .BeginPass and not prepass[0].keep and prepass[0].clearColor.w == 0)
    Swag.require(device.targetDescs[prepass[0].target.id - 1].format == .Rgba16Float)

    let commands = passes[1].commands
    Swag.require(commands.count > 2)
    Swag.require(commands[0].kind == .BeginPass and
                 commands[0].keep and
                 commands[0].target.id == prepass[0].target.id)
    Swag.require(commands[commands.count - 1].kind == .EndPass)

    var pipeline:      u32
    var vertices:      bool
    var indices:       bool
    var frameRecord:   u32
    var constants:     bool
    var drawPipelines: Array!{u32}
    for i in 1 until commands.count - 1
    {
        let command = commands[i]
        switch command.kind
        {
        case .SetPipeline:
            pipeline = command.pipeline.id

        case .SetVertexBuffer:
            vertices = true

        case .SetIndexBuffer:
            indices = true

        case .SetPushConstants:
            var pushed: ForwardConstants
            Memory.copy(ref pushed, (unwrap passes[1].uniforms.buffer) + command.dataOffset, #sizeof(ForwardConstants))
            Swag.require(pushed.frameRecord != 0 and (frameRecord == 0 or pushed.frameRecord == frameRecord))
            frameRecord = pushed.frameRecord
            constants   = true

        case .DrawIndexed:
            Swag.require(pipeline != 0 and vertices and indices and constants)
            Swag.require(command.count == 36)
            drawPipelines.add(pipeline)
            constants = false

        default:
            Swag.require(false, "a pass records an unexpected command")
        }
    }

    Swag.require(frameRecord != 0)
    Swag.require(drawPipelines.count == 2 and drawPipelines[0] != drawPipelines[1])
}

// Dropping the renderer destroys every resource it created, once.
#test
{
    var device: RecordingDevice
    let scene = twoCubes()
    renderOnce(ref device, ref scene, {0, 0, 0, 1})
    Swag.require(device.kinds.count > 0 and device.liveCount() == 0)
}

// An empty scene still clears the target to the background, and draws no primitive.
#test
{
    var device: RecordingDevice
    var scene:  Prism.Scene
    renderOnce(ref device, ref scene, {1, 1, 1, 1})
    let output = device.commands
    Swag.require(output[0].kind == .BeginPass and output[0].clearColor.x == 1)
    let passes = device.framePasses()
    Swag.require(passes.count == 3)
    for pass in passes[0 until 2]
    {
        for command in pass.commands
        {
            Swag.require(command.kind != .Draw and command.kind != .DrawIndexed)
        }
    }
}

// Every command a Prism provider registers says what it is for and what its arguments take. The
// catalog refuses one that does not, and this test reads back what each provider registered, so a
// command added to either of them is held to the rule without a list to maintain here.
#test
{
    var camera:  Prism.OrbitCamera
    let provider = Prism.ViewCommands{camera: ref camera, cameraChanged: func()->Prism.CameraChange => Prism.CameraChange{}}
    var catalog: Commands.Catalog
    expect provider.register(ref catalog, "main", "View")
    let entries = catalog.entries("main")
    Swag.require(entries.count >= 10)
    for entry in entries
    {
        Swag.require(entry.spec.description.count != 0 and entry.spec.description != entry.spec.title, entry.spec.name)
        Swag.require(not entry.spec.argumentRequired or entry.spec.argumentHelp.count != 0, entry.spec.name)
    }
}

// The render settings of a view are read and changed by command: one setting at a time, a nested
// one through its struct, and the quality preset on its own.
#test
{
    var camera:  Prism.OrbitCamera
    var changes: u32
    var options: Prism.ViewOptions
    options.sigChanged.add(func|ref changes|(_) { changes += 1 })
    let provider = Prism.ViewCommands{camera: ref camera, cameraChanged: func()->Prism.CameraChange => Prism.CameraChange{}, options: ref options}
    var catalog: Commands.Catalog
    expect provider.register(ref catalog, "main", "View")
    var names: Array!{String}
    for entry in catalog.entries("main")
    {
        names.add(String.from(entry.spec.name))
        Swag.require(entry.spec.description.count != 0 and entry.spec.description != entry.spec.title, entry.spec.name)
        Swag.require(not entry.spec.argumentRequired or entry.spec.argumentHelp.count != 0, entry.spec.name)
    }

    var listed = false
    for name in names where name.toString() == "prism.view.render.set"
    {
        listed = true
    }

    Swag.require(listed)

    expect catalog.run("main", "prism.view.render.set", ["--render.toneMapper", "Aces", "--render.bloom.intensity", "0.1"])
    Swag.require(options.options.render.toneMapper == .Aces and
                 options.options.render.bloom.intensity == 0.1 and
                 changes == 1)

    var read: String
    expect catalog.run("main", "prism.view.render.get", [], func|ref read|(value) fail { read = Format.toString("%", value) })
    Swag.require(Utf8.contains(read.toString(), "Aces"))

    var invalid: Swag.Error
    catch catalog.run("main", "prism.view.render.set", ["--render.volumetricFog.density", "-1"]) into invalid
    Swag.require(invalid.value() != null and changes == 1)

    var mixed: Swag.Error
    catch catalog.run("main", "prism.view.render.set", ["--quality", "Reference", "--render.toneMapper", "Clamp"]) into mixed
    Swag.require(mixed.value() != null and options.options.render.toneMapper == .Aces and changes == 1)

    expect catalog.run("main", "prism.view.render.set", ["--quality", "Reference"])
    Swag.require(options.options.quality == .Reference and changes == 2)
}

// The camera, the scene and the animation of the host are read and driven by command, each as far
// as the host gave them.
#test
{
    var scene = twoCubes()
    var clip: Prism.Animation
    clip.name = String.from("Spin")
    var sampler: Prism.AnimationSampler
    sampler.times.add(0)
    sampler.times.add(2)
    clip.samplers.add(#move sampler)
    scene.animations.add(#move clip)

    let summary  = Prism.SceneSummary.of(ref scene)
    var camera:  Prism.OrbitCamera
    var players: Array!{Prism.AnimationPlayer}
    var changes: u32
    let provider = Prism.ViewCommands{camera: ref camera, cameraChanged: func|ref changes|()->Prism.CameraChange
    {
        changes += 1
        return {}
    }, summary: ref summary, players: ref players}
    var catalog: Commands.Catalog
    expect provider.register(ref catalog, "main", "View")
    for entry in catalog.entries("main")
    {
        Swag.require(entry.spec.description.count != 0 and entry.spec.description != entry.spec.title, entry.spec.name)
        Swag.require(not entry.spec.argumentRequired or entry.spec.argumentHelp.count != 0, entry.spec.name)
    }

    expect catalog.run("main", "prism.view.camera.fov.set", ["--degrees", "60"])
    Swag.require(Math.abs(camera.verticalFov.toDegrees() - 60) < 0.001 and changes == 1)
    var tooWide: Swag.Error
    catch catalog.run("main", "prism.view.camera.fov.set", ["--degrees", "180"]) into tooWide
    Swag.require(tooWide.value() != null and changes == 1)

    expect catalog.run("main", "prism.view.camera.preset", ["--view", "Right"])
    Swag.require(Math.abs(camera.yaw.toDegrees() - 90) < 0.001 and camera.pitch.toDegrees() == 0 and changes == 2)
    expect catalog.run("main", "prism.view.camera.preset", ["--view", "Top"])
    Swag.require(camera.pitch.toDegrees() > 88)

    expect catalog.run("main", "prism.view.camera.fit")
    Swag.require(camera.distance > 1 and camera.sceneRadius > 1 and changes == 4)
    var noCamera: Swag.Error
    catch catalog.run("main", "prism.view.camera.fit", ["--authored=true"]) into noCamera
    Swag.require(noCamera.value() != null)

    let height = camera.halfHeightAt(camera.distance)
    expect catalog.run("main", "prism.view.camera.projection.set", ["--orthographic=true"])
    Swag.require(camera.halfHeight == height)
    expect catalog.run("main", "prism.view.camera.projection.set", ["--orthographic=false"])
    Swag.require(not camera.isOrthographic() and Math.isEqualEpsilon(camera.halfHeightAt(camera.distance), height, 1e-4))
    var noProjection: Swag.Error
    catch catalog.run("main", "prism.view.camera.projection.set") into noProjection
    Swag.require(noProjection.value() != null)

    var stats: String
    expect catalog.run("main", "prism.scene.stats", [], func|ref stats|(value) fail { stats = Format.toString("%", value) })
    Swag.require(Utf8.contains(stats.toString(), "triangles") and Utf8.contains(stats.toString(), "24"))

    var nodes: String
    expect catalog.run("main", "prism.scene.node.list", ["--offset", "1", "--count", "1"], func|ref nodes|(value) fail { nodes = Format.toString("%", value) })
    Swag.require(Utf8.contains(nodes.toString(), "total"))
    var emptyPage: Swag.Error
    catch catalog.run("main", "prism.scene.node.list", ["--count", "0"]) into emptyPage
    Swag.require(emptyPage.value() != null)

    var clips = 0_u64
    var length: f32
    expect catalog.run("main", "prism.animation.get", [], func|ref clips, ref length|(value) fail
    {
        if value is Prism.AnimationReport as report
        {
            clips  = report.clips.count
            length = report.clips[0].duration
        }
    })
    Swag.require(clips == 1 and length == 2)
    var noClip: Swag.Error
    catch catalog.run("main", "prism.animation.set", ["--clip", "2"]) into noClip
    Swag.require(noClip.value() != null and players.isEmpty())
    var beyond: Swag.Error
    catch catalog.run("main", "prism.animation.set", ["--player", "3", "--paused", "true"]) into beyond
    Swag.require(beyond.value() != null and players.isEmpty())
    var heavy: Swag.Error
    catch catalog.run("main", "prism.animation.set", ["--weight", "2"]) into heavy
    Swag.require(heavy.value() != null and players.isEmpty())
}

// Profile status and invalid combinations are handled by the view command without opening a device.
#test
{
    var view:   Prism.View
    var camera: Prism.OrbitCamera
    let provider = Prism.ViewCommands{view: ref view, camera: ref camera,
                                      cameraChanged: func()->Prism.CameraChange => Prism.CameraChange{}}
    var catalog: Commands.Catalog
    expect provider.register(ref catalog, "main", "View")

    let name = Prism.ViewCommands.Profile.name
    var idle = false
    expect catalog.run("main", name, [], func|ref idle|(value) fail
    {
        if value is Prism.SnapshotStatus as status
        {
            idle = status.phase == .Idle and not status.frames and status.report.isEmpty()
        }
    })
    Swag.require(idle)

    let encoded = expect Mcp.runTargetCommand(ref catalog, "{\"target\":\"main\",\"name\":\"prism.view.profile\"}")
    Swag.require(Utf8.contains(encoded, "\"phase\"") and
                 Utf8.contains(encoded, "\"idle\"") and
                 Utf8.contains(encoded, "\"report\""),
                 encoded)

    var mixed: Swag.Error
    catch catalog.run("main", name, ["--start", "--stop"]) into mixed
    Swag.require(mixed.value() != null)

    var zero: Swag.Error
    catch catalog.run("main", name, ["--duration-ms=0"]) into zero
    Swag.require(zero.value() != null)

    var tooLong: Swag.Error
    catch catalog.run("main", name, ["--duration-ms=60001"]) into tooLong
    Swag.require(tooLong.value() != null)

    expect catalog.run("main", name, ["--stop"], func(value) fail
    {
        if value is Prism.SnapshotStatus as status
        {
            Swag.require(status.phase == .Idle)
        }
    })

    // A close mark from an old HUD frame must never start another capture.
    let toggle      = Prism.ViewCommands.ToggleProfile.name
    var stoppedIdle = false
    expect catalog.run("main", toggle, ["--stop"], func|ref stoppedIdle|(value) fail
    {
        if value is Prism.SnapshotStatus as status
        {
            stoppedIdle = status.phase == .Idle
        }
    })
    Swag.require(stoppedIdle)

    var unknown: Swag.Error
    catch catalog.run("main", toggle, ["--duration-ms=1"]) into unknown
    Swag.require(unknown.value() != null and view.profileStatus().phase == .Idle)
}
