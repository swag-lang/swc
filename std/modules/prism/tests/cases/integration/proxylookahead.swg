#global private

using Core, Core.Math, Gpu.Vulkan

func queueProxyBuild(gpu: IDevice, scene: *RayTracingScene, primitive: u32, sequence: u64)->AccelerationStructureHandle
{
    let positions: [9] f32 = [0, 0, 0, 1, 0, 0, 0, 1, 0]
    let indices: [3] u32 = [0, 1, 2]
    let positionBytes = Swag.makeSlice(cast([*] const u8, ref positions), #sizeof(positions))
    let indexBytes    = Swag.makeSlice(cast([*] const u8, ref indices), #sizeof(indices))
    let vertices = expect gpu.createBuffer({size: positionBytes.count, usage: .AccelerationInput}, positionBytes)
    let triangles = expect gpu.createBuffer({size: indexBytes.count, usage: .AccelerationInput}, indexBytes)
    let geometry: [1] AccelerationGeometry = [{vertexBuffer: vertices, vertexCount: 3, indexBuffer: triangles, indexCount: 3}]
    let handle = expect gpu.createAccelerationStructure({level: .Bottom, geometries: geometry})
    scene.proxyInputs[primitive] = {positions: vertices, indices: triangles, pending: handle, uploadSequence: sequence}
    scene.proxyBuilds.add({primitive: primitive, bottom: handle, positions: vertices, indices: triangles, triangles: 1})
    return handle
}

func awaitProxyBuilds(gpu: IDevice, scene: *RayTracingScene)
{
    Threading.waitUntil("the Vulkan proxy batch publishes", func|gpu, scene|()->bool
    {
        expect scene.publishBuiltProxies(gpu)
        return scene.proxyRecording == null
    })
}

// A ready native batch publishes while its predecessor's upload is pending.
// Replacing a primitive during recording publishes only its newest bottom level.
#[Swag.TestTag("integration.renderer.vulkan.proxylookahead")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().rayQuery
    {
        reportSkippedCase()
        return
    }

    var scene: RayTracingScene
    defer scene.release(gpu)
    scene.bottoms.resize(3)
    scene.proxyInputs.resize(3)
    scene.proxyPace = {structureNs: 100, triangleNs: 1}
    let first   = queueProxyBuild(gpu, ref scene, 0, Swag.U64.Max)
    discard queueProxyBuild(gpu, ref scene, 1, 0)
    let third   = queueProxyBuild(gpu, ref scene, 2, 0)
    let budget  = StreamingFrameBudget{gpuNs: 1_000_000}

    expect scene.submitProxyBuilds(gpu, budget, null)
    Swag.require(scene.proxyBuilding.count == 2 and scene.proxyRecording != null)
    scene.withdraw(gpu, 1)
    let replacement = queueProxyBuild(gpu, ref scene, 1, 0)
    awaitProxyBuilds(gpu, ref scene)
    Swag.require(not scene.bottoms[0].isValid() and not scene.bottoms[1].isValid() and scene.bottoms[2] == third)
    Swag.require(scene.proxyInputs[1].pending == replacement)

    // The replacement can use the next batch without waiting for the older upload.
    expect scene.submitProxyBuilds(gpu, budget, null)
    Swag.require(scene.proxyBuilding.count == 1 and scene.proxyBuilding[0].bottom == replacement)
    awaitProxyBuilds(gpu, ref scene)
    Swag.require(scene.bottoms[1] == replacement and scene.proxyBuilds.count == 1)

    scene.proxyInputs[0].uploadSequence = 0
    expect scene.submitProxyBuilds(gpu, budget, null)
    awaitProxyBuilds(gpu, ref scene)
    Swag.require(scene.bottoms[0] == first and scene.proxyBuilds.isEmpty())
    Swag.require(device.stats().validationMessages == 0)
}

var g_ProxyCreatePool: maybe PFN_vkCreateCommandPool
var g_ProxyPoolFailures: u32

#[Swag.CallingConvention(.C)]
func refuseProxyPool(device: VkDevice, info: maybe *const VkCommandPoolCreateInfo,
                     allocator: maybe *const VkAllocationCallbacks, pool: maybe *VkCommandPool)->VkResult
{
    if g_ProxyPoolFailures
    {
        g_ProxyPoolFailures -= 1
        return .VK_ERROR_OUT_OF_HOST_MEMORY
    }

    return (unwrap g_ProxyCreatePool)(device, info, allocator, pool)
}

// A transient native recording refusal preserves resident inputs while canceled builds retire.
// Two refusals of the same resident build exhaust its retry and report the native failure.
#[Swag.TestTag("integration.renderer.vulkan.proxylookahead")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().rayQuery
    {
        reportSkippedCase()
        return
    }

    var scene: RayTracingScene
    defer scene.release(gpu)
    scene.bottoms.resize(3)
    scene.proxyInputs.resize(3)
    scene.proxyPace = {structureNs: 100, triangleNs: 1}
    let retained = queueProxyBuild(gpu, ref scene, 0, 0)
    let withdrawn = queueProxyBuild(gpu, ref scene, 1, 0)
    let budget = StreamingFrameBudget{gpuNs: 1_000_000}

    g_ProxyPoolFailures = 1
    g_ProxyCreatePool = Gpu.Diagnostics.exchangeCommandPoolEntry(device, ref refuseProxyPool)
    defer discard Gpu.Diagnostics.exchangeCommandPoolEntry(device, unwrap g_ProxyCreatePool)

    expect scene.submitProxyBuilds(gpu, budget, null)
    Swag.require(scene.proxyBuilding.count == 2 and scene.proxyBuilds.isEmpty())
    scene.withdraw(gpu, 1)
    awaitProxyBuilds(gpu, ref scene)
    Swag.require(g_ProxyPoolFailures == 0)
    Swag.require(scene.proxyBuilds.count == 1 and scene.proxyBuilds[0].bottom == retained)
    Swag.require(scene.proxyInputs[0].pending == retained and not scene.bottoms[0].isValid())
    Swag.require(not scene.proxyInputs[1].positions.isValid() and gpu.accelerationStructureAddress(withdrawn) == 0)

    expect scene.submitProxyBuilds(gpu, budget, null)
    awaitProxyBuilds(gpu, ref scene)
    Swag.require(scene.bottoms[0] == retained and scene.proxyBuilds.isEmpty())

    let exhausted = queueProxyBuild(gpu, ref scene, 2, 0)
    g_ProxyPoolFailures = 2
    expect scene.submitProxyBuilds(gpu, budget, null)
    awaitProxyBuilds(gpu, ref scene)
    Swag.require(scene.proxyBuilds.count == 1 and scene.proxyBuilds[0].bottom == exhausted)

    expect scene.submitProxyBuilds(gpu, budget, null)
    var failure: Swag.Error
    Threading.waitUntil("the exhausted Vulkan proxy retry reports its error", func|gpu, ref scene, ref failure|()->bool
    {
        discard catch scene.publishBuiltProxies(gpu) into failure
        return scene.proxyRecording == null
    })
    let native = expect cast(*const ResultError, unwrap failure.value())
    Swag.require(native.result == .VK_ERROR_OUT_OF_HOST_MEMORY and g_ProxyPoolFailures == 0)
    Swag.require(scene.bottoms[0] == retained and scene.proxyBuilds.isEmpty())
    Swag.require(not scene.proxyInputs[2].positions.isValid() and gpu.accelerationStructureAddress(exhausted) == 0)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

private impl RayScene
{
    mtd publishTestPlacements(device: IDevice, world: *const RenderWorld) fail
    {
        try .preparePlacements(device, world)
    }
}

// While the native build of a proxy waits for its inputs, the frame keeps its top: the other blockers stay, and the
// proxy joins them once its build lands.
#[Swag.TestTag("integration.renderer.vulkan.proxyhandoff")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().rayQuery or not gpu.features().storageTextures or not RayScene.isSupported(gpu)
    {
        reportSkippedCase()
        return
    }

    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeSpheresDocument(ref files, 2, 1)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory.toString()}})
    renderer.settings.tracedReflections.enabled = true
    expect renderer.upload(ref scene)
    let traced = ref renderer.rayScene
    let native = ref renderer.rayStructures
    Swag.require(native.isBuilt() and traced.stats().proxies == 0)

    let stage = #run stageOver("compareProxyHits", [SwagCommon, SwagScreenSpace, RayScene.SwagRays], """
        struct HitPush
        {
            scene:  TraceScene
            tables: U32x4
            params: U32x4
        }

        #[Swag.Shader.Compute(2)]
        func compareProxyHits(push: HitPush)
        {
            let lane = Swag.Shader.localInvocationId().x
            let origin:    F32x3 = [cast(f32, lane) * 10 + 0.25, 0.25, 2]
            let direction: F32x3 = [0, 0, -1]
            var frame = Tracer!{TraceMode.Top}{scene: push.scene}
            var software = Tracer!{TraceMode.None}{scene: push.scene}
            let actual   = frame.closest(origin, direction, 4)
            let expected = software.closest(origin, direction, 4)
            Swag.Shader.store(imageAt!{.Rgba32F}(push.tables.x), [cast(s32, lane), 0],
                              [actual.distance, expected.distance, 0, 1])
        }
        """)
    let pipeline = expect gpu.createComputePipeline({shaders: {compute: RayVertexStorage.stageOf(stage, gpu.features().maxStorageBufferBytes).toString(), name: "test.proxyHandoff"},
                                                     pushConstantBytes: cast(u32, #sizeof(TestTracePush))})
    defer gpu.destroyPipeline(pipeline)
    let output = expect gpu.createTexture({width: 2, height: 1, format: .Rgba32Float, storage: true}, [])
    defer gpu.destroyTexture(output)
    let storage = expect gpu.createStorageTextureDescriptor(output, 0)
    defer gpu.destroyDescriptor(storage)

    var graph: RenderGraph
    defer graph.release(gpu)
    var recorders: Array!{IRenderPass}
    var probe = {output: output, storage: storage, pipeline: pipeline}
    let check = func|gpu, traced, native, ref world, ref graph, ref recorders, ref probe|(built: bool, second: f32)
    {
        expect traced.publishTestPlacements(gpu, ref world)
        expect native.prepareFrame(gpu, traced)
        let address = native.frameTopAddress()
        expect traced.writeFrame(gpu, address)
        graph.begin()
        recorders.clear()
        discard native.declare(ref graph, ref recorders)
        expect graph.execute(gpu, recorders.toSlice())
        for ticket in graph.submissions()
        {
            expect gpu.wait(ticket)
        }

        native.submitted()
        let constants = TestTracePush{scene: traced.tables(), tables: [probe.storage.index, 0, 0, 0]}
        var commands: CommandList
        commands.barrier(Barrier.ofTexture(probe.output, .ShaderRead, .ShaderWrite))
        commands.setPipeline(probe.pipeline)
        commands.setPushConstants(constants)
        commands.dispatch(1)
        commands.barrier(Barrier.ofTexture(probe.output, .ShaderWrite, .ShaderRead))
        discard expect submitList(gpu, ref commands)
        let image = expect Prism.readTexture(gpu, {probe.output})
        let first = texelAt(image, 0, 0)
        let other = texelAt(image, 1, 0)
        Console.printf("proxy handoff: top %, first %/% second %/%\n", address != 0, first.x, first.y, other.x, other.y)
        Swag.require(Math.abs(first.x - 2) < 0.001 and Math.abs(first.y - 2) < 0.001)
        Swag.require(Math.abs(other.y - second) < 0.001, "the software ray does not show the expected blocker")
        Swag.require(Math.abs(other.x - (built ? other.y : 4)) < 0.001, "the top must miss the proxy until its build lands, and hit it then")
        Swag.require(address != 0, "a proxy under construction must not take the scene off the device")
    }

    let stageProxy = func|gpu, traced, native|(primitive: u32, z: f32)
    {
        let vertices: [3] Vertex = [{position: {0, 0, z}, normal: {0, 0, 1}},
                                     {position: {1, 0, z}, normal: {0, 0, 1}},
                                     {position: {0, 1, z}, normal: {0, 0, 1}}]
        let indices: [3] u32 = [0, 1, 2]
        traced.stage(primitive, {vertices: vertices, indices: indices}, 0)
        traced.awaitStaged()
        Swag.require(expect traced.update(gpu))
        expect native.publishProxies(gpu, traced)
        Swag.require(native.proxyBuilds.count == 1 and not native.bottoms[primitive].isValid())
    }

    var budget = StreamingFrameBudget{gpuNs: 1_000_000}
    let build  = func|gpu, device, native, ref budget|(primitive: u32)
    {
        device.drainStreamTransfers()
        expect device.checkStreamTransfers()
        Swag.require(device.streamDone(native.proxyInputs[primitive].uploadSequence))
        expect native.submitProxyBuilds(gpu, budget, null)
        awaitProxyBuilds(gpu, native)
        Swag.require(native.bottoms[primitive].isValid())
    }

    stageProxy(0, 0)
    build(0)
    check(true, 4)

    // Block admission through the same transfer gate used by an unfinished upload.
    // Test a new proxy and then a replacement of it while primitive 0 keeps its BLAS.
    for replacement in 2
    {
        let z = cast(f32, replacement) * 0.5
        stageProxy(1, z)
        let upload = native.proxyInputs[1].uploadSequence
        native.proxyInputs[1].uploadSequence = Swag.U64.Max
        expect native.submitProxyBuilds(gpu, budget, null)
        Swag.require(native.proxyBuilds.count == 1 and not native.proxyRecording)
        check(false, 2 - z)
        native.proxyInputs[1].uploadSequence = upload
        build(1)
        check(true, 2 - z)
    }

    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}
