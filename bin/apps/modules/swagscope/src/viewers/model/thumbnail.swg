#global internal
#global namespace Viewers.Model

using Pixel

private const ThumbnailTriangleLimit = 500_000_u64

// Draws a single frame on the preview worker, with the reader's initial framing.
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

    var camera = defaultCamera()
    camera.fitScene(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    if not world.instanceCount() or Swag.isCancelled()
    {
        return {}
    }

    let device = try Prism.openDevice({shaderFallbacks: false})
    defer Prism.closeDevice(device)
    var renderer = try Prism.Renderer.create(device, {cook: {textures: false, meshes: false}})

    // A single studio-lit PBR frame preserves material shading without temporal passes.
    renderer.settings.shadows.enabled = false
    try renderer.upload(ref scene)
    if Swag.isCancelled()
    {
        return {}
    }

    let target = try device.createTarget({width: maxSide, height: maxSide})
    defer device.destroyTarget(target)
    try renderer.render(ref world, camera, target, {})
    if Swag.isCancelled()
    {
        return {}
    }

    var frame = try device.readTarget(target)

    // Prism composites over transparent black. Preserve that coverage for the tile and PNG cache.
    var result = Image.describe(frame.width, frame.height, frame.pixelFormat, .Premultiplied)
    result.pixels = #move frame.pixels
    result.convertAlphaTo(.Straight)
    return result
}
