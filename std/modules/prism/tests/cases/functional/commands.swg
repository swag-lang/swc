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
    var mapped: Shading.TonemapPush
    Memory.copy(ref mapped, (unwrap passes[2].uniforms.buffer) + output[2].dataOffset, #sizeof(Shading.TonemapPush))
    Swag.require(mapped.source != 0 and mapped.sampler != 0)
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

    var pipeline:      u64
    var vertices:      bool
    var indices:       bool
    var frameRecord:   u32
    var constants:     bool
    var drawPipelines: Array!{u64}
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
            var pushed: Shading.ForwardPush
            Memory.copy(ref pushed, (unwrap passes[1].uniforms.buffer) + command.dataOffset, #sizeof(Shading.ForwardPush))
            Swag.require(pushed.frame != 0 and (frameRecord == 0 or pushed.frame == frameRecord))
            frameRecord = pushed.frame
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
    var view:    Prism.View
    options.sigChanged.add(func|ref changes|(_) { changes += 1 })
    let provider = Prism.ViewCommands{view: ref view, camera: ref camera, cameraChanged: func()->Prism.CameraChange => Prism.CameraChange{}, options: ref options}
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

    expect catalog.run("main", "prism.view.render.set", ["render.toneMapper:", "Aces", "render.bloom.intensity:", "0.1",
                                                         "render.depthOfField.enabled:", "true", "render.depthOfField.aperture:", "1.4",
                                                         "render.depthOfField.focusDistance:", "2.5",
                                                         "render.motionBlur.enabled:", "true", "render.motionBlur.shutterAngle:", "270",
                                                         "render.vignetteStops:", "1.5", "render.chromaticAberration:", "3.25",
                                                         "render.filmGrain:", "0.65", "render.colorLutIntensity:", "0.35"])
    Swag.require(options.options.render.toneMapper == .Aces and
                 options.options.render.bloom.intensity == 0.1 and
                 options.options.render.depthOfField.enabled and
                 options.options.render.depthOfField.aperture == 1.4 and
                 options.options.render.depthOfField.focusDistance == 2.5 and
                 options.options.render.motionBlur.enabled and
                 options.options.render.motionBlur.shutterAngle == 270 and
                 options.options.render.vignetteStops == 1.5 and
                 options.options.render.chromaticAberration == 3.25 and
                 options.options.render.filmGrain == 0.65 and
                 options.options.render.colorLutIntensity == 0.35 and
                 changes == 1)

    var read: String
    expect catalog.run("main", "prism.view.render.get", [], func|ref read|(value) fail { read = Format.toString("%", value) })
    Swag.require(Utf8.contains(read.toString(), "Aces"))
    Swag.require(Utf8.contains(read.toString(), "focusDistance"))
    Swag.require(Utf8.contains(read.toString(), "vignetteStops"))
    Swag.require(Utf8.contains(read.toString(), "chromaticAberration"))
    Swag.require(Utf8.contains(read.toString(), "filmGrain"))
    Swag.require(Utf8.contains(read.toString(), "colorLutIntensity"))

    requireError(try catalog.run("main", "prism.view.render.set", ["render.volumetricFog.density:", "-1"]))
    requireError(try catalog.run("main", "prism.view.render.set", ["render.depthOfField.aperture:", "0"]))
    requireError(try catalog.run("main", "prism.view.render.set", ["render.depthOfField.focusDistance:", "-1"]))
    requireError(try catalog.run("main", "prism.view.render.set", ["render.motionBlur.shutterAngle:", "361"]))
    requireError(try catalog.run("main", "prism.view.render.set", ["render.vignetteStops:", "-1"]))
    requireError(try catalog.run("main", "prism.view.render.set", ["render.vignetteStops:", "4.1"]))
    requireError(try catalog.run("main", "prism.view.render.set", ["render.chromaticAberration:", "-1"]))
    requireError(try catalog.run("main", "prism.view.render.set", ["render.chromaticAberration:", "8.1"]))
    requireError(try catalog.run("main", "prism.view.render.set", ["render.filmGrain:", "-0.1"]))
    requireError(try catalog.run("main", "prism.view.render.set", ["render.filmGrain:", "1.1"]))
    requireError(try catalog.run("main", "prism.view.render.set", ["render.colorLutIntensity:", "1.1"]))
    Swag.require(changes == 1)

    expect catalog.run("main", "prism.view.colorLut.set", ["path:", ""])
    Swag.require(view.colorLutSet and view.colorLut.size == 0)

    requireError(try catalog.run("main", "prism.view.render.set", ["quality:", "Reference", "render.toneMapper:", "Clamp"]))
    requireError(try catalog.run("main", "prism.view.render.set", ["groups.shadows:", "Low", "render.toneMapper:", "Clamp"]))
    Swag.require(options.options.render.toneMapper == .Aces and changes == 1)

    expect catalog.run("main", "prism.view.render.set", ["groups.shadows:", "Low", "groups.reflections:", "UltraHigh"])
    Swag.require(not options.options.render.shadows.enabled and options.options.render.tracedReflections.samples == 5)
    Swag.require(options.options.render.toneMapper == .Aces and changes == 2)

    expect catalog.run("main", "prism.view.render.set", ["quality:", "Reference"])
    Swag.require(options.options.quality == .Reference and not options.options.groups.isCustom() and changes == 3)
    requireError(try catalog.run("main", "prism.view.render.set", ["groups.shadows:", "Low"]))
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
    scene.nodes[0].children.add(cast(u32, scene.nodes.count))
    scene.nodes.add({light: cast(u32, scene.lights.count), translation: {1, 2, 3}})
    scene.lights.add({kind: .Rect, intensity: 50, width: 2})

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

    expect catalog.run("main", "prism.view.camera.fov.set", ["degrees:", "60"])
    Swag.require(Math.abs(camera.verticalFov.toDegrees() - 60) < 0.001 and changes == 1)
    requireError(try catalog.run("main", "prism.view.camera.fov.set", ["degrees:", "180"]))
    Swag.require(changes == 1)

    expect catalog.run("main", "prism.view.camera.preset", ["view:", "Right"])
    Swag.require(Math.abs(camera.yaw.toDegrees() - 90) < 0.001 and camera.pitch.toDegrees() == 0 and changes == 2)
    expect catalog.run("main", "prism.view.camera.preset", ["view:", "Top"])
    Swag.require(camera.pitch.toDegrees() > 88)

    expect catalog.run("main", "prism.view.camera.fit")
    Swag.require(camera.distance > 1 and camera.sceneRadius > 1 and changes == 4)
    requireError(try catalog.run("main", "prism.view.camera.fit", ["authored: true"]))

    let height = camera.halfHeightAt(camera.distance)
    expect catalog.run("main", "prism.view.camera.projection.set", ["orthographic: true"])
    Swag.require(camera.halfHeight == height)
    expect catalog.run("main", "prism.view.camera.projection.set", ["orthographic: false"])
    Swag.require(not camera.isOrthographic() and Math.isEqualEpsilon(camera.halfHeightAt(camera.distance), height, 1e-4))
    requireError(try catalog.run("main", "prism.view.camera.projection.set"))

    var stats: String
    expect catalog.run("main", "prism.scene.stats", [], func|ref stats|(value) fail { stats = Format.toString("%", value) })
    Swag.require(Utf8.contains(stats.toString(), "triangles") and Utf8.contains(stats.toString(), "24"))
    Swag.require(Utf8.contains(stats.toString(), "meshPlacements") and summary.counts.meshPlacements == 2)

    var nodes: String
    expect catalog.run("main", "prism.scene.node.list", ["offset:", "1", "count:", "1"], func|ref nodes|(value) fail { nodes = Format.toString("%", value) })
    Swag.require(Utf8.contains(nodes.toString(), "total"))
    requireError(try catalog.run("main", "prism.scene.node.list", ["count:", "0"]))

    var lit = false
    expect catalog.run("main", "prism.scene.light.list", [], func|ref lit, ref scene|(value) fail
    {
        if value is Prism.SceneLightList as list
        {
            let world = scene.worldTransforms()[scene.nodes.count - 1]
            lit = list.lights.count == 1 and list.lights[0].node == scene.nodes.count - 1 and
                  list.lights[0].light.kind == .Rect and list.lights[0].light.intensity == 50 and
                  list.lights[0].position == world.transformPoint({0, 0, 0}) and list.lights[0].direction.z < 0
        }
    })
    Swag.require(lit)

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
    requireError(try catalog.run("main", "prism.animation.set", ["clip:", "2"]))
    Swag.require(players.isEmpty())
    requireError(try catalog.run("main", "prism.animation.set", ["player:", "3", "paused:", "true"]))
    Swag.require(players.isEmpty())
    requireError(try catalog.run("main", "prism.animation.set", ["weight:", "2"]))
    Swag.require(players.isEmpty())
}

// A headless host can match delayed timing results to the request that was measured.
#test
{
    var view:   Prism.View
    var camera: Prism.OrbitCamera
    let provider = Prism.ViewCommands{view: ref view, camera: ref camera,
                                      cameraChanged: func()->Prism.CameraChange => Prism.CameraChange{}}
    var catalog: Commands.Catalog
    expect provider.register(ref catalog, "main", "View")

    let name = Prism.ViewCommands.Timings.name
    var result:  Prism.FrameTimings
    let receive: Commands.Receive = func|ref result|(value) fail
    {
        if value is Prism.FrameTimings as timings
        {
            result = timings
        }
    }

    expect catalog.run("main", name, [], receive)
    Swag.require(not result.measured and not result.frameRequest and not result.simulationTick.known)

    view.frameSerial          = 8
    view.stats.frameIndex     = 4
    view.stats.frameRequest   = 6
    view.stats.originRevision = 29
    view.stats.simulationTick = {known: true, value: 0}
    view.stats.submitNs       = 15
    expect catalog.run("main", name, [], receive)
    Swag.require(view.status().completedFrame == 8 and result.measured and result.frameIndex == 4)
    Swag.require(result.frameRequest == 6 and result.originRevision == 29)
    Swag.require(result.simulationTick.known and result.simulationTick.value == 0 and not result.submissionSerial)

    let encoded = expect Mcp.runTargetCommand(ref catalog, "{\"target\":\"main\",\"name\":\"prism.view.frameStats\"}")
    Swag.require(Utf8.contains(encoded, "\"frameRequest\"") and Utf8.contains(encoded, "\"simulationTick\""), encoded)
}

// A startup rejection retires frame requests and retains its Vulkan details.
#test
{
    var view: Prism.View
    view.ready.init()
    defer view.ready.release()
    view.wake.init()
    defer view.wake.release()
    Swag.require(not view.status().startupFailure.known)

    let pending = view.request({}, 1, 1, {})
    Swag.require(view.status().pendingFrame == pending and view.hasRequest())
    scope
    {
        let requirement = String.from("dedicated compute queue")
        let cause       = Gpu.VulkanStartupError{"missing capability", reason: .RequiredFeature, requirement: requirement.toString()}
        view.failStartup(String.from("device failed to open"), cause)
    }

    var camera:  Prism.OrbitCamera
    var catalog: Commands.Catalog
    let provider = Prism.ViewCommands{view: ref view, camera: ref camera,
                                      cameraChanged: func()->Prism.CameraChange => Prism.CameraChange{}}
    expect provider.register(ref catalog, "main", "View")
    let encoded = expect Mcp.runTargetCommand(ref catalog, "{\"target\":\"main\",\"name\":\"prism.view.status\"}")
    let reason  = Format.toString("\"reason\":%", cast(u32, Gpu.VulkanStartupFailure.RequiredFeature))
    Swag.require(Utf8.contains(encoded, "\"startupFailure\"") and
                 Utf8.contains(encoded, reason.toString()) and
                 Utf8.contains(encoded, "dedicated compute queue"),
                 encoded)
    let status = view.status()
    Swag.require(status.startupFailed and status.failure == "device failed to open")
    Swag.require(status.startupFailure.known and status.startupFailure.reason == .RequiredFeature)
    Swag.require(status.startupFailure.requirement == "dedicated compute queue")
    Swag.require(status.completedFrame == pending and not status.pendingFrame and not view.hasRequest())
    Swag.require(not status.completedTiming.requestedAt and not status.completedTiming.publishedAt)

    let later  = view.request({}, 1, 1, {})
    let failed = view.status()
    Swag.require(later > pending and failed.requestedFrame == later and failed.completedFrame == later)
    Swag.require(not failed.pendingFrame and not view.hasRequest())
    Swag.require(not failed.completedTiming.requestedAt and not failed.completedTiming.publishedAt)
    Swag.require(failed.failure == status.failure and failed.startupFailure.requirement == "dedicated compute queue")
    Swag.require(failed.startupFailed and
                 failed.startupFailure.reason == .RequiredFeature and
                 not failed.deviceLost)
}

// The device profile is discoverable and reports startup state in a headless command catalog.
#test
{
    var view:   Prism.View
    var camera: Prism.OrbitCamera
    let provider = Prism.ViewCommands{view: ref view, camera: ref camera,
                                      cameraChanged: func()->Prism.CameraChange => Prism.CameraChange{}}
    var catalog: Commands.Catalog
    expect provider.register(ref catalog, "main", "View")

    let name   = Prism.ViewCommands.DeviceProfile.name
    var listed = false
    for entry in catalog.entries("main") where entry.spec.name == name
    {
        listed = not entry.disabled and entry.spec.description.count != 0
    }

    Swag.require(listed)
    var read = false
    expect catalog.run("main", name, [], func|ref read|(value) fail
    {
        if value is Prism.ViewDeviceProfile as profile
        {
            read = not profile.opened and
                   profile.adapterId.isNull() and
                   profile.enabledExtensions.isEmpty() and
                   not profile.extensionFeatures.depthClipControl
        }
    })
    Swag.require(read)
    requireError(try catalog.run("main", name, ["unused"]), Errors.BadParameterError)

    let encoded = expect Mcp.runTargetCommand(ref catalog, "{\"target\":\"main\",\"name\":\"prism.view.deviceProfile\"}")
    Swag.require(Utf8.contains(encoded, "\"opened\"") and
                 Utf8.contains(encoded, "\"queueFamilies\"") and
                 Utf8.contains(encoded, "\"enabledExtensions\"") and
                 Utf8.contains(encoded, "\"extensionFeatures\"") and
                 Utf8.contains(encoded, "\"swapchainMaintenance1\""),
                 encoded)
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

    requireError(try catalog.run("main", name, ["start: true", "stop: true"]))

    requireError(try catalog.run("main", name, ["durationMs: 0"]))

    requireError(try catalog.run("main", name, ["durationMs: 60001"]))

    expect catalog.run("main", name, ["stop: true"], func(value) fail
    {
        if value is Prism.SnapshotStatus as status
        {
            Swag.require(status.phase == .Idle)
        }
    })

    // A close mark from an old HUD frame must never start another capture.
    let toggle      = Prism.ViewCommands.ToggleProfile.name
    var stoppedIdle = false
    expect catalog.run("main", toggle, ["stop: true"], func|ref stoppedIdle|(value) fail
    {
        if value is Prism.SnapshotStatus as status
        {
            stoppedIdle = status.phase == .Idle
        }
    })
    Swag.require(stoppedIdle)

    requireError(try catalog.run("main", toggle, ["durationMs: 1"]))
    Swag.require(view.profileStatus().phase == .Idle)
}

// The opening camera of a scene frames it in the place of the first one, unless a caller names a camera or nothing places it.
#test
{
    var scene: Prism.Scene
    for index in 3
    {
        scene.cameras.add({})
        scene.nodes.add({translation: {cast(f32, index) * 10, 0, 5}, camera: index == 2 ? Prism.NoCamera : cast(u32, index)})
        scene.roots.add(cast(u32, index))
    }

    for opening in [Prism.NoCamera, 0, 1, 2]
    {
        scene.openingCamera = opening
        let expected = opening == 1 ? 10_f32 : 0_f32
        var orbit: Prism.OrbitCamera
        Swag.require(orbit.fitScene(ref scene))
        Swag.require(Math.abs(orbit.position().x - expected) < 1e-4)
        Swag.require(Math.abs(Prism.SceneSummary.of(ref scene).authored.position().x - expected) < 1e-4)
        Swag.require(orbit.fitScene(ref scene, 0) and Math.abs(orbit.position().x) < 1e-4)
    }
}
