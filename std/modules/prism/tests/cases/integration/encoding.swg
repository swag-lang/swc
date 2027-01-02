#global private

using Core, Core.Math, Core.Errors

// Push constants of the cell shaders.
struct CellConstants
{
    offset:  Vector4     // Clip space offset of the quad.
    color:   Vector4     // Color painted, modulated by the texture.
    texture: u32         // Texture table entry of the texture.
    sampler: u32         // Sampler table entry it is read with.
}

// Moves a quad of the lower left cell of a four by four grid to its cell.
const CellVertex = #run testStage("placeCell", """
    struct CellPush
    {
        offset:  F32x4
        color:   F32x4
        texture: u32
        sampler: u32
    }

    struct CellCorner
    {
        position: F32x2
    }

    #[Swag.Shader.Vertex]
    func placeCell(#[Swag.Shader.StageInput] corner: CellCorner, push: CellPush)->ScreenVertex
    {
        let place = corner.position + push.offset.xy
        return {[place.x, place.y, 0, 1]}
    }
    """)

// Paints a constant color, modulated by a texture of the table.
const CellFragment = #run testStage("paintCell", """
    struct CellPush
    {
        offset:  F32x4
        color:   F32x4
        texture: u32
        sampler: u32
    }

    #[Swag.Shader.Fragment]
    func paintCell(push: CellPush)->F32x4 => push.color * sampleTexture(push.texture, push.sampler, [0.5, 0.5])
    """)

// What the cell pipeline draws with: a quad, its indices, a white texture and its table entries.
struct CellResources
{
    gpu:      IDevice
    vertices: BufferHandle
    index:    BufferHandle
    texture:  TextureHandle
    sampler:  SamplerHandle
    white:    Descriptor     // Texture table entry of the white texture.
    linear:   Descriptor     // Sampler table entry of the default sampler.
    pipeline: PipelineHandle
}

impl CellResources
{
    // Creates the resources of a quad of corners `corners`, drawn by a pipeline that writes depth
    // when `depthWrite` is set.
    func create(gpu: IDevice, corners: [8] f32, depthWrite = true)->CellResources
    {
        let indices:    [6] u32 = [0, 1, 2, 0, 2, 3]
        let white:      [4] u8  = [255, 255, 255, 255]
        let attributes: [1] VertexAttribute = [{location: 0, format: .Float2, slot: 0}]
        var result:     #returntype
        result.gpu      = gpu
        result.vertices = expect gpu.createBuffer(BufferDesc{size: #sizeof(corners), usage: .Vertex}, Swag.makeSlice(cast([*] const u8, ref corners[0]), #sizeof(corners)))
        result.index    = expect gpu.createBuffer(BufferDesc{size: #sizeof(indices), usage: .Index}, Swag.makeSlice(cast([*] const u8, ref indices[0]), #sizeof(indices)))
        result.texture  = expect gpu.createTexture({width: 1, height: 1, format: .Rgba8, mipmaps: false}, white)
        result.sampler  = expect gpu.createSampler({})
        result.white    = expect gpu.createTextureDescriptor(result.texture)
        result.linear   = expect gpu.createSamplerDescriptor(result.sampler)
        result.pipeline = expect gpu.createPipeline({shaders: {CellVertex, CellFragment, name: "test.CellFragment"},
                                                     attributes: attributes,
                                                     pushConstantBytes: cast(u32, #sizeof(CellConstants)),
                                                     cullMode: .None,
                                                     depthWrite: depthWrite})
        return result
    }

    mtd release()
    {
        .gpu.destroyPipeline(.pipeline)
        .gpu.destroyDescriptor(.linear)
        .gpu.destroyDescriptor(.white)
        .gpu.destroySampler(.sampler)
        .gpu.destroyTexture(.texture)
        .gpu.destroyBuffer(.index)
        .gpu.destroyBuffer(.vertices)
    }

    // Records the pipeline and the buffers of the quad.
    mtd const bind(commands: *CommandList)
    {
        commands.setPipeline(.pipeline)
        commands.setVertexBuffer(0, .vertices, 8)
        commands.setIndexBuffer(.index, .U32)
    }

    // Returns the constants of a quad moved to cell `cell` of the grid, painted `color` times the
    // texture of entry `texture`, the white texture when none.
    mtd const constants(cell: u32, color: Vector4, texture: Descriptor = {})->CellConstants
    {
        let offset = Vector4{cast(f32, cell % 4) * 0.5, cast(f32, cell / 4) * 0.5, 0, 0}
        return {offset, color, texture.isValid() ? texture.index : .white.index, .linear.index}
    }
}

// Draws that share a pipeline, buffers and a texture, and differ only by their push constants,
// record one bind of each and only a push per draw, even when the list repeats the shared state
// before every draw: the texture comes from the tables, bound once per command buffer.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    var cells  = CellResources.create(gpu, [-1, -1, -0.5, -1, -0.5, -0.5, -1, -0.5])
    let target = expect gpu.createTarget({width: 32, height: 32})
    defer
    {
        gpu.destroyTarget(target)
        cells.release()
    }

    const Cells = 16_u32
    var commands: CommandList
    commands.beginPass(target, {0, 0, 0, 1})
    for cell in Cells
    {
        cells.bind(ref commands)
        commands.setPushConstants(cells.constants(cell, {0, 1, 0, 1}))
        commands.drawIndexed(6)
    }

    commands.endPass()

    let before = device.stats()
    discard expect submitList(gpu, ref commands)
    let after = device.stats()
    Swag.require(after.draws - before.draws == Cells)
    Swag.require(after.pipelineBinds - before.pipelineBinds == 1)
    Swag.require(after.vertexBufferBinds - before.vertexBufferBinds == 1)
    Swag.require(after.indexBufferBinds - before.indexBufferBinds == 1)
    Swag.require(after.pushConstantWrites - before.pushConstantWrites == Cells)

    // Every cell is drawn, at the offset of its own draw.
    let image = expect Prism.readTarget(gpu, target)
    for cell in Cells
    {
        let x = cast(s32, (cell % 4) * 8 + 4)
        let y = cast(s32, (cell / 4) * 8 + 4)
        Swag.require(image.pixelColor(x, y).argb == Pixel.Argb.Lime)
    }
}

// Builds a grid of `count` unit cubes sharing one material, placing `meshes` copies of one cube
// mesh in turn, so that one mesh draws as one instanced call and distinct meshes draw apart.
func cubeGrid(count: u32, meshes: u32 = 1)->Prism.Scene
{
    var result: #returntype
    for _ in meshes
    {
        var primitive: Prism.Primitive
        for corner in 8
        {
            primitive.positions.add({(corner & 1) ? 0.5 : -0.5, (corner & 2) ? 0.5 : -0.5, (corner & 4) ? 0.5 : -0.5})
        }

        let faces: [36] u32 = [0, 2, 3, 0, 3, 1, 4, 5, 7, 4, 7, 6, 0, 1, 5, 0, 5, 4,
                               2, 6, 7, 2, 7, 3, 0, 4, 6, 0, 6, 2, 1, 3, 7, 1, 7, 5]
        primitive.indices.add(faces)
        primitive.material = 0

        var mesh: Prism.Mesh
        mesh.primitives.add(#move primitive)
        result.meshes.add(#move mesh)
    }

    result.materials.add(Prism.Material{baseColor: {0.8, 0.05, 0.05, 1}, metallic: 0, roughness: 0.5})
    let side = cast(u32, Math.sqrt(cast(f32, count)))
    for index in count
    {
        result.nodes.add(Prism.Node{translation: {cast(f32, index % side) * 2, cast(f32, index / side) * 2, 0}, mesh: index % meshes})
        result.roots.add(index)
    }

    return result
}

// Returns the device counters of one steady frame of `scene`, after a first frame.
func steadyFrame(device: *Prism.VulkanDevice, scene: *const Prism.Scene)->Prism.VulkanDeviceStats
{
    let gpu: Prism.IDevice = device
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.balanceLists = false
    expect renderer.upload(scene)
    var world: Prism.RenderWorld
    world.extract(scene)

    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})

    let before = device.stats()
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let after = device.stats()
    var result: #returntype
    result.draws              = after.draws - before.draws
    result.pipelineBinds      = after.pipelineBinds - before.pipelineBinds
    result.vertexBufferBinds  = after.vertexBufferBinds - before.vertexBufferBinds
    result.indexBufferBinds   = after.indexBufferBinds - before.indexBufferBinds
    result.pushConstantWrites = after.pushConstantWrites - before.pushConstantWrites
    result.parallelLists      = after.parallelLists - before.parallelLists
    result.stateMismatches    = after.stateMismatches - before.stateMismatches
    return result
}

// A frame of four times as many instances of one material and one mesh records the same
// commands: each pass draws the instances of the mesh in one instanced call, which reads their
// transforms through the frame's draw slots and the bindless tables. No pipeline or buffer is
// bound again.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)

    const Few = 16_u32
    let small = steadyFrame(device, cubeGrid(Few))
    let large = steadyFrame(device, cubeGrid(Few * 4))
    Swag.require(small.draws >= 2 and small.draws < Few)
    Swag.require(large.draws == small.draws)
    Swag.require(large.pipelineBinds == small.pipelineBinds)
    Swag.require(large.vertexBufferBinds == small.vertexBufferBinds)
    Swag.require(large.indexBufferBinds == small.indexBufferBinds)
    Swag.require(large.pushConstantWrites == small.pushConstantWrites)

    Swag.require(small.stateMismatches == 0 and large.stateMismatches == 0)
}

// The render graph states its barriers, so the lists of a frame translate in parallel once they
// hold enough commands, and the frame is the frame of a translation in order.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)

    let scene = cubeGrid(16, 16)
    Gpu.Diagnostics.setParallelEncodingThreshold(device, Swag.U64.Max)
    let serial = steadyFrame(device, scene)
    Swag.require(serial.parallelLists == 0)
    Gpu.Diagnostics.setParallelEncodingThreshold(device, 0)
    let jobs = steadyFrame(device, scene)
    Swag.require(jobs.parallelLists > 1 and jobs.stateMismatches == 0)
    Swag.require(jobs.draws == serial.draws)
    Swag.require(jobs.pushConstantWrites == serial.pushConstantWrites)
}

// The lists of one submission translate as parallel jobs, while the record of states
// follows their barriers in list order: each list samples the target the list before it drew,
// through barriers whose `before` states only that order makes right.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    Gpu.Diagnostics.setParallelEncodingThreshold(device, 0)

    var cells = CellResources.create(gpu, [-1, -1, 1, -1, 1, 1, -1, 1])
    defer cells.release()

    // List zero paints its target lime; each later list copies the target before it.
    const Lists = 4
    var targets: [Lists] TargetHandle
    var entries: [Lists] Descriptor
    var lists:   [Lists] CommandList
    var slice:   Array!{*const CommandList}
    for list in Lists
    {
        targets[list] = expect gpu.createTarget({width: 8, height: 8, sampled: true})
        entries[list] = expect gpu.createTargetDescriptor(targets[list])
    }

    for list in Lists
    {
        let commands = ref lists[list]
        if list
        {
            commands.barrier(Barrier.ofTarget(targets[list - 1], .Color, .ColorTarget, .ShaderRead))
        }

        commands.beginPass(targets[list], {0, 0, 0, 1})
        cells.bind(commands)
        commands.setPushConstants(list ? cells.constants(0, {1, 1, 1, 1}, entries[list - 1]) : cells.constants(0, {0, 1, 0, 1}))
        commands.drawIndexed(6)
        commands.endPass()
        if list
        {
            commands.barrier(Barrier.ofTarget(targets[list - 1], .Color, .ShaderRead, .ColorTarget))
        }

        slice.add(commands)
    }

    let before = device.stats()
    discard expect gpu.submit(SubmitDesc{lists: slice.toSlice()})
    let after = device.stats()
    Swag.require(after.parallelLists - before.parallelLists == Lists)
    Swag.require(after.stateMismatches == before.stateMismatches)
    Swag.require(after.draws - before.draws == Lists)
    Swag.require(after.validationMessages == before.validationMessages)
    for list in Lists
    {
        Swag.require((expect Prism.readTarget(gpu, targets[list])).pixelColor(4, 4).argb == Pixel.Argb.Lime)
        gpu.destroyDescriptor(entries[list])
        gpu.destroyTarget(targets[list])
    }
}

// Records `draws` overlapping draws of one pass over `target`, from draw `first`: draw `d` covers
// cell `d % 16` of the four by four grid in a color of its own, so a later draw of a cell hides
// an earlier one, and only the order of the draws decides the image.
func recordCells(commands: *CommandList, target: TargetHandle, cells: CellResources, first, count: u32)
{
    commands.beginPass(target, {0, 0, 0.5, 1})
    cells.bind(commands)
    for draw in first until first + count
    {
        commands.setPushConstants(cells.constants(draw % 16, {cast(f32, draw % 3) * 0.5, cast(f32, draw % 5) * 0.25, cast(f32, draw % 7) / 6, 1}))
        commands.drawIndexed(6)
    }

    commands.endPass()
}

// Reports whether two images hold the same bytes.
func sameImage(a, b: Pixel.Image)->bool
{
    return a.width == b.width and
           a.height == b.height and
           a.pixels.count == b.pixels.count and
           Memory.compare(a.pixels.storage(), b.pixels.storage(), a.pixels.count) == 0
}

// A pass split over several lists of one submission runs as one pass: the clear happens once,
// the multisampled target resolves once, and the draws keep their order, in order and as
// parallel jobs, with nothing for the validation layer to report.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    checkSplitPass(device)
}

// Runs the same suspends and resumes with GPU-assisted validation and a separate device so
// the diagnostic baseline covers only the layer's setup of this device.
#[Swag.TestTag("integration.renderer.vulkan.gpu_assisted")]
#test
{
    let device = expect Prism.openVulkanDevice({validation: true, shaderFallbacks: false, cacheDirectory: testShaderDirectory()})
    defer Prism.VulkanDevice.close(device)
    let startup = device.validationReport()
    Swag.require(startup.layerVersion >= Gpu.Vulkan.makeApiVersion(0, 1, 4, 329), "GPU-assisted validation requires a layer with the split-pass fix")
    Swag.require(startup.received == 2 and startup.messages.count == 2 and startup.waived == 0,
                 "expected two setup warnings with VK_LAYER_GPUAV_ENABLE=1 and VK_LAYER_VALIDATE_CORE=0")
    for ref message in startup.messages
    {
        Swag.require(message.id == "WARNING-Setting-Limit-Adjusted" and message.severity == .VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT)
    }

    Swag.require(startup.messages[0].text.contains("Forcing shaderInt16 to VK_TRUE"))
    Swag.require(startup.messages[1].text.contains("maxUpdateAfterBindDescriptorsInAllPools"))

    checkSplitPass(device)
    device.collectCompletedResources()
    Swag.require(device.validationReport().received == startup.received,
                 "GPU-assisted encoding, submission or readback reported a new Vulkan diagnostic")
}

func checkSplitPass(device: *Prism.VulkanDevice)
{
    let gpu: IDevice = device

    var cells  = CellResources.create(gpu, [-1, -1, -0.5, -1, -0.5, -0.5, -1, -0.5], depthWrite: false)
    let target = expect gpu.createTarget({width: 32, height: 32, samples: 4})
    defer
    {
        gpu.destroyTarget(target)
        cells.release()
    }

    // The whole pass in one list.
    const Draws = 60_u32
    var whole: CommandList
    recordCells(ref whole, target, cells, 0, Draws)
    discard expect submitList(gpu, ref whole)
    let expected = expect Prism.readTarget(gpu, target)

    // The same pass in four parts, translated in order, then in parallel.
    const Parts = 4_u32
    var parts:    [Parts] CommandList
    var pointers: Array!{*const CommandList}
    for part in Parts
    {
        let commands = ref parts[part]
        if part
        {
            commands.declareResumed()
        }

        if part + 1 < Parts
        {
            commands.declareSuspended()
        }

        recordCells(commands, target, cells, part * (Draws / Parts), Draws / Parts)
        pointers.add(commands)
    }

    for inJobs in 2
    {
        Gpu.Diagnostics.setParallelEncodingThreshold(device, inJobs ? 0 : Swag.U64.Max)
        let before = device.stats()
        let rawBefore = device.validationReport()
        discard expect gpu.submit(SubmitDesc{lists: pointers.toSlice()})
        let after = device.stats()
        let rawAfter = device.validationReport()
        Swag.require(after.parallelLists - before.parallelLists == (inJobs ? Parts : 0))
        Swag.require(after.draws - before.draws == Draws)
        Swag.require(after.validationMessages == before.validationMessages)
        let received = rawAfter.received - rawBefore.received
        Swag.require(received == rawAfter.waived - rawBefore.waived)
        Swag.require(received <= 1)
        if rawAfter.layerVersion >= Gpu.Vulkan.makeApiVersion(0, 1, 4, 329)
        {
            Swag.require(received == 0, "the corrected layer must not need the split-pass waiver")
        }

        if received
        {
            let message = ref rawAfter.messages[rawAfter.messages.count - 1]
            Swag.require(message.waived and (message.id == "VUID-VkSubmitInfo2-commandBuffer-06192" or
                                            message.id == "VUID-VkSubmitInfo2KHR-commandBuffer-06192"))
            Swag.require(message.objects.count == 1 and message.objects[0].type == .VK_OBJECT_TYPE_QUEUE)
        }

        Swag.require(sameImage(expect Prism.readTarget(gpu, target), expected))
    }
}

// The device refuses a split pass whose parts do not meet: a suspended list with no resumed list
// after it, a resumed list that starts its submission, and a command that would run between two
// parts.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let target       = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(target)

    func message(gpu: IDevice, lists: [..] const (*const CommandList))->String
    {
        var error: Swag.Error
        discard catch gpu.submit(SubmitDesc{lists: lists}) into error
        return Errors.message(error.value())
    }

    var suspended, resumed: CommandList
    suspended.declareSuspended()
    suspended.beginPass(target, {0, 0, 0, 1})
    suspended.endPass()
    resumed.declareResumed()
    resumed.beginPass(target, {0, 0, 0, 1})
    resumed.endPass()

    let alone: [1] *const CommandList = [ref suspended]
    Swag.require(message(gpu, alone) == "a suspended command list is not followed by a resumed one in its submission")
    let first: [1] *const CommandList = [ref resumed]
    Swag.require(message(gpu, first) == "a resumed command list starts its submission")

    suspended.barrier(Barrier.ofTarget(target, .Color, .ColorTarget, .ColorTarget))
    let between: [2] *const CommandList = [ref suspended, ref resumed]
    Swag.require(message(gpu, between) == "a command runs between the parts of a split pass")
}

// Adds a sun to `scene` and a blended cube above each of its first `count` cubes, so that its
// frames draw shadows, opaque, and transparent surfaces.
func litAndBlended(scene: *Prism.Scene, count: u32)
{
    scene.materials.add(Prism.Material{alphaMode: .Blend, baseColor: {0.1, 0.3, 0.9, 0.5}})
    var mesh: Prism.Mesh
    var primitive = scene.meshes[0].primitives[0]
    primitive.material = 1
    mesh.primitives.add(#move primitive)
    let blended = cast(u32, scene.meshes.count)
    scene.meshes.add(#move mesh)
    for index in count
    {
        let below = scene.nodes[index].translation
        scene.nodes.add(Prism.Node{translation: {below.x, below.y, 1.5}, mesh: blended})
        scene.roots.add(cast(u32, scene.nodes.count - 1))
    }

    scene.lights.add(Prism.Light{kind: .Directional, intensity: 3})
    scene.nodes.add(Prism.Node{light: 0, rotation: Quaternion.fromAxisAngle({1, 0, 0}, -Math.ConstF32.Pi / 4)})
    scene.roots.add(cast(u32, scene.nodes.count - 1))
}

// Returns the device counters and the image of one steady frame of `scene`, recording passes of
// many draws in parts of `drawsPerList` draws, translated as parallel jobs.
func splitFrame(device: *Prism.VulkanDevice, scene: *const Prism.Scene, drawsPerList: u32)->struct {stats: Prism.VulkanDeviceStats, image: Pixel.Image, forward: Prism.PipelineStatistics}
{
    let gpu: Prism.IDevice = device
    Gpu.Diagnostics.setParallelEncodingThreshold(device, 0)
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.profiler().setPipelineStatistics(true)
    renderer.settings.background   = .Environment
    renderer.settings.drawsPerList = drawsPerList
    renderer.settings.balanceLists = false
    expect renderer.upload(scene)
    var world: Prism.RenderWorld
    world.extract(scene)

    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})

    let before = device.stats()
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let after = device.stats()
    var result: #returntype
    result.stats.draws              = after.draws - before.draws
    result.stats.drawnInstances     = after.drawnInstances - before.drawnInstances
    result.stats.parallelLists      = after.parallelLists - before.parallelLists
    result.stats.stateMismatches    = after.stateMismatches - before.stateMismatches
    result.stats.validationMessages = after.validationMessages - before.validationMessages
    result.image                    = expect Prism.readTarget(gpu, target)
    renderer.profiler().collect(gpu)
    for pass in renderer.frameStats().passes where pass.name == "forward"
    {
        result.forward = pass.pipeline
    }

    return result
}

// A frame whose shadow, depth, forward and transparent passes are split into parts of a few
// draws gives the image of the frame that records each pass whole, bit for bit, with the same
// instances drawn (a part boundary may cut an instanced run in two), many more lists translated
// in parallel, no barrier whose state before differs from the device's record, and nothing for
// the validation layer to report.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)

    // Distinct meshes keep every opaque draw single, so the parts cut the same draws.
    var scene = cubeGrid(64, 64)
    litAndBlended(ref scene, 16)
    let whole = splitFrame(device, ref scene, 0)
    let split = splitFrame(device, ref scene, 7)
    Swag.require(whole.stats.drawnInstances > 64 * 3 and split.stats.drawnInstances == whole.stats.drawnInstances)
    Swag.require(split.stats.draws >= whole.stats.draws)
    Swag.require(split.stats.parallelLists >= whole.stats.parallelLists + 3 * (64 / 7 - 1))
    Swag.require(whole.stats.stateMismatches == 0 and split.stats.stateMismatches == 0)
    Swag.require(whole.stats.validationMessages == 0 and split.stats.validationMessages == 0)
    Swag.require(sameImage(split.image, whole.image))
    let gpu: Prism.IDevice = device
    if gpu.features().pipelineStatistics
    {
        Swag.require(whole.forward.measured and split.forward.measured and whole.forward.inputPrimitives > 0)
        Swag.require(split.forward.inputPrimitives == whole.forward.inputPrimitives)
        Swag.require(split.forward.vertexInvocations > 0 and split.forward.fragmentInvocations > 0)
    }
}

// Returns the transient memory, the device counters, the pooled resources and the image of one
// steady frame of `scene`, with the transient resources of a frame aliased by lifetime or not.
func transientFrame(device: *Prism.VulkanDevice, scene: *const Prism.Scene, aliasing: bool, screenSpace: bool = true)->struct {memory: Prism.TransientMemoryStats, stats: Prism.VulkanDeviceStats, allocations: u64, poolCreations: u64, image: Pixel.Image}
{
    let gpu: Prism.IDevice = device
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.background          = .Environment
    renderer.settings.aliasTransients     = aliasing
    renderer.settings.screenSpace.enabled = screenSpace
    expect renderer.upload(scene)
    var world: Prism.RenderWorld
    world.extract(scene)

    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 96, height: 64, samples: 4})
    defer gpu.destroyTarget(target)
    let beforeWarmup = device.stats()
    for _ in 3
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    Swag.require(device.stats().validationMessages == beforeWarmup.validationMessages)

    // Older resources can expire during the measured frame, so check creations directly.
    let before        = device.stats()
    let allocations   = Gpu.Diagnostics.allocationCount(device)
    let poolCreations = renderer.graph.poolCreations
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let after = device.stats()
    var result: #returntype
    result.memory                   = renderer.transientMemoryStats()
    result.stats.stateMismatches    = after.stateMismatches - before.stateMismatches
    result.stats.validationMessages = after.validationMessages - before.validationMessages
    result.allocations              = Gpu.Diagnostics.allocationCount(device) - allocations
    result.poolCreations            = renderer.graph.poolCreations - poolCreations
    result.image                    = expect Prism.readTarget(gpu, target)
    return result
}

// Without a screen-space consumer, the multisampled scene color can live in the graphics
// heap. Both the multisample color and its resolve must be ready for the first pass.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)

    var scene = cubeGrid(4)
    litAndBlended(ref scene, 1)
    let separate = transientFrame(device, ref scene, aliasing: false, screenSpace: false)
    let aliased  = transientFrame(device, ref scene, aliasing: true, screenSpace: false)
    Swag.require(aliased.memory.placed > 0)
    Swag.require(aliased.stats.stateMismatches == 0 and aliased.stats.validationMessages == 0)
    Swag.require(sameImage(aliased.image, separate.image))
}

// Transient resources whose lifetimes within a frame do not overlap share the memory of a heap:
// a lit frame with blended surfaces, multisampling and the screen-space passes takes less
// transient memory than with a resource of its own memory for each description, at least the
// memory alive during its busiest pass, and gives the same image. Placed resources start each
// frame with barriers that leave the device's record of states exact and the validation layer
// silent, and a steady frame creates no resource and allocates no memory.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)

    var scene = cubeGrid(16)
    litAndBlended(ref scene, 4)
    let separate = transientFrame(device, ref scene, false)
    let aliased  = transientFrame(device, ref scene, true)
    Console.printf("transient memory: % resources, % placed, % bytes alone, % bytes at the busiest pass, % bytes unaliased, % bytes aliased, % bytes of heaps\n",
                   aliased.memory.resources,
                   aliased.memory.placed,
                   aliased.memory.resourceBytes,
                   aliased.memory.peakBytes,
                   separate.memory.transientBytes,
                   aliased.memory.transientBytes,
                   aliased.memory.heapBytes)

    Swag.require(separate.memory.placed == 0 and aliased.memory.placed > 1)
    Swag.require(aliased.memory.resources == separate.memory.resources and aliased.memory.resourceBytes == separate.memory.resourceBytes)
    Swag.require(aliased.memory.transientBytes < separate.memory.transientBytes)
    Swag.require(aliased.memory.transientBytes >= aliased.memory.peakBytes and aliased.memory.heapBytes >= aliased.memory.transientBytes)
    Swag.require(separate.stats.stateMismatches == 0 and separate.stats.validationMessages == 0)
    Swag.require(aliased.stats.stateMismatches == 0 and aliased.stats.validationMessages == 0)
    Swag.require(separate.allocations == 0 and separate.poolCreations == 0)
    Swag.require(aliased.allocations == 0 and aliased.poolCreations == 0)

    Swag.require(sameImage(aliased.image, separate.image))
}
