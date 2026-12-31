#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

enum FilmCase
{
    NoEmitter
    RemoteEmitter
    NearbyEmitter
    ExtendedEmitter
    TwoFilmsAndMask
    ShortBlocker
    ExtendedBlocker
}

// A camera ray reaches the metal, and its reflection crosses a separate film.
func reflectedFilm(kind: FilmCase)->Scene
{
    var scene: Scene
    scene.materials.add(Material{baseColor: {0.8, 0.8, 0.8, 0.8}, metallic: 1, roughness: 0.03, alphaMode: .Blend})
    scene.materials.add(Material{baseColor: {0.5, 0.5, 0.5, 0.25}, metallic: 0, roughness: 1, alphaMode: .Blend, doubleSided: true})
    var surfaces: Array!{Primitive}
    var metal = primitiveOf(0)
    addQuad(ref metal, {-1, -1, 0}, {2, 0, 0}, {0, 2, 0})
    surfaces.add(#move metal)
    if kind != .ExtendedEmitter
    {
        var film = primitiveOf(1)
        addQuad(ref film, {0.75, -0.5, 1.5}, {0.75, 0, 0}, {0, 1, 0})
        surfaces.add(#move film)
    }

    if kind != .NoEmitter
    {
        scene.materials.add(lambertian({0, 0, 0}, {1, 0.5, 0.25}, 2))
        var emitter = primitiveOf(2)
        let extended = kind == .ExtendedEmitter or kind == .ExtendedBlocker
        let x = kind == .NearbyEmitter ? 0.95_f32 : (extended ? 2.45_f32 : 30_f32)
        let z = kind == .NearbyEmitter ? 0.8_f32 : (extended ? 2.7_f32 : 30_f32)
        addQuad(ref emitter, {x, -0.5, z}, {-0.8, 0, 0}, {0, 1, 0})
        surfaces.add(#move emitter)
    }

    if kind == .TwoFilmsAndMask
    {
        var film = primitiveOf(1)
        addQuad(ref film, {0.2, -0.5, 0.65}, {0.75, 0, 0}, {0, 1, 0})
        surfaces.add(#move film)
        scene.materials.add(Material{baseColor: {1, 1, 1, 0.25}, alphaMode: .Mask, alphaCutoff: 0.5, doubleSided: true})
        var mask = primitiveOf(3)
        addQuad(ref mask, {0.55, -0.5, 1.15}, {0.75, 0, 0}, {0, 1, 0})
        surfaces.add(#move mask)
    }

    if kind == .ShortBlocker or kind == .ExtendedBlocker
    {
        scene.materials.add(Material{doubleSided: true})
        var blocker = primitiveOf(3)
        let x = kind == .ShortBlocker ? 0.2_f32 : 1.5_f32
        let z = kind == .ShortBlocker ? 0.65_f32 : 2.3_f32
        addQuad(ref blocker, {x, -0.5, z}, {0.75, 0, 0}, {0, 1, 0})
        surfaces.add(#move blocker)
    }

    placeMesh(ref scene, #move surfaces)
    return scene
}

func reflectedLight(sample: Vector4)->u32 => cast #bit (u32, sample.w) & 0xFF_FFFF

// An out-of-reach emitter leaves short visibility unchanged. A reachable
// emitter contributes only when it is visible in the reflected direction.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().rayQuery or not gpu.features().storageTextures
    {
        reportSkippedCase()
        return
    }

    let samples = expect gpu.createTexture({width: 2, height: 1, format: .Rgba32Float, storage: true, mipmaps: false}, [])
    defer gpu.destroyTexture(samples)
    let destination = expect gpu.createStorageTextureDescriptor(samples, 0)
    defer gpu.destroyDescriptor(destination)

    let eye = Vector3{-3, 0, 4}
    let view = Matrix4x4.createLookAt(eye, {}, {0, 1, 0})
    let projection = view.multiplied(Matrix4x4.createPerspective(Math.ConstF32.Pi / 4, 1, 0.05, 100))
    let cases: [7] FilmCase = [.NoEmitter, .RemoteEmitter, .NearbyEmitter, .ExtendedEmitter, .TwoFilmsAndMask, .ShortBlocker, .ExtendedBlocker]
    var values: [7] Vector4
    for kind in cases
    {
        let scene = reflectedFilm(kind)
        var world: RenderWorld
        world.extract(ref scene)
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
        expect renderer.upload(ref scene)
        var rays: RayScene
        defer rays.release(gpu)
        expect rays.upload(gpu, ref scene, ref renderer)
        expect rays.placeForReflectionTest(gpu, ref world)
        var native: RayTracingScene
        defer native.release(gpu)
        expect native.build(gpu, ref rays)
        expect native.prepareFrame(gpu, ref rays)

        rays.frame.inverseViewProjection = columnsOf(projection.inverted())
        rays.frame.viewProjection = columnsOf(projection)
        rays.frame.cameraPosition = [eye.x, eye.y, eye.z, 1]
        rays.frame.counts.x = cast(u32, rays.lightWeights.count)
        expect rays.writeFrame(gpu, native.frameTopAddress())
        Swag.require(rays.frame.hasTop(), "the test needs a hardware ray scene")

        let mode = TransparentVisibilityPass.modeOf(ref rays)
        Swag.require(mode == (kind == .NoEmitter ? .Metallic : .Emissive))
        let pipeline = expect gpu.createComputePipeline(TransparentVisibilityPass.pipelineDesc(mode))
        defer gpu.destroyPipeline(pipeline)

        var commands: CommandList
        commands.barriers([Barrier.ofBuffer(native.positions, .AnyRead, .AccelerationInput),
                           Barrier.ofBuffer(native.indices, .AnyRead, .AccelerationInput)])
        for bottom in native.bottoms where bottom.isValid()
        {
            commands.barrier(Barrier.ofAccelerationStructure(bottom, .AccelerationRead, .AccelerationWrite))
            commands.buildAccelerationStructure(bottom)
            commands.barrier(Barrier.ofAccelerationStructure(bottom, .AccelerationWrite, .AccelerationRead))
        }

        commands.barrier(Barrier.ofBuffer(native.instanceBuffer, .AnyRead, .AccelerationInput))
        commands.barrier(Barrier.ofAccelerationStructure(native.top, .AccelerationRead, .AccelerationWrite))
        commands.buildAccelerationStructure(native.top, native.placed)
        commands.barrier(Barrier.ofAccelerationStructure(native.top, .AccelerationWrite, .AccelerationRead))
        commands.barrier(Barrier.ofTexture(samples, .ShaderRead, .ShaderWrite))
        commands.setPipeline(pipeline)
        commands.setPushConstants(Shading.TransparentVisibilityPush{scene: rays.tables(),
                                                                    destination: destination.index,
                                                                    reach: 2.3, high: 0x0001_0001, size: [1, 1]})
        commands.dispatch(1)
        commands.barrier(Barrier.ofTexture(samples, .ShaderWrite, .ShaderRead))
        discard expect submitList(gpu, ref commands)
        let value = texelAt(expect readTexture(gpu, {samples}), 0, 0)
        values[cast(u32, kind)] = value
        Console.printf("reflected film, %: visibility %, light %\n", kind, -1 - value.x, reflectedLight(value))
    }

    Swag.require(values[0].x == -1.75)
    Swag.require(values[1].x == values[0].x, "a distant emitter changed near visibility")
    Swag.require(values[4].x == -1.5625, "a clear mask changed the two-film visibility")
    Swag.require(values[5].x == -1, "an opaque near blocker must close visibility")
    Swag.require(values[6].x == values[0].x, "a block beyond reach changed near visibility")
    for emitter in [2_u32, 3_u32]
    {
        Swag.require(reflectedLight(values[emitter]) != 0, "the reachable emitter contributed no reflection")
        Swag.require(values[emitter].x == -1, "the emitter should replace the open reflection")
    }
    for dark in [0_u32, 1_u32, 4_u32, 5_u32, 6_u32]
    {
        Swag.require(reflectedLight(values[dark]) == 0, "an unreachable emitter contributed reflection")
    }
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

private impl RayScene
{
    mtd placeForReflectionTest(device: IDevice, world: *const RenderWorld) fail
    {
        try .preparePlacements(device, world)
    }
}
