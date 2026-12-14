#global internal
#global namespace Viewers.Model

using Core.Math, Pixel

private const ThumbnailTriangleLimit = 500_000_u64
private const ThumbnailFill = 0.88_f32

// Marks previews where the camera has already framed the scene.
const FramedThumbnailTag = "scope.thumbnail.model-framed"

// Draws a studio-lit overview of the scene on the preview worker.
func loadThumbnail(fileName: string, maxSide: u32)->Image fail
{
    if not maxSide or Swag.isCancelled()
    {
        return {}
    }

    let limits = Prism.ImportOptions{maxInputBytes: 32 * 1024 * 1024,
                                     maxVertices: 500_000,
                                     maxIndices: 3 * ThumbnailTriangleLimit,
                                     maxNodes: 2048,
                                     maxInstances: 2048,
                                     maxImagePixels: 4 * 1024 * 1024,
                                     maxImageBytes: 16 * 1024 * 1024}
    let scene = try Prism.Scene.load(fileName, limits)
    if Swag.isCancelled()
    {
        return {}
    }

    // Count placed triangles so repeated instances share the same rendering budget.
    let triangles = scene.triangleCount()
    if not triangles or triangles > ThumbnailTriangleLimit
    {
        return {}
    }

    var world: Prism.RenderWorld
    world.extract(ref scene)
    if not world.instanceCount() or Swag.isCancelled()
    {
        return {}
    }

    let bounds = world.bounds()
    var camera = defaultCamera()
    if not camera.tryFit(bounds, 1, ThumbnailFill)
    {
        return {}
    }

    // Keep material shading under the same studio light for every scene.
    for index in scene.nodes.count
    {
        let light = world.lightOf(cast(u32, index))
        if light.isValid()
        {
            world.removeLight(light)
        }
    }

    let device = try Prism.openDevice({shaderFallbacks: false})
    defer Prism.closeDevice(device)
    var renderer = try Prism.Renderer.create(device, {cook: {textures: false, meshes: false}})

    renderer.settings.solarSky.enabled = false
    renderer.settings.shadows.enabled  = false
    renderer.settings.headlight        = 1
    try renderer.upload(ref scene)
    if Swag.isCancelled()
    {
        return {}
    }

    let target = try device.createTarget({width: maxSide, height: maxSide})
    defer device.destroyTarget(target)
    var result = try renderThumbnailFrame(ref renderer, ref world, camera, device, target)
    if result.isValid() or Swag.isCancelled()
    {
        return result
    }

    // An authored camera can see into an enclosed scene whose exterior has no visible faces.
    var authored = camera
    if authored.fitScene(ref scene)
    {
        result = try renderThumbnailFrame(ref renderer, ref world, authored, device, target)
        if result.isValid() or Swag.isCancelled()
        {
            return result
        }
    }

    // A single-sided surface may face away from the standard view.
    camera.orbit(Angle.fromDegrees(180), Angle.fromRadians(-2 * camera.pitch.radians))
    if not camera.tryFit(bounds, 1, ThumbnailFill)
    {
        return {}
    }

    return try renderThumbnailFrame(ref renderer, ref world, camera, device, target)
}

private func renderThumbnailFrame(renderer: *Prism.Renderer,
                                  world: *const Prism.RenderWorld,
                                  camera: Prism.OrbitCamera,
                                  device: Prism.IDevice,
                                  target: Prism.TargetHandle)->Image fail
{
    try renderer.render(world, camera, target, {})
    if Swag.isCancelled()
    {
        return {}
    }

    var frame = try device.readTarget(target)
    if Swag.isCancelled()
    {
        return {}
    }

    for pixel in frame.byteCount / 4 where frame.pixels[pixel * 4 + 3]
    {
        // Prism composites over transparent black. Preserve that coverage in the PNG cache.
        var result = Image.describe(frame.width, frame.height, frame.pixelFormat, .Premultiplied)
        result.pixels = #move frame.pixels
        result.convertAlphaTo(.Straight)
        result.metadata.add(ImageMetadata{tag: FramedThumbnailTag, value: "1"})
        return result
    }

    return {}
}
