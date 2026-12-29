#global private

using Core, Core.Math

// The shader file of these tests, as a developer has it: with comments, which the program does not embed, and indentation.
const ReloadSource = """
    #global internal
    #global namespace Shading

    struct ReloadPush
    {
        color:  F32x4
        values: u32
        base:   u32
        spare:  U32x2
    }

    struct ReloadVertex
    {
        #[Swag.Shader.Position]
        position: F32x4
        color:    F32x4
    }

    // The color of every pipeline of the file.
    func tint(color: F32x4)->F32x4
    {
        return color // As it comes.
    }

    struct ReloadCorner
    {
        xy: F32x2
    }

    #[Swag.Shader.Vertex]
    func placeReload(#[Swag.Shader.StageInput] corner: ReloadCorner)->ScreenVertex => {[corner.xy.x, corner.xy.y, 0, 1]}

    #[Swag.Shader.Fragment]
    func paintReload!{Scale: u32}(push: ReloadPush)->F32x4 => tint(push.color) * cast(f32, Scale)

    #[Swag.Shader.Compute(4)]
    func fillReload(push: ReloadPush)
    {
        let at = Swag.Shader.globalInvocationId().x
        writableAt!{u32}(push.values)[at] = push.base + at
    }

    #[Swag.Shader.Mesh(1)]
    func coverReload(push: ReloadPush, vertices: *[3] ReloadVertex, triangles: *[1] U32x3)
    {
        Swag.Shader.setMeshOutputs(3, 1)
        for corner in 3_u32
        {
            let place = squareCorner(corner) * 4 - 1
            (deref vertices)[corner] = {[place.x, place.y, 0, 1], tint(push.color)}
        }

        (deref triangles)[0] = [0, 1, 2]
    }

    #[Swag.Shader.Fragment]
    func paintMeshReload(#[Swag.Shader.StageInput] point: ReloadVertex)->F32x4 => point.color

    struct VaryingOut
    {
        #[Swag.Shader.Position]
        position: F32x4
        channels: F32x4
    }

    struct VaryingIn
    {
        channels: F32x4 // Read varying.
    }

    #[Swag.Shader.Vertex]
    func coverVarying(push: ReloadPush)->VaryingOut
    {
        let place = squareCorner(Swag.Shader.vertexIndex()) * 4 - 1
        return {[place.x, place.y, 0, 1], push.color}
    }

    #[Swag.Shader.Fragment]
    func paintVarying(#[Swag.Shader.StageInput] point: VaryingIn)->F32x4
    {
        let green = point.channels.y == 1 ? 1.0_f32 : 0
        return [1 - green, green, 0, 1]
    }
    """

// The constants that the test gives to these shaders.
struct ReloadConstants
{
    color:  Vector4 = {0, 1, 0, 1}
    values: u32
    base:   u32     = 100
    spare:  [2] u32
}

const ReloadFile: string = #run swagFile("paint.swg", ReloadSource)

func reloadStage(entry: string, arguments: [..] const u64 = [])->string => kept(swagStage(entry, [SwagCommon, SwagFullScreen, ReloadFile], arguments))

const PlaceReload:     string = #run reloadStage("placeReload")
const PaintReload:     string = #run reloadStage("paintReload", [1])
const PaintReloadMore: string = #run reloadStage("paintReload", [2])
const FillReload:      string = #run reloadStage("fillReload")
const CoverReload:     string = #run reloadStage("coverReload")
const PaintMeshReload: string = #run reloadStage("paintMeshReload")

// A device that watches a copy of the file in a temporary folder.
#[Swag.NoCopy]
struct ReloadTrial
{
    folder:      String
    path:        String
    late device: *VulkanDevice
    saves:       u64
}

impl ReloadTrial
{
    func create(source: string = ReloadSource)->ReloadTrial
    {
        var result: #returntype
        result.folder = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-prism-reload-%", Guid128.random()))
        let shaders = Path.combine(result.folder, "src", "shaders")
        expect Directory.create(shaders, recurse: true)

        // The name on the disk is longer than the one in the stages, and another file has the end of its name.
        result.path = Path.combine(shaders, "reload.paint.swg")
        expect File.writeAllText(result.path, source)
        expect File.writeAllText(Path.combine(shaders, "other.paint.swg"), "#global internal\n#global namespace Shading\n")
        result.device = openTestDevice({validation: true, shaderFallbacks: false})
        expect result.device.watchShaders(result.folder)
        return result
    }

