#global private

using Core, Core.Math

// How a frame of the visibility buffer is drawn.
enum RasterMode
{
    Forward      // Depth prepass and forward shading.
    Hardware     // Visibility buffer drawn by the hardware.
    Software     // Visibility buffer with its small triangles rasterized in compute.
}

// The comparison of two frames of the same view.
struct RasterComparison
{
    covered:   u32     // Pixels that differ from the background in either frame.
    different: u32     // Covered pixels that differ at all.
    mean:      f64     // Mean of the largest channel difference over the covered pixels.
    largest:   s32     // Largest channel difference.
}

// Returns the largest channel difference of two colors.
func largestDifference(a, b: Pixel.Color)->s32
{
    let red   = Math.abs(cast(s32, a.r) - b.r)
    let green = Math.abs(cast(s32, a.g) - b.g)
    let blue  = Math.abs(cast(s32, a.b) - b.b)
    return Math.max(red, Math.max(green, blue))
}

// Compares two frames of the same size over the pixels either covers.
func compareFrames(a, b: Pixel.Image, background: Pixel.Color)->RasterComparison
{
    var result: #returntype
    var total = 0_u64
    for y in a.height
    {
        for x in a.width
        {
            let left  = a.pixelColor(x, y)
            let right = b.pixelColor(x, y)
            if left.argb == background.argb and right.argb == background.argb
            {
                continue
            }

            let distance = largestDifference(left, right)
            result.covered += 1
            total += cast(u64, distance)
            result.largest = Math.max(result.largest, distance)
            if distance
            {
                result.different += 1
            }
        }
    }

    result.mean = result.covered ? cast(f64, total) / result.covered : 0
    return result
}

// A frame with the small triangles rasterized in compute, below a threshold of pixel centers.
struct SoftwareFrame
{
    image:         Pixel.Image
    smallPixels:   u32
    tailTriangles: u64     // Triangles its visibility pass drew, when the device measures them.
}

// The frames of one view in each mode.
struct RasterFrames
{
    forward:           Pixel.Image
    hardware:          Pixel.Image
    software:          Array!{SoftwareFrame}
    background:        Pixel.Color
    hardwareTriangles: u64     // Triangles the visibility pass of the hardware frame drew, when measured.
    rasterPasses:      u32     // Live passes of the rasterization and its merge in the last software frame.
    buckets:           u32     // Buckets the GPU culled in the last software frame,
    softwareBuckets:   u32     // and those of them its rasterization drew.
}

// Thresholds that send every triangle to the hardware, the default one, and one that keeps in
// compute every triangle whose box spans at most 64 pixels.
const Thresholds: [3] u32 = [0, Prism.VisibilityRaster.SmallPixels, 1 << 20]

// Draws `scene` from `camera` at `width` by `height` forward, through the hardware visibility
// buffer, then with its small triangles rasterized in compute under each of `Thresholds`, culling
// its instances on the GPU when `gpuCulling` is set. Saves the frames in the temporary directory
// as `prism-raster-<name>-<mode>.png`.
func drawModes(gpu: Prism.IDevice, scene: *Prism.Scene, camera: Prism.OrbitCamera, name: string, width, height: u32, gpuCulling = false)->RasterFrames
{
    var renderer = studioRenderer(gpu)
    renderer.settings.samples = 1
    renderer.settings.screenSpace.enabled = false
    renderer.settings.gpuCulling = gpuCulling
    renderer.profiler().setPipelineStatistics(gpu.features().pipelineStatistics)
    expect renderer.upload(scene)
    var world: Prism.RenderWorld
    world.extract(scene)
    let target = expect gpu.createTarget({width: width, height: height})
    defer gpu.destroyTarget(target)

    let backgroundColor = Vector4{0.025, 0.025, 0.03, 1}

    func draw(gpu: Prism.IDevice, renderer: *Prism.Renderer, world: *Prism.RenderWorld, camera: Prism.OrbitCamera, target: Prism.TargetHandle, background: Vector4, mode: RasterMode, path: string)->Pixel.Image
    {
        renderer.settings.visibilityBuffer = mode != .Forward
        renderer.settings.softwareRaster   = mode == .Software

        // Frames in flight publish their statistics a few frames later.
        for 3
        {
            expect renderer.render(world, camera, target, background)
        }

        let result = expect gpu.readTarget(target)
        let output = Path.combine(Env.getSpecialDirectory(.Temp), path)
        expect result.save(output.toString())
        return result
    }

    func visibilityTriangles(renderer: *Prism.Renderer)->u64
    {
        for pass in renderer.frameStats().passes where pass.name == "visibility" and pass.pipeline.measured
        {
            return pass.pipeline.inputPrimitives
        }

        return 0
    }

    var result: #returntype
    result.forward  = draw(gpu, ref renderer, ref world, camera, target, backgroundColor, .Forward, Format.toString("prism-raster-%-forward.png", name))
    result.hardware = draw(gpu, ref renderer, ref world, camera, target, backgroundColor, .Hardware, Format.toString("prism-raster-%-hardware.png", name))
    Swag.require(livePasses(ref renderer, "visibility") == 1 and livePasses(ref renderer, "visibility raster") == 0)
    result.hardwareTriangles = visibilityTriangles(ref renderer)
    result.background        = result.forward.pixelColor(0, 0)
    for smallPixels in Thresholds
    {
        renderer.visibilityRaster.smallPixels = smallPixels
        let path  = Format.toString("prism-raster-%-software-%.png", name, smallPixels)
        let image = draw(gpu, ref renderer, ref world, camera, target, backgroundColor, .Software, path)
        result.software.add(SoftwareFrame{image, smallPixels, visibilityTriangles(ref renderer)})

        // The software frame keeps the visibility pass, draws no depth prepass and, when it has
        // draws to rasterize, shades from the 64-bit buffer.
        result.rasterPasses = livePasses(ref renderer, "visibility raster") + livePasses(ref renderer, "visibility merge")
        result.buckets         = cast(u32, renderer.viewState.gpuCulling.buckets.count)
        result.softwareBuckets = 0
        for bucket in renderer.viewState.gpuCulling.buckets where bucket.software
        {
            result.softwareBuckets += 1
        }

        Swag.require(livePasses(ref renderer, "visibility") == 1)
        Swag.require(livePasses(ref renderer, "depth prepass") == 0)
        Swag.require(livePasses(ref renderer, "depth copy") == 1)
        if result.rasterPasses
        {
            Swag.require(result.rasterPasses == 2)
            Swag.require(accessOf(ref renderer, "forward", "visibility texels", .StorageRead) != null)
            Swag.require(accessOf(ref renderer, "visibility", "visibility tail", .IndirectArgument) != null)
        }
    }

    return result
}

