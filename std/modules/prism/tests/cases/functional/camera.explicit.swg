#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A rolled perspective and a straight-down orthographic view keep their authored projection
// on a portrait target. Picking reconstructs the surface with the same unjittered matrix.
#test
{
    const Width  = 80_u32
    const Height = 112_u32
    var rig = expect GoldenRig.open()
    defer rig.close()
    let gpu   = rig.gpu
    let scene = screenCube()
    expect rig.renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(target)
    let handle = rig.renderer.createView()
    defer rig.renderer.destroyView(handle)
    let settings = rig.renderer.settings

    for kind in [CameraKind.Perspective, .Orthographic]
    {
        let flat   = kind == .Orthographic
        let eye    = flat ? Vector3{0, 4, 0} : Vector3{0, 0, 4}
        let front  = flat ? Vector3{0, 0.5, 0} : Vector3{0, 0, 0.5}
        let author = Camera{kind: kind, aspect: 1.5, xMagnify: 3, yMagnify: 1.5, nearPlane: 0.2, farPlane: 60,
                            xShift: 0.42, yShift: -0.3}
        let pose = Matrix4x4.createLookAt(eye, {}, {1, 0, 0})
        let camera = RenderCamera{view: pose, projection: author.projectionMatrix(1)}
        let expected = pose.multiplied(camera.projection)
        let views: [1] RenderView = [{view: handle, target: target, settings: settings, explicitCamera: ref camera}]
        expect rig.renderer.renderViews(ref world, views)
        let frame = ref rig.renderer.cameraFrames[0]
        requireMatrix(frame.outputProjection, expected, 0)
        requireVector(frame.eye, eye)
        Swag.require(frame.planes.classify(world.boxes[0]) != .Outside)
        Swag.require(Math.abs(frame.nearPlane - author.nearPlane) < 1e-5 and Math.abs(frame.farPlane - author.farPlane) < 0.002)

        let center = expected.transformPoint(front)
        let x = cast(u32, (1 + center.x) * Width * 0.5)
        let y = cast(u32, (1 - center.y) * Height * 0.5)
        let image = expect Prism.readTarget(gpu, target)
        let color = image.pixelColor(cast(s32, x), cast(s32, y))
        let opposite = image.pixelColor(cast(s32, x), cast(s32, Height - y - 1))
        Swag.require(color.r > 150 and opposite.r < 20)

        let picking = expect rig.renderer.renderPicking(ref world, camera, target, {})
        let hit = picking.hit(x, y)
        Swag.require(hit.isValid() and world.contains(hit.instance))
        let plane = flat ? hit.position.y : hit.position.z
        Swag.require(Math.abs(plane - 0.5) < 1e-4)
        let projected = expected.transformPoint(hit.position)
        Swag.require(Math.abs((1 + projected.x) * Width * 0.5 - (x + 0.5)) < 0.25 and
                     Math.abs((1 - projected.y) * Height * 0.5 - (y + 0.5)) < 0.25)
    }
}

// Resizing a viewport while keeping the host's lens can make a world-space error
// project farther horizontally than vertically. Streaming must use the larger scale.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var world: RenderWorld
    const Height = 64_u32
    let portrait = expect gpu.createTarget({width: 48, height: Height})
    defer gpu.destroyTarget(portrait)
    let wide = expect gpu.createTarget({width: 192, height: Height})
    defer gpu.destroyTarget(wide)
    let handle = renderer.createView()
    defer renderer.destroyView(handle)

    let levels: [2] GpuMeshLevel = [{error: 0}, {error: 1}]
    let pose = Matrix4x4.createLookAt({0, 0, 4}, {}, Vector3.UnitX)
    for kind in [CameraKind.Perspective, .Orthographic]
    {
        let authored = Camera{kind: kind, aspect: 1.5, xMagnify: 3, yMagnify: 1.5, farPlane: 60,
                              xShift: 0.42, yShift: -0.3}
        let camera = RenderCamera{view: pose, projection: authored.projectionMatrix(1)}
        let expected = pose.multiplied(camera.projection)

        // At depth one, the rolled camera's right and up directions are -Y and +X.
        let center = expected.transformPoint({0, 0, 3})
        let right  = expected.transformPoint({0, -0.25, 3})
        let above  = expected.transformPoint({0.25, 0, 3})
        for target in [portrait, wide]
        {
            let width = (expect gpu.targetDesc(target)).width
            let views = [RenderView{view: handle, target, settings: renderer.settings, explicitCamera: ref camera}]
            expect renderer.renderViews(ref world, views)

            let frame = ref renderer.cameraFrames[0]
            requireMatrix(frame.outputProjection, expected, 0)
            let xPixels = Math.abs(right.x - center.x) * width * 2
            let yPixels = Math.abs(above.y - center.y) * Height * 2
            Swag.require((xPixels > yPixels) == (deref target == wide))
            Swag.require(Math.abs(frame.lodPixels - Math.max(xPixels, yPixels)) < 0.001)
            let level = coarsestWithin(levels, 0, frame.lodPixels, yPixels * 1.25)
            Swag.require(level == (deref target == wide ? 0 : 1))
        }
    }
}

