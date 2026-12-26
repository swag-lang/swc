#global private

using Core, Core.Math, Core.Errors

// Reopen an asymmetric cutout and stream its front view from either texture layout.
func verifyImpostor(atlas: bool)
{
    var source = texturedSquare({})
    source.materials[0].alphaMode = .Mask
    var bytes: [64] u8
    for pixel in 8
    {
        bytes[pixel * 4]     = 236
        bytes[pixel * 4 + 1] = 84
        bytes[pixel * 4 + 2] = 18
        bytes[pixel * 4 + 3] = 255
    }

    source.images.add(Pixel.Image.create(4, 4, .RGBA8, bytes))

    let backend = expect openCpuTestDevice()
    defer closeCpuTestDevice(backend)
    let device: IDevice = backend
    var files = documentFiles()
    let path  = files.write("square.swagpack", [])
    requireError(try Impostor.bake(device, ref source, 0, path.toString(), {azimuths: 0}), BadParameterError)
    requireError(try Impostor.bake(device, ref source, 0, path.toString(), {environmentIntensity: -1}), BadParameterError)
    expect Impostor.bake(device, ref source, 0, path.toString(), {resolution: 32, azimuths: 4, elevations: 3, atlas: atlas})
    let impostor = expect Impostor.open(path.toString())
    Swag.require(impostor.pack.scene.images.count == (atlas ? 1 : 14))
    Swag.require(impostor.viewCount() == 14 and impostor.center() == Vector3.Zero)
    Swag.require(impostor.select({0, 0, 1}) == 4 and impostor.select({1, 0, 0}) == 5)
    Swag.require(impostor.select({0.01, 0, 1}) == impostor.select({-0.01, 0, 1}))
    Swag.require(impostor.select({0, 1, 0}) == 13 and impostor.select({0, -1, 0}) == 12)
    let pose = Matrix4x4.createScale({-2, 1, 3}).multiplied(Matrix4x4.createTranslation({120, 4, -85}))
    let eye  = pose.transformPoint({4, 0, 0})
    Swag.require(impostor.selectEye(eye, pose.inverted()) == 5)
    let layout = ImpostorLayout{azimuths: 8, elevations: 5}
    for view in layout.count()
    {
        Swag.require(layout.select(layout.camera(cast(u32, view)).axes().back) == view)
    }

    let scene = Scene{}
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(device, {quality: .Reference, streamOnUpload: false})
    renderer.settings.samples    = 1
    renderer.settings.toneMapper = .Clamp
    expect renderer.upload(ref scene)
    var stream = expect WorldStreaming.create(ref renderer, ref world)
    let mount  = expect impostor.mount(ref stream)
    Swag.require(mount.meshCount == 14 and renderer.imageStreamingStats().resident == 0)
    let placements: [1] StreamCellPlacement = [{mount.firstMesh + impostor.select({0, 0, 1}), Matrix4x4.createIdentity()}]
    expect stream.prefetch(42, placements)

    let target = expect device.createTarget({width: 32, height: 32})
    defer device.destroyTarget(target)
    let camera = OrbitCamera{distance: 4, halfHeight: Math.sqrt(2_f32) * 1.125, sceneRadius: Math.sqrt(2_f32)}
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(r: *Renderer)->bool =>
                  r.meshStreamingStats().resident == 1 and r.imageStreamingStats().drawable == 1)
    Swag.require(stream.isReady(42) and world.instanceCount() == 0)
    Swag.require(stream.setVisible(42, true))
    expect renderer.render(ref world, camera, target, Vector4.Zero)
    let image  = expect device.readTarget(target)
    let bottom = image.pixelColor(16, 22)
    Swag.require(bottom.a == 255 and bottom.r > 210 and bottom.g < 110)
    Swag.require(image.pixelColor(16, 10).a == 0 and image.pixelColor(0, 0).a == 0)
}

#test
{
    verifyImpostor(false)
}

#test
{
    verifyImpostor(true)
}