// Requires every software frame of `frames` to match the hardware visibility buffer pixel for
// pixel over at least `minimumCovered` pixels, and prints the comparisons.
func requireSameFrames(frames: RasterFrames, name: string, minimumCovered: u32)
{
    let forward = compareFrames(frames.hardware, frames.forward, frames.background)
    Console.printf("software raster %: hardware against forward % of % pixels different, mean %, largest %; % triangles in the hardware visibility pass\n",
                   name,
                   forward.different,
                   forward.covered,
                   forward.mean,
                   forward.largest,
                   frames.hardwareTriangles)
    for frame in frames.software
    {
        let hardware = compareFrames(frame.image, frames.hardware, frames.background)
        Console.printf("software raster % below % pixels: % of % pixels different, largest %; % triangles left to the hardware\n",
                       name,
                       frame.smallPixels,
                       hardware.different,
                       hardware.covered,
                       hardware.largest,
                       frame.tailTriangles)
        Swag.require(hardware.covered >= minimumCovered)
        Swag.require(hardware.different == 0)
    }
}

// Adds to `primitive` a sphere of `rings` by `2 * rings` quads of radius `radius` around
// `center`, each triangle with its own corners and a random color, far from its neighbours' so
// that a pixel given to another triangle shows. The triangles at the poles are degenerate.
func addFacetedSphere(primitive: *Prism.Primitive, center: Vector3, radius: f32, rings: u32)
{
    let segments = rings * 2
    var noise: TestNoise

    func point(ring, segment, rings, segments: u32)->Vector3
    {
        let theta = cast(f32, ring) / cast(f32, rings) * Math.ConstF32.Pi
        let phi   = cast(f32, segment) / cast(f32, segments) * Math.ConstF32.TwoPi
        return {Math.sin(theta) * Math.cos(phi), Math.cos(theta), Math.sin(theta) * Math.sin(phi)}
    }

    for ring in rings
    {
        for segment in segments
        {
            let a = point(ring, segment, rings, segments)
            let b = point(ring, segment + 1, rings, segments)
            let c = point(ring + 1, segment, rings, segments)
            let d = point(ring + 1, segment + 1, rings, segments)
            let corners: [6] Vector3 = [a, b, c, b, d, c]
            for corner, index in corners
            {
                if index % 3 == 0
                {
                    let color = Vector4{noise.range(0.05, 1), noise.range(0.05, 1), noise.range(0.05, 1), 1}
                    for 3
                    {
                        primitive.colors.add(color)
                    }
                }

                primitive.indices.add(cast(u32, primitive.positions.count))
                primitive.positions.add(center + corner * radius)
                primitive.normals.add(corner)
            }
        }
    }
}