// An infinite camera culls by its sides and near plane, and can render and pick beyond the effects range.
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()
    let scene = screenCube()
    expect rig.renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect rig.gpu.createTarget({width: 80, height: 80})
    defer rig.gpu.destroyTarget(target)
    let handle = rig.renderer.createView()
    defer rig.renderer.destroyView(handle)
    let author = Camera{nearPlane: 0.25, xShift: 0.4, yShift: -0.3}
    let pose = Matrix4x4.createLookAt({0, 0, 18}, {}, Vector3.UnitY)
    let camera = RenderCamera{view: pose, projection: author.projectionMatrix(1), effectsDistance: 8}
    let views: [1] RenderView = [{view: handle, target: target, settings: rig.renderer.settings, explicitCamera: ref camera}]
    expect rig.renderer.renderViews(ref world, views)
    let frame = ref rig.renderer.cameraFrames[0]
    let expected = pose.multiplied(camera.projection)
    requireMatrix(frame.outputProjection, expected, 0)
    Swag.require(frame.farPlane == 8 and frame.view.transformPoint({}).z < -frame.farPlane)
    Swag.require(frame.planes.classify(world.boxes[0]) != .Outside)
    let center = expected.transformPoint({0, 0, 0.5})
    let x = cast(u32, (1 + center.x) * 40)
    let y = cast(u32, (1 - center.y) * 40)
    let image = expect Prism.readTarget(rig.gpu, target)
    Swag.require(image.pixelColor(cast(s32, x), cast(s32, y)).r > 150)

    let picking = expect rig.renderer.renderPicking(ref world, camera, target, {})
    let hit = picking.hit(x, y)
    Swag.require(hit.isValid() and world.contains(hit.instance))
    Swag.require(Math.abs(hit.position.z - 0.5) < 0.001)
    Swag.require(hit.reference.isValid() and world.resolveInstance(hit.reference).isValid())
    let other = world
    Swag.require(not other.resolveInstance(hit.reference).isValid())
    world.extract(ref scene)
    let reused = world.instanceOf(0)
    Swag.require(reused.slot == hit.instance.slot and reused.generation == hit.instance.generation)
    Swag.require(not world.resolveInstance(picking.hit(x, y).reference).isValid())
}

// A finite anisotropic lens must retain its horizontal clipping planes on the CPU.
#test
{
    var projection = Matrix4x4.createPerspective(1, 1, 0.1, 80)
    projection.m[0, 0] = 2.8e38
    projection.m[1, 1] = 1e-37
    projection.m[2, 0] = 2.8e38
    let camera   = RenderCamera{view: Matrix4x4.createIdentity(), projection}
    let settings = RenderSettings{neutralLighting: true}
    var frame    = CameraFrame{outputWidth: 1, outputHeight: 1}
    expect frame.prepare({}, ref settings, {}, false, explicitCamera: ref camera)
    requireMatrix(frame.outputProjection, projection, 0)

    let inside  = WorldBox{center: {0.25, 0, -0.25}}
    let outside = WorldBox{center: {0.5, 0, -0.25}, extent: {0.01, 0.01, 0.01}}
    Swag.require(frame.planes.classify(inside) != .Outside)
    Swag.require(projection.transformPoint(outside.center).x > 1)
    Swag.require(frame.planes.classify(outside) == .Outside, "the narrow horizontal plane must reject this box")
}

