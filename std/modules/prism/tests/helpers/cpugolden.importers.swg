#global internal

using Core.Math, Core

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
    func open(checked: bool = false, language: ShaderLanguage = .Default)->GoldenRig fail
    {
        var result: #returntype
        result.device            = checked ? try openCpuTestDevice(language: language) : try openCpuGoldenDevice(language: language)
        result.gpu               = result.device
        result.renderer          = cast(*Prism.Renderer, Memory.alloc(#sizeof(Prism.Renderer), alignment: #alignof(Prism.Renderer)))
        deref result.renderer    = #nodrop try Prism.Renderer.create(result.gpu, {brdfTableSize: 64, brdfTableSamples: 128})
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
    result.yaw      = Angle.fromDegrees(yaw)
    result.pitch    = Angle.fromDegrees(pitch)
    result.distance *= zoom
    return result
}

// Returns how many pixels of `a` and `b` differ by more than `level`.
func countDifferent(a, b: Pixel.Image, level: s32 = 0)->u32
{
    Swag.require(a.width == b.width and a.height == b.height)
    var result = 0_u32
    for y in a.height
    {
        for x in a.width
        {
            let p     = a.pixelColor(x, y)
            let q     = b.pixelColor(x, y)
            let color = Math.max(Math.abs(cast(s32, p.r) - q.r), Math.abs(cast(s32, p.g) - q.g), Math.abs(cast(s32, p.b) - q.b))
            result += Math.max(color, Math.abs(cast(s32, p.a) - q.a)) > level ? 1 : 0
        }
    }

    return result
}

// Returns how far apart the farthest channel of two images is.
func largestDifference(a, b: Pixel.Image)->s32
{
    Swag.require(a.width == b.width and a.height == b.height)
    var result: s32
    for y in a.height
    {
        for x in a.width
        {
            let p = a.pixelColor(x, y)
            let q = b.pixelColor(x, y)
            result = Math.max(result, Math.abs(cast(s32, p.r) - cast(s32, q.r)), Math.abs(cast(s32, p.g) - cast(s32, q.g)), Math.abs(cast(s32, p.b) - cast(s32, q.b)))
        }
    }

    return result
}

// Returns how far apart the farthest channels of two images are, on average over the pixels.
func meanDifference(a, b: Pixel.Image)->f32
{
    var total = 0.0_f32
    for y in a.height
    {
        for x in a.width
        {
            let p = a.pixelColor(x, y)
            let q = b.pixelColor(x, y)
            total += cast(f32, Math.max(Math.abs(cast(s32, p.r) - cast(s32, q.r)), Math.abs(cast(s32, p.g) - cast(s32, q.g)), Math.abs(cast(s32, p.b) - cast(s32, q.b))))
        }
    }

    return total / cast(f32, a.width * a.height)
}

// Compares `image` to the golden `name` under tests/goldens, recording it when missing. Goldens are
// checked in the release configuration only.
func goldenCheck(image: *const Pixel.Image, name: string, loc = #callerlocation)
{
    Pixel.Testing.assertImageGolden(image, name, {}, loc)
}

// Requires that `a` and `b` show a different image: the feature that separates them is not inert.
func requireDifferent(a, b: Pixel.Image, least: u32, what: string)
{
    let count = countDifferent(a, b)
    Swag.require(count >= least, what)
}