// Returns the dense scene: a sphere of 147,456 triangles, most far smaller than a pixel at 160
// by 120, overlapped by a coarser double-sided sphere of 1,600 triangles, both placed again
// through a mirroring transform, in front of a quad.
func denseScene()->Prism.Scene
{
    var result: #returntype
    result.materials.add(Prism.Material{baseColor: {1, 1, 1, 1}, metallic: 0, roughness: 0.6})
    result.materials.add(Prism.Material{baseColor: {1, 1, 1, 1}, metallic: 0, roughness: 0.6, doubleSided: true})

    var fine   = primitiveOf(0)
    var coarse = primitiveOf(1)
    addFacetedSphere(ref fine, {0, 0, 0}, 1, 192)
    addFacetedSphere(ref coarse, {0.9, 0.3, 0.6}, 0.6, 20)
    var spheres: Prism.Mesh
    spheres.primitives.add(#move fine)
    spheres.primitives.add(#move coarse)
    result.meshes.add(#move spheres)

    var wall = primitiveOf(0)
    addQuad(ref wall, {-2.6, -1.4, -1.2}, {4.4, 0, 0}, {0, 2.8, 0})
    var backdrop: Prism.Mesh
    backdrop.primitives.add(#move wall)
    result.meshes.add(#move backdrop)

    result.nodes.add(Prism.Node{mesh: 0})
    result.nodes.add(Prism.Node{mesh: 0, translation: {-1.6, -0.2, -0.4}, scale: {-0.7, 0.7, 0.7}})
    result.nodes.add(Prism.Node{mesh: 1})
    result.roots.add([0, 1, 2])
    return result
}

// The cube, a Khronos sample with normal maps and mirrored texture coordinates, alpha-masked
// cut-outs, mirrored instances and a skinned figure look the same with their small triangles rasterized in compute
// as through the hardware visibility buffer, under the validation layer, whatever the threshold.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let features = gpu.features()
    Swag.require(features.primitiveIds and
                 features.fragmentInt64Atomics and
                 features.compute and
                 features.indirect)

    let fixtures: [5] string = ["cube.glb", "khronos/normal-tangent-mirror-test.glb", "transparency-mask.glb", "khronos/negative-scale-test.glb", "khronos/rigged-figure.glb"]
    let names:    [5] string = ["cube", "normal-tangent-mirror", "mask", "negative-scale", "rigged-figure"]
    for fixture, index in fixtures
    {
        var scene = expect Prism.Scene.load(testFixturePath(fixture))
        var camera: Prism.OrbitCamera
        if index < 4
        {
            camera.yaw   = Angle.fromDegrees(25)
            camera.pitch = Angle.fromDegrees(-20)
        }

        camera.fit(scene.bounds())
        requireSameFrames(drawModes(gpu, ref scene, camera, names[index], 160, 120), names[index], 1000)
    }
}

// A dense mesh of many subpixel triangles, each of its own color, draws the same pixels with
// its small triangles rasterized in compute as through the hardware: the same coverage, under
// the top-left rule, and the same nearest surface wherever two spheres, the two faces of the
// double-sided one, or the compute and hardware triangles overlap.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device

    var scene = denseScene()
    var camera: Prism.OrbitCamera
    camera.yaw   = Angle.fromDegrees(20)
    camera.pitch = Angle.fromDegrees(-15)
    camera.fit(scene.bounds())
    let frames = drawModes(gpu, ref scene, camera, "dense", 160, 120)
    requireSameFrames(frames, "dense", 2500)
    Swag.require(frames.rasterPasses == 2)
    if frames.hardwareTriangles
    {
        // Every triangle that covers a pixel center goes to the hardware at the first threshold;
        // at the default one, few do.
        Swag.require(frames.software[0].tailTriangles > frames.software[1].tailTriangles * 4)
        Swag.require(frames.software[1].tailTriangles * 20 < frames.hardwareTriangles)
    }
}

// The instances the GPU culls draw the same pixels with their small triangles rasterized in
// compute as through the hardware: the dense spheres, twice and once mirrored, become buckets
// whose first lists the compute pass draws, and the visibility pass draws only the hardware tail.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device

    var scene = denseScene()
    var camera: Prism.OrbitCamera
    camera.yaw   = Angle.fromDegrees(20)
    camera.pitch = Angle.fromDegrees(-15)
    camera.fit(scene.bounds())
    let frames = drawModes(gpu, ref scene, camera, "dense-culled", 160, 120, gpuCulling: true)
    requireSameFrames(frames, "dense-culled", 2500)
    Console.printf("software raster dense-culled: % of % buckets rasterized in compute\n", frames.softwareBuckets, frames.buckets)
    Swag.require(frames.rasterPasses == 2)
    Swag.require(frames.buckets > 0 and frames.softwareBuckets == frames.buckets)
    if frames.hardwareTriangles
    {
        Swag.require(frames.software[0].tailTriangles > frames.software[1].tailTriangles * 4)
        Swag.require(frames.software[1].tailTriangles * 20 < frames.hardwareTriangles)
    }
}