// Invalid host projections are rejected before any view in the batch can submit.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var world: RenderWorld
    let first = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(first)
    let second = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(second)
    let projection = Matrix4x4.createPerspective(1, 1, 0.1, 80)
    var host = RenderCamera{view: Matrix4x4.createIdentity(), projection: projection}
    let views: [2] RenderView = [
        {view: renderer.createView(), target: first},
        {view: renderer.createView(), target: second, explicitCamera: ref host}]
    var submissions: [2] ViewSubmission
    let before = device.batches.count
    host.view.m[0, 0] = 2
    requireError(try renderer.renderViews(ref world, views, submissions), Errors.BadParameterError,
                 message: "the host camera for view 2 needs a rigid right-handed view matrix")
    host.view = Matrix4x4.createIdentity()
    host.projection.m[1, 1] = 0
    requireError(try renderer.renderViews(ref world, views, submissions), Errors.BadParameterError,
                 message: "the host camera for view 2 needs a right-handed perspective or orthographic projection")
    host.projection = projection
    host.projection.m[2, 0] = cast #bit (f32, 0x7F80_0000_u32)
    requireError(try renderer.renderViews(ref world, views, submissions), Errors.BadParameterError,
                 message: "the host camera for view 2 needs finite view and projection matrices")
    host.projection = Camera{nearPlane: 0.25}.projectionMatrix(1)
    host.effectsDistance = 0.25
    requireError(try renderer.renderViews(ref world, views, submissions), Errors.BadParameterError,
                 message: "the host camera for view 2 needs a positive near distance and a larger finite far or effects distance")
    Swag.require(device.batches.count == before and submissions[0].status == .Skipped and submissions[1].status == .Skipped)

    host.projection = projection
    expect renderer.renderViews(ref world, views, submissions)
    Swag.require(submissions[0].status == .Submitted and submissions[1].status == .Submitted)
}

// Falloff follows the principal point on both perspective and orthographic outputs.
#test
{
    const Width   = 121_u32
    const Height  = 81_u32
    const CenterX = 80_s32
    const CenterY = 49_s32
    const Ring    = 20_s32
    var rig = expect GoldenRig.open()
    defer rig.close()
    let gpu = rig.gpu
    var scene: Scene
    scene.materials.add({baseColor: {0, 0, 0, 1}, emissive: {0.5, 0.5, 0.5}, visibleEmissionOnly: true})
    var primitive: Primitive
    primitive.positions.add([{-8, -8, 0}, {8, -8, 0}, {8, 8, 0}, {-8, 8, 0}])
    primitive.normals.add([{0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}])
    primitive.indices.add([0, 1, 2, 0, 2, 3])
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)
    scene.nodes.add({mesh: 0})
    scene.roots.add(0)
    expect rig.renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(target)
    let handle = rig.renderer.createView()
    defer rig.renderer.destroyView(handle)
    var settings = rig.renderer.settings
    settings.toneMapper      = .Clamp
    settings.exposure        = {1}
    settings.bloom.intensity = 0
    for kind in [CameraKind.Perspective, .Orthographic]
    {
        let lens = Camera{kind: kind, nearPlane: 0.1, farPlane: 20, xMagnify: 2, yMagnify: 1.5,
                          xShift: 1 - (2 * CenterX + 1) / cast(f32, Width), yShift: (2 * CenterY + 1) / cast(f32, Height) - 1}
        let camera = RenderCamera{view: Matrix4x4.createLookAt({0, 0, 4}, {}, {0, 1, 0}),
                                  projection: lens.projectionMatrix(cast(f32, Width) / Height)}
        var views: [1] RenderView = [{view: handle, target: target, settings: settings, explicitCamera: ref camera}]
        expect rig.renderer.renderViews(ref world, views)
        let unfiltered = (expect Prism.readTarget(gpu, target)).pixelColor(CenterX, CenterY).r
        views[0].settings.vignetteStops = 4
        expect rig.renderer.renderViews(ref world, views)
        let image  = expect Prism.readTarget(gpu, target)
        let center = image.pixelColor(CenterX, CenterY).r
        let left   = image.pixelColor(CenterX - Ring, CenterY).r
        let right  = image.pixelColor(CenterX + Ring, CenterY).r
        let top    = image.pixelColor(CenterX, CenterY - Ring).r
        let bottom = image.pixelColor(CenterX, CenterY + Ring).r
        Swag.check(Math.abs(cast(s32, center) - unfiltered) <= 1 and left + 5 < center,
                   Format.toString("the falloff misses the optical axis: center %, unfiltered %, ring %", center, unfiltered, left))
        Swag.check(Math.abs(cast(s32, left) - right) <= 1 and Math.abs(cast(s32, top) - bottom) <= 1 and
                   Math.abs(cast(s32, left) - top) <= 1, "equal sensor distances give different falloff")
    }
}