    mtd close()
    {
        closeTestDevice(.device)
        catch Directory.delete(.folder, recurse: true)
    }

    // Writes the file with `what` replaced by `by`, and waits until the device has read it.
    mtd save(what: string = "", by: string = "")
    {
        var source = String.from(ReloadSource)
        if what.count
        {
            Swag.require(source.contains(what))
            source.replace(what, by)
        }

        expect File.writeAllText(.path, source)
        .saves += 1
        while .device.shaderReload().saves < .saves
        {
            Swag.require(expect Gpu.Diagnostics.waitForShaderSave(.device, Time.Duration.fromSeconds(20)), "the device did not see the change of the file")
        }
    }

    // Submits until every changed pipeline is built and took the place of the former one.
    mtd settle()
    {
        let gpu: IDevice = .device
        for
        {
            var commands: CommandList
            discard expect submitList(gpu, ref commands)
            if .device.shaderReload().pending == 0 and not Gpu.Diagnostics.hasWaitingShaderReload(.device)
            {
                return
            }

            .device.waitForShaderCooks()
        }
    }

    // Returns the color that a pipeline gives to the middle of a target.
    mtd color(pipeline: PipelineHandle, isMesh = false, vertices: BufferHandle = {})->u32
    {
        let gpu: IDevice = .device
        let target       = expect gpu.createTarget({width: 8, height: 8})
        defer gpu.destroyTarget(target)
        var commands: CommandList
        commands.beginPass(target, {0, 0, 0, 1})
        commands.setPipeline(pipeline)
        commands.setPushConstants(ReloadConstants{})
        if vertices.isValid()
        {
            commands.setVertexBuffer(0, vertices, #sizeof(Vector2))
        }

        if isMesh
        {
            commands.drawMeshTasks(1)
        }
        else
        {
            commands.draw(3)
        }

        commands.endPass()
        discard expect submitList(gpu, ref commands)
        return (expect Prism.readTarget(gpu, target)).pixelColor(4, 4).argb
    }

    // Returns the second value that a compute pipeline writes.
    mtd value(pipeline: PipelineHandle)->u32
    {
        let gpu: IDevice = .device
        let values       = expect gpu.createBuffer({size: 16, usage: .Storage | .CopySource}, [])
        let readback     = expect gpu.createBuffer({size: 16, usage: .CopyDest, memory: .Readback}, [])
        let entry        = expect gpu.createBufferDescriptor(values, 0, 0)
        defer
        {
            gpu.destroyDescriptor(entry)
            gpu.destroyBuffer(values)
            gpu.destroyBuffer(readback)
        }

        var commands: CommandList
        commands.barrier(Barrier.ofBuffer(values, .AnyRead, .ShaderWrite))
        commands.setPipeline(pipeline)
        commands.setPushConstants(ReloadConstants{values: entry.index})
        commands.dispatch(1)
        commands.barrier(Barrier.ofBuffer(values, .ShaderWrite, .CopySource))
        commands.copyBuffer(values, 0, readback, 0, 16)
        expect gpu.wait(expect submitList(gpu, ref commands))
        expect gpu.invalidateBuffer(readback, 0, 16)
        var result: u32
        Memory.copy(ref result, (expect gpu.mapBuffer(readback)).buffer + 4, 4)
        return result
    }

    mtd createPaint(fragment: string, depthTest = false)->PipelineHandle
    {
        let gpu: IDevice = .device
        return expect gpu.createPipeline({shaders: {CoverScreenSwag, fragment, name: "test.reload.paint"}, cullMode: .None, depthTest: depthTest, pushConstantBytes: #sizeof(ReloadConstants)})
    }

    mtd createFill()->PipelineHandle
    {
        let gpu: IDevice = .device
        return expect gpu.createComputePipeline({shaders: {compute: FillReload, name: "test.reload.fill"}, pushConstantBytes: #sizeof(ReloadConstants)})
    }
}

// A saved file changes every pipeline that holds it, under the same handle: the variants of a shader, a compute one and a mesh
// one. A mistake leaves what was drawn and tells where it is, once for all of them, until it is corrected.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var trial = ReloadTrial.create()
    defer trial.close()
    let gpu:  IDevice = trial.device
    let paint         = trial.createPaint(PaintReload)
    let deep          = trial.createPaint(PaintReload, depthTest: true)
    let more          = trial.createPaint(PaintReloadMore)
    let fill          = trial.createFill()
    let isMeshed      = gpu.features().meshShaders
    var mesh: PipelineHandle
    if isMeshed
    {
        mesh = expect gpu.createPipeline({shaders: {mesh: CoverReload, fragment: PaintMeshReload, name: "test.reload.mesh"}, cullMode: .None, depthTest: false, pushConstantBytes: #sizeof(ReloadConstants)})
    }

    let count = isMeshed ? 5_u64 : 4
    let check = func|ref trial, paint, deep, more, mesh, isMeshed|(color: Pixel.Argb)
    {
        Swag.require(trial.color(paint) == color)
        Swag.require(trial.color(deep) == color)
        Swag.require(trial.color(more) == color)
        Swag.require(not isMeshed or trial.color(mesh, isMesh: true) == color)
    }

    check(Pixel.Argb.Lime)
    Swag.require(trial.value(fill) == 101)
    Swag.require(trial.device.shaderReload().files == 2)
    let shaders = trial.device.stats().shaderCompiles

    trial.save("return color", "return color.yxzw")
    trial.settle()
    check(Pixel.Argb.Red)
    Swag.require(trial.value(fill) == 101)
    Swag.require(trial.device.shaderReload().reloaded == count)
    Swag.require(trial.device.shaderReload().message.isEmpty())

    // No tier holds a shader that comes from the folder.
    Swag.require(trial.device.stats().shaderCompiles == shaders)

    trial.save("push.base + at", "push.base * 2 + at")
    trial.settle()
    check(Pixel.Argb.Lime)
    Swag.require(trial.value(fill) == 201)

    // All pipelines in the failed save keep their previous shaders. Shared diagnostics
    // identify the original line and column once.
    trial.save("return color", "return missingColor")
    trial.settle()
    check(Pixel.Argb.Lime)
    Swag.require(trial.value(fill) == 201)
    let broken = trial.device.shaderReload()
    Swag.require(broken.failed == count - 1)
    Swag.require(Utf8.startsWith(broken.message, Format.toString("%:22:12: ", trial.path)), broken.message)
    Swag.require(Utf8.contains(broken.message, "missingColor"))
    Swag.require(Utf8.indexOf(broken.message, "missingColor", Utf8.indexOf(broken.message, "\n")) == Swag.U64.Max or not Utf8.contains(broken.message, "\n"))

    // A pipeline created from now on takes the text of the folder too.
    trial.save("return color", "return color.yxzw")
    trial.settle()
    check(Pixel.Argb.Red)
    Swag.require(trial.value(fill) == 101)
    Swag.require(trial.device.shaderReload().message.isEmpty())
    let newer = trial.createPaint(PaintReload)
    trial.settle()
    Swag.require(trial.color(newer) == Pixel.Argb.Red)

    trial.save()
    trial.settle()
    check(Pixel.Argb.Lime)
    Swag.require(trial.color(newer) == Pixel.Argb.Lime)
    for pipeline in [paint, deep, more, fill, newer, mesh]
    {
        gpu.destroyPipeline(pipeline)
    }
}

// A program older than its shader files draws with the files from the start.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var source = String.from(ReloadSource)
    source.replace("return color", "return color.yxzw")
    var trial = ReloadTrial.create(source)
    defer trial.close()
    let paint = trial.createPaint(PaintReload)
    trial.settle()
    Swag.require(trial.color(paint) == Pixel.Argb.Red)
    Swag.require(trial.device.shaderReload().saves == 0)
}

// Every dependent pipeline publishes together. A compile error or a newer save keeps
// the previous generation visible until a complete set is ready.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var trial = ReloadTrial.create()
    defer trial.close()
    let paint = trial.createPaint(PaintReload)
    let more  = trial.createPaint(PaintReloadMore)
    let gpu: IDevice = trial.device
    defer gpu.destroyPipeline(paint)
    defer gpu.destroyPipeline(more)
    Swag.require(trial.color(paint) == Pixel.Argb.Lime and trial.color(more) == Pixel.Argb.Lime)

    const Entry = "func paintReload!{Scale: u32}(push: ReloadPush)->F32x4 => tint(push.color) * cast(f32, Scale)"
    const Broken = """
        func paintReload!{Scale: u32}(push: ReloadPush)->F32x4
        {
            #static if Scale == 2
            {
                return missingColor
            }

            return [1, 0, 0, 1]
        }
        """
    trial.save(Entry, Broken)
    trial.settle()
    let broken = trial.device.shaderReload()
    let first = trial.color(paint)
    let second = trial.color(more)
    Swag.require(broken.failed == 1 and broken.reloaded == 0)
    Swag.require(first == Pixel.Argb.Lime and second == Pixel.Argb.Lime)

    let lanes = trial.device.pipelineConcurrency()
    trial.device.setPipelineConcurrency(0)
    defer trial.device.setPipelineConcurrency(lanes)
    trial.save("return color // As it comes.", "return color.yxzw")
    Swag.require(trial.color(paint) == Pixel.Argb.Lime)
    Swag.require(trial.device.shaderReload().pending == 2)

    trial.save("return color // As it comes.", "return color.xzyw")
    trial.device.setPipelineConcurrency(lanes)
    trial.device.waitForShaderCooks()
    Swag.require(trial.color(paint) != Pixel.Argb.Red)
    Swag.require(trial.color(more) != Pixel.Argb.Red)
    trial.settle()
    Swag.require(trial.color(paint) == Pixel.Argb.Blue and trial.color(more) == Pixel.Argb.Blue)
}

// What the program gives to a shader is what it was built with: another size of the push constants or of the groups is refused,
// a constant that is no longer read is not, and a structure with other fields is pointed out.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var trial = ReloadTrial.create()
    defer trial.close()
    let paint = trial.createPaint(PaintReload)
    let fill  = trial.createFill()

    trial.save("    base:   u32\n", "    base:   u32\n    more:   U32x4\n")
    trial.settle()
    let grown = trial.device.shaderReload()
    Swag.require(grown.failed == 2 and grown.reloaded == 0)
    Swag.require(Utf8.contains(grown.message, "push constants") and Utf8.contains(grown.message, "rebuild the program"), grown.message)
    Swag.require(Utf8.contains(grown.message, "the structure 'ReloadPush' changed"), grown.message)
    Swag.require(trial.color(paint) == Pixel.Argb.Lime and trial.value(fill) == 101)

    trial.save("Compute(4)", "Compute(8)")
    trial.settle()
    let wide = trial.device.shaderReload()
    Swag.require(Utf8.contains(wide.message, "8 x 1 x 1") and Utf8.contains(wide.message, "rebuild the program"), wide.message)
    Swag.require(trial.value(fill) == 101)

    trial.save("=> tint(push.color) * cast(f32, Scale)", "=> [0, 0, cast(f32, Scale), 1]")
    trial.settle()
    Swag.require(trial.device.shaderReload().message.isEmpty())
    Swag.require(trial.color(paint) == Pixel.Argb.Blue)
    let gpu: IDevice = trial.device
    gpu.destroyPipeline(paint)
    gpu.destroyPipeline(fill)
}

// Equal-size type and offset edits preserve the previous pipeline. Field names can change
// while their storage layout stays compatible.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var trial = ReloadTrial.create()
    defer trial.close()
    let paint = trial.createPaint(PaintReload)
    let gpu: IDevice = trial.device
    defer gpu.destroyPipeline(paint)

    trial.save("spare:  U32x2", "spare:  F32x2")
    trial.settle()
    let retyped = trial.device.shaderReload()
    Swag.require(retyped.failed == 1 and retyped.reloaded == 0)
    Swag.require(retyped.message.contains("push-constant layout"), retyped.message)
    Swag.require(trial.color(paint) == Pixel.Argb.Lime)

    trial.save("    values: u32\n    base:   u32\n    spare:  U32x2",
               "    spare:  U32x2\n    values: u32\n    base:   u32")
    trial.settle()
    let moved = trial.device.shaderReload()
    Swag.require(moved.failed == 2 and moved.reloaded == 0)
    Swag.require(moved.message.contains("push-constant layout"), moved.message)
    Swag.require(trial.color(paint) == Pixel.Argb.Lime)

    trial.save("spare:  U32x2", "padding: U32x2")
    trial.settle()
    let renamed = trial.device.shaderReload()
    Swag.require(renamed.failed == 2 and renamed.reloaded == 1)
    Swag.require(trial.color(paint) == Pixel.Argb.Lime)
}

// A vertex input keeps its type as well as its location across a reload.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var trial = ReloadTrial.create()
    defer trial.close()
    let gpu: IDevice = trial.device
    let corners: [6] f32 = [-1, -1, 3, -1, -1, 3]
    let vertices = expect gpu.createBuffer({size: #sizeof(corners), usage: .Vertex},
                                          Swag.makeSlice(cast([*] const u8, ref corners[0]), #sizeof(corners)))
    defer gpu.destroyBuffer(vertices)
    let attributes: [1] VertexAttribute = [{location: 0, format: .Float2, slot: 0}]
    let paint = expect gpu.createPipeline({shaders: {PlaceReload, PaintReload, name: "test.reload.attributes"},
                                           attributes: attributes, cullMode: .None, depthTest: false, pushConstantBytes: #sizeof(ReloadConstants)})
    defer gpu.destroyPipeline(paint)
    Swag.require(trial.color(paint, vertices: vertices) == Pixel.Argb.Lime)

    trial.save("xy: F32x2", "xy: F32x4")
    trial.settle()
    let changed = trial.device.shaderReload()
    Swag.require(changed.failed == 1 and changed.reloaded == 0)
    Swag.require(changed.message.contains("vertex attribute 0 changed"), changed.message)
    Swag.require(trial.color(paint, vertices: vertices) == Pixel.Argb.Lime)

    trial.save("return color // As it comes.", "return [1, 0, 0, color.w]")
    trial.settle()
    let mended = trial.device.shaderReload()
    Swag.require(mended.failed == 1 and mended.reloaded == 1)
    Swag.require(trial.color(paint, vertices: vertices) == Pixel.Argb.Red)
}

// A failed vertex-to-fragment link retains the original pipeline until both stages agree.
const CoverVarying = #run reloadStage("coverVarying")
const PaintVarying = #run reloadStage("paintVarying")

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var trial = ReloadTrial.create()
    defer trial.close()
    let gpu: IDevice = trial.device
    let paint = expect gpu.createPipeline({shaders: {CoverVarying, PaintVarying, name: "test.reload.varying"},
                                           cullMode: .None, depthTest: false, pushConstantBytes: #sizeof(ReloadConstants)})
    defer gpu.destroyPipeline(paint)
    Swag.require(trial.color(paint) == Pixel.Argb.Lime)

    trial.save("channels: F32x4 // Read varying.", "channels: U32x4 // Read varying.")
    trial.settle()
    let changed = trial.device.shaderReload()
    Swag.require(changed.failed == 1 and changed.reloaded == 0)
    Swag.require(changed.message.contains("varying location 0") and trial.color(paint) == Pixel.Argb.Lime)

    trial.save("return [1 - green, green, 0, 1]", "return [green, 1 - green, 0, 1]")
    trial.settle()
    let mended = trial.device.shaderReload()
    Swag.require(mended.failed == 1 and mended.reloaded == 1)
    Swag.require(trial.color(paint) == Pixel.Argb.Red)
    Swag.require(trial.device.stats().validationMessages == 0)
}

// A view follows the shaders of Prism from a command, between two frames: every file that its pipelines hold is found from the text of the
// program, none differs before an edit, and the next frame after one shows it.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let sources = Path.combine(testSourceRoot(), "..", "src")
    let copy    = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-prism-reload-%", Guid128.random()))
    defer catch Directory.delete(copy, recurse: true)
    for file in expect Gpu.Diagnostics.shaderSourcePaths(sources)
    {
        let place = Path.combine(copy, file[sources.length + 1 until])
        expect Directory.create(unwrap Path.directoryName(place), recurse: true)
        expect File.duplicate(place, file.toString())
    }

    let view = expect View.open(shaderFallbacks: false)
    defer View.close(view)
    // Keep this test on the view's shader watch path with a small first-frame pipeline set.
    var settings: RenderSettings
    settings.setQuality(.Reference)
    view.setRenderSettings(settings)
    var camera: OrbitCamera
    var scene = screenCube()
    camera.fit(scene.bounds())
    view.setScene(#move scene)
    let before = expect view.render(camera, 32, 32, {0, 0, 0, 1})
    Swag.require(before.pixelColor(0, 0).argb == Pixel.Argb.Black)

    let provider = ViewCommands{view: view, camera: ref camera, cameraChanged: func||()->CameraChange => {}}
    var catalog: Commands.Catalog
    expect provider.register(ref catalog, "main", "Headless View")
    var status: ShaderReloadStatus
    let read = func|ref catalog, ref status|(arguments: [..] const string)
    {
        expect catalog.run("main",
                           ViewCommands.ShaderReload.name,
                           arguments,
                           receive: func|ref status|(value) fail
                           {
                               if value is ShaderReloadStatus as result
                               {
                                   status = deref result
                               }
                           })
    }

    read([])
    Swag.require(status.folder.isEmpty() and status.files == 0)
    expect catalog.run("main", ViewCommands.StartShaderReload.name, [Format.toString("folder: %", copy).toString()], receive: null)
    read([])
    Swag.require(status.files > 100 and status.saves == 0 and status.pending == 0 and status.reloaded == 0)
    scope
    {
        let watched = Gpu.Diagnostics.checkEmbeddedSources(unwrap view.shaderDevice)
        Swag.require(watched.tracked > 20)
        for file in watched.mismatches
        {
            Swag.require(false, file.toString())
        }
    }

    // Reload a shared source first, so every rebuilt stage needs its original variant flags.
    let surface = Path.combine(copy, "renderer", "shaders", "surface.swg")
    let originalSurface = expect File.readAllText(surface)
    expect File.writeAllText(surface, String.join(originalSurface.toString(), "\nconst ReloadSurfaceProbe = true\n").toString())
    read(["rescan: true"])
    Swag.require(status.saves == 1)
    Threading.waitUntil("the shared source reloads across its pipelines", func|view, ref camera|()->bool
    {
        discard expect view.render(camera, 32, 32, {0, 0, 0, 1})
        let reload = view.shaderReload()
        Swag.require(reload.failed == 0, reload.message)
        return reload.reloaded > 1 and reload.pending == 0
    })

    let edited = Path.combine(copy, "renderer", "shaders", "tonemap.swg")
    var text   = expect File.readAllText(edited)
    const Clear = "return withAlpha(format == 3 ? vertex.backgroundLight : behind, push.background.w)"
    Swag.require(text.contains(Clear), "the tone map no longer uses the expected clear-color branch")
    text.replace(Clear, "return [1, 0, 1, 1]")
    expect File.writeAllText(edited, text)
    read(["rescan: true"])
    Swag.require(status.saves == 2)
    Threading.waitUntil("the edited tone map draws magenta", func|view, ref camera|()->bool
    {
        let frame  = expect view.render(camera, 32, 32, {0, 0, 0, 1})
        let reload = view.shaderReload()
        Swag.require(reload.failed == 0, reload.message)
        return frame.pixelColor(0, 0).argb == Pixel.Argb.Magenta
    })

    // A mistake is shown over the image, which goes on with the former shaders.
    let mended = String.from(text)
    text.replace("return [1, 0, 1, 1]", "return missingColor")
    expect File.writeAllText(edited, text)
    read(["rescan: true"])
    Threading.waitUntil("the broken tone map reports a failure", func|view, ref camera|()->bool
    {
        discard expect view.render(camera, 32, 32, {0, 0, 0, 1})
        return view.shaderReload().failed != 0
    })

    discard expect view.render(camera, 32, 32, {0, 0, 0, 1})
    let warnings = view.warnings()
    Swag.require(warnings.count == 1 and
                 warnings[0].key == ViewWarnings.ShaderReloadKey and
                 warnings[0].message.contains("missingColor"))
    expect File.writeAllText(edited, mended)
    read(["rescan: true"])
    let after = expect view.render(camera, 32, 32, {0, 0, 0, 1})
    Swag.require(view.warnings().isEmpty())
    Swag.require(after.pixelColor(0, 0).argb == Pixel.Argb.Magenta)
    let middle = after.pixelColor(16, 16)
    Swag.require(middle.g > 0 and middle.argb != Pixel.Argb.Magenta)

    // Once stopped, a save changes nothing, and the view keeps what it draws.
    expect catalog.run("main", ViewCommands.StopShaderReload.name, [], receive: null)
    text = String.from(mended)
    text.replace("return [1, 0, 1, 1]", "return [0, 1, 0, 1]")
    expect File.writeAllText(edited, text)
    read(["rescan: true"])
    Swag.require(status.folder.isEmpty() and status.files == 0)
    for _ in 3
    {
        let kept = expect view.render(camera, 32, 32, {0, 0, 0, 1})
        Swag.require(kept.pixelColor(0, 0).argb == Pixel.Argb.Magenta)
    }

    // Without a folder, the view follows the sources that the program was built from, whose files take the place of the edited ones.
    expect catalog.run("main", ViewCommands.StartShaderReload.name, [], receive: null)
    read([])
    Swag.require(status.files > 100 and (Path.fileName(status.folder) orelse "") == "src", status.folder)
    Threading.waitUntil("the original tone map draws black", func|view, ref camera|()->bool
    {
        let frame  = expect view.render(camera, 32, 32, {0, 0, 0, 1})
        let reload = view.shaderReload()
        Swag.require(reload.failed == 0, reload.message)
        return frame.pixelColor(0, 0).argb == Pixel.Argb.Black
    })
}
