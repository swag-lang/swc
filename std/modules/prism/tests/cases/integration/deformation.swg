#global private

using Core, Core.Math, Gpu.Vulkan

// A full storage descriptor can cover every draw row at the 128 MiB boundary.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    const Limit = 128_u64 * 1024 * 1024
    let previousLimit = gpu.features().maxStorageBufferBytes
    if previousLimit < Limit
    {
        reportSkippedCase()
        return
    }

    Gpu.Diagnostics.setStorageBufferLimit(device, Limit)
    defer Gpu.Diagnostics.setStorageBufferLimit(device, previousLimit)
    const Rows = Limit / #sizeof(Shading.DrawConstants)
    const Required = Rows * (#sizeof(Shading.DrawConstants) / #sizeof(Vector4))
    const TooLarge = Required + (#sizeof(Shading.DrawConstants) / #sizeof(Vector4))
    var table: ElementArray
    defer table.release(gpu)
    expect table.replace(gpu, Required + 256, [], minimumCapacity: Required)
    Swag.require(table.count == Limit / #sizeof(Vector4))

    let first = [Vector4{1, 2, 3, 4}]
    let last = [Vector4{5, 6, 7, 8}]
    expect table.writeAt(gpu, 0, first)
    expect table.writeAt(gpu, Required - 1, last)
    let lower = readFloats(gpu, table.buffer, 0, 4)
    let upper = readFloats(gpu, table.buffer, (Required - 1) * #sizeof(Vector4), 4)
    Swag.require(lower[0] == 1 and lower[3] == 4 and upper[0] == 5 and upper[3] == 8)

    let retained = table.buffer
    let descriptor = table.descriptor
    requireError(try table.replace(gpu, TooLarge + 256, [], minimumCapacity: TooLarge), Errors.OverflowError)
    Swag.require(table.buffer == retained and table.descriptor == descriptor)
    Swag.require(device.stats().stateMismatches == 0)
    Swag.require(device.stats().validationMessages == 0)
}

// A growing Vulkan array copies its retained prefix even when its headroom is trimmed.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let previousLimit = gpu.features().maxStorageBufferBytes
    Gpu.Diagnostics.setStorageBufferLimit(device, 5 * #sizeof(Vector4))
    defer Gpu.Diagnostics.setStorageBufferLimit(device, previousLimit)

    var buffer: ElementArray
    defer buffer.release(gpu)
    let first = [Vector4{1, 2, 3, 4}, Vector4{5, 6, 7, 8}, Vector4{9, 10, 11, 12}]
    expect buffer.write(gpu, first)
    let expanded = [Vector4{}, Vector4{}, Vector4{}, Vector4{13, 14, 15, 16}, Vector4{17, 18, 19, 20}]
    expect buffer.writeGrowing(gpu, expanded, first.count)
    Swag.require(buffer.count == expanded.count)
    let contents = readFloats(gpu, buffer.buffer, 0, expanded.count * 4)
    for index in contents.count
    {
        Swag.require(contents[index] == cast(f32, index + 1))
    }

    Swag.require(device.stats().stateMismatches == 0)
    Swag.require(device.stats().validationMessages == 0)
}

// The offset every variant of the test cube ends up at.
const CubeOffset = Vector3{1.5, 0.5, 0}

// Builds a unit cube with one red material, placed by node 0 at the origin.
func offsetCube()->Prism.Scene
{
    var result:    #returntype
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
    result.materials.add(Prism.Material{baseColor: {0.8, 0.05, 0.05, 1}, metallic: 0, roughness: 0.5})
    result.nodes.add(Prism.Node{mesh: 0})
    result.roots.add(0)
    return result
}

// Renders `scene` from a fixed camera looking at the offset cube.
func renderFixed(gpu: Prism.IDevice, scene: *const Prism.Scene)->Pixel.Image fail
{
    var renderer = try Prism.Renderer.create(gpu, {quality: .Reference})
    try renderer.upload(scene)
    var world: Prism.RenderWorld
    world.extract(scene)

    var camera: Prism.OrbitCamera
    camera.target      = CubeOffset
    camera.distance    = 5
    camera.sceneRadius = 2
    camera.orbit(Angle.fromDegrees(25), Angle.fromDegrees(-15))

    let target = try gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    try renderer.render(ref world, camera, target, {0, 0, 0, 1})
    return try Prism.readTarget(gpu, target)
}

// Returns the largest channel difference between two images of the same size, and the number
// of pixels that are not black in `a`.
func compare(a, b: Pixel.Image)->struct {difference: s32, covered: u32}
{
    var result: #returntype
    for y in a.height
    {
        for x in a.width
        {
            let first  = a.pixelColor(x, y)
            let second = b.pixelColor(x, y)
            result.difference = Math.max(result.difference, Math.abs(cast(s32, first.r) - second.r))
            result.difference = Math.max(result.difference, Math.abs(cast(s32, first.g) - second.g))
            result.difference = Math.max(result.difference, Math.abs(cast(s32, first.b) - second.b))
            if first.r > 20
            {
                result.covered += 1
            }
        }
    }

    return result
}

// A cube moved by its only joint, and one moved by its only morph target, render like the same
// cube moved by its node: the deformed pipeline matches the plain one.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device

    var moved = offsetCube()
    moved.nodes[0].translation = CubeOffset
    let reference = expect renderFixed(gpu, ref moved)

    // Skinned: every vertex follows joint node 1, which carries the offset.
    var skinned = offsetCube()
    var influences: Prism.SkinInfluences
    for _ in skinned.meshes[0].primitives[0].positions.count
    {
        let joints: [4] u16 = [0, 0, 0, 0]
        influences.joints.add(joints)
        influences.weights.add({1, 0, 0, 0})
    }

    skinned.meshes[0].primitives[0].influences.add(#move influences)
    skinned.nodes.add(Prism.Node{translation: CubeOffset})
    skinned.roots.add(1)
    skinned.nodes[0].skin = 0
    var skin: Prism.Skin
    skin.joints.add(1)
    skin.inverseBindMatrices.add(Matrix4x4.createIdentity())
    skinned.skins.add(#move skin)

    // The node placing a skinned mesh does not move it.
    skinned.nodes[0].translation = {-3, 0, 0}
    let bySkin = expect renderFixed(gpu, ref skinned)

    // Morphed: one target offsets every vertex, at full weight by default.
    var morphed = offsetCube()
    var target: Prism.MorphTarget
    for _ in morphed.meshes[0].primitives[0].positions.count
    {
        target.positions.add(CubeOffset)
    }

    morphed.meshes[0].primitives[0].targets.add(#move target)
    morphed.meshes[0].weights.add(1)
    let byMorph = expect renderFixed(gpu, ref morphed)

    let skinResult = compare(reference, bySkin)
    Swag.require(skinResult.covered > 200)
    Swag.require(skinResult.difference <= 2)

    let morphResult = compare(reference, byMorph)
    Swag.require(morphResult.difference <= 2)

    // At zero weight the morphed cube stays at the origin, so the images differ.
    morphed.meshes[0].weights[0] = 0
    let atRest = expect renderFixed(gpu, ref morphed)
    Swag.require(compare(reference, atRest).difference > 40)
}

// A cube whose vertices each take eight equal influences, four joints at the origin in
// `JOINTS_0` and four at twice the offset in `JOINTS_1`, renders where the mean of the eight
// puts it, like the same cube moved by its node: every set counts, not the first four joints.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device

    let skinned = expect Prism.Scene.load(testFixturePath("skin-eight-influences.gltf"))
    Swag.require(skinned.meshes[0].primitives[0].influences.count == 2)
    let bySkin = expect renderFixed(gpu, ref skinned)

    var moved = expect Prism.Scene.load(testFixturePath("skin-eight-influences.gltf"))
    moved.nodes[0].skin = Prism.NoSkin
    moved.meshes[0].primitives[0].influences.clear()
    moved.nodes[0].translation = CubeOffset
    let reference = expect renderFixed(gpu, ref moved)

    let result = compare(reference, bySkin)
    Swag.require(result.covered > 200)
    Swag.require(result.difference <= 2)
}

// A generated skinned scene renders differently at two times of its clip, and every frame of it
// keeps pixels covered: culling never drops it.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device

    let scene    = expect Prism.Scene.load(testFixturePath("skin-eight-influences-animated.gltf"))
    let rig      = Prism.AnimationRig.create(ref scene)
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    expect renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    var instance = Prism.AnimationInstance.create(ref rig)
    instance.bind(ref world)
    instance.players.add(Prism.AnimationPlayer{clip: 0})

    var camera: Prism.OrbitCamera

    // The animation poses the joints around the offset cube. The source mesh bounds are at the origin.
    camera.target      = CubeOffset
    camera.distance    = 5
    camera.sceneRadius = 2
    camera.yaw         = Angle.fromDegrees(90)
    camera.pitch       = Angle.fromDegrees(10)

    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)

    var images: [2] Pixel.Image
    for frame in 2
    {
        instance.players[0].time = cast(f32, frame) * 0.4
        instance.evaluate(ref world)
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        images[frame] = expect Prism.readTarget(gpu, target)
    }

    let result = compare(images[0], images[1])
    Swag.require(result.covered > 100)
    Swag.require(compare(images[1], images[0]).covered > 100)
    Swag.require(result.difference > 40)
}

// Returns the joint matrices of every skinned instance of `world` whose joints hold poses, in the
// layout of the frame array, as `Shading.productColumn` completes them on the CPU, and the bound of
// the rounding of each element.
//
// A float sum of n products differs from the exact one by at most n ulps of the sum of their
// magnitudes, about n * 2^-24 of it; the GPU may also fuse a product into an addition. Two
// computations of the same four terms thus differ by at most 8 * 2^-24 of the sum of their
// magnitudes, which `bounds` holds per component.
func expectedPalettes(renderer: *const Prism.Renderer, world: *const Prism.RenderWorld, bounds: *Array!{Vector4})->Array!{Vector4}
{
    var result: #returntype
    let data    = world.deformationData()
    let binds   = renderer.deformation.bindColumns.toSlice()
    let epsilon = 8 / 16777216.0_f32
    for record in renderer.deformation.palettes
    {
        for joint in record.count
        {
            let element = cast(u64, record.joints + joint * 3)
            let bind    = cast(u64, record.inverseBind + joint * 3)
            let inverse: [3] Vector4               = [binds[bind], binds[bind + 1], binds[bind + 2]]
            let first:   [3] Prism.Shading.F32x4 = [Prism.vectorOf(inverse[0]), Prism.vectorOf(inverse[1]), Prism.vectorOf(inverse[2])]
            for column in 3_u64
            {
                let p = data[element + column]
                result.add(Prism.vector4Of(Prism.Shading.productColumn(first, Prism.vectorOf(p))))
                bounds.add((inverse[0].absolute() * Math.abs(p.x) + inverse[1].absolute() * Math.abs(p.y) + inverse[2].absolute() * Math.abs(p.z) + Vector4{0, 0, 0, Math.abs(p.w)}) * epsilon)
            }
        }
    }

    return result
}

// The palette pass completes the joint poses of animated instances on the GPU as the CPU
// reference does, within the rounding of their four-term sums, and leaves the joint matrices of
// an instance at rest as the render world holds them.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    Swag.require(gpu.features().compute)

    let scene    = expect Prism.Scene.load(testFixturePath("skin-eight-influences-animated.gltf"))
    let rig      = Prism.AnimationRig.create(ref scene)
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    expect renderer.upload(ref scene)
    Swag.require(renderer.deformation.palettePipeline.isValid())

    var world: Prism.RenderWorld
    world.extract(ref scene)
    var instances: [3] Prism.AnimationInstance
    for ref instance, index in instances
    {
        deref instance = Prism.AnimationInstance.create(ref rig)
        instance.root  = Matrix4x4.createTranslation({cast(f32, index) * 120 - 120, 0, 0})
        instance.players.add(Prism.AnimationPlayer{clip: 0, time: 0.3 + cast(f32, index) * 0.25})
        instance.attach(ref world)
    }

    var camera: Prism.OrbitCamera
    camera.fit(world.bounds())
    let target = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(target)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(renderer.deformation.palettes.count == 3)

    // Read back the frame array the passes drew with.
    let frame    = renderer.deformation.frameArray().elements
    let size     = renderer.deformation.frameArray().count * #sizeof(Vector4)
    let readback = expect gpu.createBuffer(Prism.BufferDesc{size: size, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)
    var commands: Prism.CommandList
    commands.barrier(Prism.Barrier.ofBuffer(frame.buffer, .AnyRead, .CopySource))
    commands.copyBuffer(frame.buffer, 0, readback, 0, size)
    commands.barrier(Prism.Barrier.ofBuffer(frame.buffer, .CopySource, .AnyRead))
    let lists: [1] *const Prism.CommandList = [ref commands]
    let ticket = expect gpu.submit(Prism.SubmitDesc{queue: .Graphics, lists: lists})
    expect gpu.wait(ticket)
    expect gpu.invalidateBuffer(readback, 0, size)
    let bytes    = expect gpu.mapBuffer(readback)
    let elements = cast([*] const Vector4, cast([*] const void, bytes.buffer))

    var bounds: Array!{Vector4}
    let expected = expectedPalettes(ref renderer, ref world, ref bounds)
    var position = 0_u64
    var largest  = 0_f32
    for record in renderer.deformation.palettes
    {
        for element in record.count * 3
        {
            let gpuValue = elements[record.joints + element]
            let cpuValue = expected[position]
            let bound    = bounds[position]
            let error    = (gpuValue - cpuValue).absolute()
            Swag.require(error.x <= bound.x and error.y <= bound.y and error.z <= bound.z and error.w <= bound.w,
                         "the palette pass differs from the CPU reference beyond rounding")
            largest  = Math.max(largest, Math.max(Math.max(error.x, error.y), Math.max(error.z, error.w)))
            position += 1
        }
    }

    Swag.require(position == 3 * 8 * 3)
    Console.printf("joint palettes: largest difference from the CPU reference %\n", largest)

    // The instance at rest holds joint matrices, which the pass leaves alone.
    var restNode = Swag.U32.Max
    for node, index in scene.nodes where node.mesh != Prism.NoMesh
    {
        restNode = cast(u32, index)
    }

    let handle = world.instanceOf(restNode)
    Swag.require(world.jointSkin(handle) == Prism.NoSkin)
    let range = world.deformationOf(handle.slot)
    for element in world.jointCount(handle) * 3
    {
        Swag.require(elements[range.joints + element] == world.deformationData()[range.joints + element])
    }
}

// A picking frame and a picked pixel both see an animated instance where the palette pass puts it:
// the frame's graph and the single-pixel submission both complete its joint poses first.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device

    let scene    = expect Prism.Scene.load(testFixturePath("skin-eight-influences-animated.gltf"))
    let rig      = Prism.AnimationRig.create(ref scene)
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.neutralLighting = true
    renderer.settings.shadows.enabled = false
    expect renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    var instance = Prism.AnimationInstance.create(ref rig)
    instance.bind(ref world)
    instance.players.add(Prism.AnimationPlayer{clip: 0, time: 0.4})
    instance.evaluate(ref world)

    var meshNode = Swag.U32.Max
    for node, index in scene.nodes where node.mesh != Prism.NoMesh
    {
        meshNode = cast(u32, index)
    }

    let handle = world.instanceOf(meshNode)
    Swag.require(world.jointSkin(handle) == 0)

    var camera: Prism.OrbitCamera
    camera.yaw = Angle.fromDegrees(90)
    camera.fit(world.bounds())
    let target = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(target)
    let frame = expect renderer.renderPicking(ref world, camera, target, {})
    Swag.require(renderer.deformation.palettes.count == 1)

    // The picks upload their poses too, but the next frame measures its motion from this one.
    let drawn = renderer.deformation.captured()
    var hits  = 0_u32
    for y in 32
    {
        for x in 32
        {
            let sample = frame.hit(x, y)
            if not sample.isValid()
            {
                continue
            }

            Swag.require(sample.instance == handle)
            if hits % 16 == 0
            {
                let pixel = expect renderer.pickPixel(ref world, camera, 32, 32, x, y)
                Swag.require(pixel.instance == handle and (pixel.position - sample.position).length() < 0.01 * camera.distance)
            }

            hits += 1
        }
    }

    Swag.require(hits > 20)
    let kept = renderer.deformation.captured()
    Swag.require(kept.frame == drawn.frame and kept.previous == drawn.previous, "a pick replaced the poses of the last frame")
}

// The second camera of a batch draws the joints that the first one completed, so the same view
// drawn twice gives the same picture, as posed as one drawn alone.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let scene    = expect Prism.Scene.load(testFixturePath("skin-eight-influences-animated.gltf"))
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    expect renderer.upload(ref scene)
    let rig = Prism.AnimationRig.create(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    var instance = Prism.AnimationInstance.create(ref rig)
    instance.players.add(Prism.AnimationPlayer{clip: 0, time: 0.5})
    instance.attach(ref world)

    var camera: Prism.OrbitCamera
    camera.yaw = Angle.fromDegrees(90)
    camera.fit(world.bounds())
    let first  = expect gpu.createTarget({width: 64, height: 64})
    let second = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(first)
    defer gpu.destroyTarget(second)
    let views: [2] Prism.RenderView = [
        {view: renderer.createView(), camera: camera, target: first,  settings: renderer.settings, background: {0, 0, 0, 1}},
        {view: renderer.createView(), camera: camera, target: second, settings: renderer.settings, background: {0, 0, 0, 1}}]
    for _ in 3
    {
        expect renderer.renderViews(ref world, views)
        Swag.require(renderer.deformation.palettes.count != 0)
        let shared = compare(expect Prism.readTarget(gpu, first), expect Prism.readTarget(gpu, second))
        Swag.require(shared.covered > 100 and shared.difference == 0, "the second view draws other joints")
    }

    let batched = expect Prism.readTarget(gpu, second)
    expect renderer.render(ref world, camera, first, {0, 0, 0, 1})
    let alone = compare(batched, expect Prism.readTarget(gpu, first))
    Swag.require(alone.covered > 100 and alone.difference <= 2, "a shared pose differs from an uploaded one")
}
