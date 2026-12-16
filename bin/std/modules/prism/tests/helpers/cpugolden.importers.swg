#global internal

using Core.Math

// A CPU device with a renderer on the cheapest settings, shared by the scenes of one golden file:
// the first frame of a renderer bakes its studio environment, and that is the slow part.
struct GoldenRig
{
    device:   *CpuDevice
    gpu:      Prism.IDevice
    renderer: *Prism.Renderer
}

impl GoldenRig
{
    func open()->GoldenRig fail
    {
        var result: #returntype
        result.device   = try openCpuTestDevice()
        result.gpu      = result.device
        result.renderer = cast(*Prism.Renderer, Memory.alloc(#sizeof(Prism.Renderer), alignment: #alignof(Prism.Renderer)))
        deref result.renderer = #nodrop try Prism.Renderer.create(result.gpu, {brdfTableSize: 64, brdfTableSamples: 128})
        result.renderer.settings = cpuRenderSettings()
        return result
    }

    mtd close()
    {
        Memory.delete(.renderer)
        closeCpuTestDevice(.device)
    }

    // Renders `world` from `camera` into a `width` by `height` image on black.
    mtd frame(world: *const Prism.RenderWorld, camera: Prism.OrbitCamera, width, height: u32, overlays: [..] const Prism.IRenderOverlay = [])->Pixel.Image fail
    {
        let target = try .gpu.createTarget({width: width, height: height})
        defer .gpu.destroyTarget(target)
        try .renderer.render(world, camera, target, {0, 0, 0, 1}, overlays)
        return try .gpu.readTarget(target)
    }

    // Renders `world` twice, requires both frames equal and returns the first.
    mtd twice(world: *const Prism.RenderWorld, camera: Prism.OrbitCamera, width, height: u32, overlays: [..] const Prism.IRenderOverlay = [])->Pixel.Image fail
    {
        var result = try .frame(world, camera, width, height, overlays)
        let again  = try .frame(world, camera, width, height, overlays)
        Swag.require(countDifferent(result, again) == 0, "a second frame of the same world differs")
        return result
    }

    // Uploads `scene` and renders it from its fitted camera, turned by `yaw` and `pitch` degrees.
    mtd shoot(scene: *const Prism.Scene, size: u32 = 64, yaw: f32 = 35, pitch: f32 = 20)->Pixel.Image fail
    {
        try .renderer.upload(scene)
        var world: Prism.RenderWorld
        world.extract(scene)
        return try .twice(ref world, orbit(scene, yaw, pitch), size, size)
    }
}

// Returns the camera that frames `scene`, turned by `yaw` and `pitch` degrees and moved back by `zoom`.
func orbit(scene: *const Prism.Scene, yaw, pitch: f32, zoom: f32 = 1)->Prism.OrbitCamera
{
    var result: Prism.OrbitCamera
    discard result.fitScene(scene)
    result.yaw   = Angle.fromDegrees(yaw)
    result.pitch = Angle.fromDegrees(pitch)
    result.distance *= zoom
    return result
}

// Returns how many pixels of `a` and `b` differ.
func countDifferent(a, b: Pixel.Image)->u32
{
    Swag.require(a.width == b.width and a.height == b.height)
    var result = 0_u32
    for y in a.height
    {
        for x in a.width
        {
            if a.pixelColor(x, y).argb != b.pixelColor(x, y).argb
            {
                result += 1
            }
        }
    }

    return result
}

// Compares `image` to the golden `name` under tests/goldens. Release records and compares through
// the pixel module; other configurations compare exactly against the stored PNG.
func goldenCheck(image: *const Pixel.Image, name: string, loc = #callerlocation)
{
    #static if #cfg == "release"
    {
        Pixel.Testing.assertImageGolden(image, name, {}, loc)
    }
    else
    {
        let path     = Path.combine(Path.combine(testSourceRoot(loc), "goldens"), Format.toString("%.png", name))
        let expected = expect Pixel.Image.load(path.toString())
        Swag.require(expected.width == image.width and expected.height == image.height, name)
        Swag.require(countDifferent(expected, deref image) == 0, name)
    }
}

// Requires that `a` and `b` show a different image: the feature that separates them is not inert.
func requireDifferent(a, b: Pixel.Image, least: u32, what: string)
{
    let count = countDifferent(a, b)
    Swag.require(count >= least, what)
}
