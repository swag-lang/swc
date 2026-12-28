#global private

using Core, Core.Math, Gpu.Vulkan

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
    counters:      Prism.VisibilityRasterCounters     // What its rasterization did with its chunks.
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
    renderer.settings.samples    = 1
    renderer.settings.gpuCulling = gpuCulling
    renderer.profiler().setPipelineStatistics(gpu.features().pipelineStatistics)
    expect renderer.visibilityRaster.setCounting(gpu, true)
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
        for _ in 3
        {
            expect renderer.render(world, camera, target, background)
        }

        let result = expect Prism.readTarget(gpu, target)
        let output = testCapturePath(path)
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
        let path     = Format.toString("prism-raster-%-software-%.png", name, smallPixels)
        let image    = draw(gpu, ref renderer, ref world, camera, target, backgroundColor, .Software, path)
        let counters = expect renderer.visibilityRaster.readCounters(gpu)
        result.software.add(SoftwareFrame{image, smallPixels, visibilityTriangles(ref renderer), counters})

        // The software frame keeps the visibility pass, draws no depth prepass and, when it has
        // draws to rasterize, shades from the 64-bit buffer.
        result.rasterPasses    = livePasses(ref renderer, "visibility raster") + livePasses(ref renderer, "visibility merge")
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
// pixel over at least `minimumCovered` pixels, but for a share `different` of them, and prints
// the comparisons.
func requireSameFrames(frames: RasterFrames, name: string, minimumCovered: u32, different: f64 = 0)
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
        let bins: [2] Prism.VisibilityRasterBin = [frame.counters.opaque, frame.counters.masked]
        for bin, kind in bins where bin.computeClusters or bin.hardwareClusters
        {
            Console.printf("software raster % below % pixels, % chunks: % in compute, % to the hardware; % triangles and % pixels in compute; % clipped, % of hardware chunks and % wide triangles in the tail\n",
                           name,
                           frame.smallPixels,
                           kind ? "masked" : "opaque",
                           bin.computeClusters,
                           bin.hardwareClusters,
                           bin.computeTriangles,
                           bin.computePixels,
                           bin.clippedTriangles,
                           bin.clusterTriangles,
                           bin.wideTriangles)

            // A chunk of a CPU draw or of an instance is the cluster of its raster: none of them
            // is a streamed cluster for the mesh stages.
            Swag.require(not bin.meshClusters)
        }

        Swag.require(hardware.covered >= minimumCovered)
        Swag.require(cast(f64, hardware.different) <= different * hardware.covered)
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
                    for _ in 3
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

// Snapping the three collinear offsets around the center of pixel (32, 32) to 1/256
// pixel produces a triangle that covers its center. Only the genuine triangle may rasterize.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let features     = gpu.features()
    if not features.primitiveIds or not features.fragmentInt64Atomics or not features.indirect
    {
        return
    }

    var renderer = studioRenderer(gpu)
    renderer.settings.samples          = 1
    renderer.settings.visibilityBuffer = true
    renderer.settings.softwareRaster   = true
    renderer.settings.gpuCulling       = false
    expect renderer.visibilityRaster.setCounting(gpu, true)
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{verticalFov: Angle.fromDegrees(90)}
    let clear  = Vector4{0.02, 0.02, 0.02, 1}

    var scene: Scene
    scene.materials.add(Material{baseColor: {1, 0, 0, 1}, unlit: true, doubleSided: true})
    var primitive = primitiveOf(0)
    let control: [3] Vector3 = [{8.0 / 32, 8.0 / 32, 0}, {12.0 / 32, 8.0 / 32, 0}, {8.0 / 32, 12.0 / 32, 0}]
    primitive.positions.add(control)
    primitive.indices.add([0, 1, 2])
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)

    var reference: Pixel.Image
    for degenerate in [false, true]
    {
        if degenerate
        {
            let line = ref scene.meshes[0].primitives[0]
            const At = 0.5_f32
            let collinear: [3] Vector3 = [{(At - 5.0 / 1024) / 32, (At - 10.0 / 1024) / 32, 0},
                                          {(At - 2.0 / 1024) / 32, (At - 3.0 / 1024) / 32, 0},
                                          {(At + 4.0 / 1024) / 32, (At + 11.0 / 1024) / 32, 0}]
            line.positions.add(collinear)
            line.indices.add([3, 4, 5])
        }

        expect renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)
        expect renderer.render(ref world, camera, target, clear)
        let image  = expect Prism.readTarget(gpu, target)
        let counts = expect renderer.visibilityRaster.readCounters(gpu)
        Swag.require(counts.opaque.computeTriangles == 1 and counts.opaque.computePixels > 0,
                     Format.toString("collinear fixture %, % triangles and % pixels rasterized",
                                     degenerate,
                                     counts.opaque.computeTriangles,
                                     counts.opaque.computePixels))
        if degenerate
        {
            Swag.require(image.pixels.toSlice() == reference.pixels.toSlice(), "snapping a line created a visible sample")
        }
        else
        {
            reference = image
        }
    }

    Swag.require(device.stats().validationMessages == 0)
}

// Generated local scenes cover standard, textured, alpha-masked, mirrored, and skinned geometry
// with their small triangles rasterized in compute and through the hardware visibility buffer.
#[Swag.TestTag("integration.renderer.vulkan.long")]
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

    let fixtures: [5] string = ["cube.glb", "materialmaps.gltf", "transparency-mask.glb", "cube.glb", "skin-eight-influences-animated.gltf"]
    let names:    [5] string = ["cube", "materialmaps", "mask", "mirrored-cube", "generated-skin"]
    for fixture, index in fixtures
    {
        var scene = expect Prism.Scene.load(testFixturePath(fixture))
        var camera: Prism.OrbitCamera
        if index < 4
        {
            camera.yaw   = Angle.fromDegrees(25)
            camera.pitch = Angle.fromDegrees(20)
        }

        camera.fit(scene.bounds())
        requireSameFrames(drawModes(gpu, ref scene, camera, names[index], 160, 120), names[index], 1000)
    }
}

// Share of the pixels of the dense spheres that may differ between the compute raster and the
// hardware. The compute raster interpolates depth over the screen, and a GPU evaluates its own
// plane, so the two may differ in their last bits ([[Prism.VisibilityRaster]]). Where two
// subpixel triangles of the intersecting spheres lie that close in depth, they can keep a
// different one: one pixel of 3024 on Intel Arc, none on lavapipe. Coverage and every other tie
// stay exact.
const DenseTieShare = 0.001

// A dense mesh of many subpixel triangles, each of its own color, draws the same pixels with
// its small triangles rasterized in compute as through the hardware: the same coverage, under
// the top-left rule, and the same nearest surface wherever two spheres, the two faces of the
// double-sided one, or the compute and hardware triangles overlap, but for depth ties within the
// last bits (`DenseTieShare`).
#[Swag.TestTag("integration.renderer.vulkan.long")]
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
    requireSameFrames(frames, "dense", 2500, DenseTieShare)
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
    requireSameFrames(frames, "dense-culled", 2500, DenseTieShare)
    Console.printf("software raster dense-culled: % of % buckets rasterized in compute\n", frames.softwareBuckets, frames.buckets)
    Swag.require(frames.rasterPasses == 2)
    Swag.require(frames.buckets > 0 and frames.softwareBuckets == frames.buckets)
    if frames.hardwareTriangles
    {
        Swag.require(frames.software[0].tailTriangles > frames.software[1].tailTriangles * 4)
        Swag.require(frames.software[1].tailTriangles * 20 < frames.hardwareTriangles)
    }
}

// Adds to `primitive` the card of corner `origin` and edges `u` and `v`, cut into `cells` by
// `cells` quads, whose first coordinates run from 0 to `extent` along both edges.
func addCard(primitive: *Prism.Primitive, origin, u, v: Vector3, cells: u32, extent: f32)
{
    let first  = cast(u32, primitive.positions.count)
    let normal = u.cross(v).normalized()
    for row in 0 to cells
    {
        for column in 0 to cells
        {
            let s = cast(f32, column) / cast(f32, cells)
            let t = cast(f32, row) / cast(f32, cells)
            primitive.positions.add(origin + u * s + v * t)
            primitive.normals.add(normal)
            primitive.texCoordSets[0].add(Vector2{s * extent, t * extent})
        }
    }

    for row in cells
    {
        for column in cells
        {
            let a = first + row * (cells + 1) + column
            let b = a + cells + 1
            let quad: [6] u32 = [a, a + 1, b + 1, a, b + 1, b]
            primitive.indices.add(quad)
        }
    }
}

// Returns the foliage-like scene: 240 small cards of three double-sided masked materials that
// read the alpha of a checker through `sampler`, leaning at random from near to far, with three
// large cards in front, before an opaque wall. The small cards' triangles are rasterized in
// compute, the large ones' in the hardware tail.
func cardsScene(sampler: Prism.Sampler)->Prism.Scene
{
    var result: #returntype
    result.images.add(checkerAlpha(128, 16))
    result.samplers.add(sampler)
    result.textures.add(Prism.Texture{image: 0, sampler: 0})
    let tints: [3] Vector4 = [{1, 1, 1, 1}, {0.5, 0.9, 0.6, 1}, {0.9, 0.55, 0.5, 1}]
    for tint in tints
    {
        var material = Prism.Material{baseColor: tint, metallic: 0, roughness: 0.7, alphaMode: .Mask, doubleSided: true}
        material.setTexture(.BaseColor, Prism.TextureRef{texture: 0})
        result.materials.add(material)
    }

    result.materials.add(Prism.Material{baseColor: {0.3, 0.35, 0.4, 1}, metallic: 0, roughness: 0.8})

    var cards: Prism.Mesh
    for material in 3
    {
        var primitive = primitiveOf(cast(u32, material))
        primitive.texCoordSets.resize(1)
        cards.primitives.add(#move primitive)
    }

    var noise: TestNoise
    for card in 243
    {
        let large  = card >= 240
        let size   = large ? 1.6 : noise.range(0.25, 0.5)
        let yaw    = noise.range(-1.1, 1.1)
        let lean   = noise.range(-0.4, 0.4)
        let center = large ? Vector3{(cast(f32, card) - 241) * 1.7, -0.6, 1.6} : Vector3{noise.range(-3, 3), noise.range(-1.4, 1.4), noise.range(-5, 1)}
        let u      = Vector3{Math.cos(yaw) * size, 0, Math.sin(yaw) * size}
        let v      = Vector3{Math.sin(yaw) * lean * size, size, -Math.cos(yaw) * lean * size}
        addCard(ref cards.primitives[card % 3], center - (u + v) * 0.5, u, v, 4, 0.25)
    }

    result.meshes.add(#move cards)
    var wall = primitiveOf(3)
    addQuad(ref wall, {-4, -2, -6}, {8, 0, 0}, {0, 4, 0})
    var backdrop: Prism.Mesh
    backdrop.primitives.add(#move wall)
    result.meshes.add(#move backdrop)

    result.nodes.add(Prism.Node{mesh: 0})
    result.nodes.add(Prism.Node{mesh: 1})
    result.roots.add([0, 1])
    return result
}

// Masked cards draw the same pixels with their small triangles rasterized in compute, which
// tests their material's alpha at each pixel center, as through the hardware, whose visibility
// pass tests it in its fragments: the coverage of the checker, the nearest card where they
// cross, and both faces. The large cards and those that cross the view's edge stay in the
// hardware tail of the masked triangles; at the first threshold, every card does.
//
// The compute pass interpolates the coordinates of a pixel center as the resolve does, which may
// differ from the hardware's interpolation in their last bits. Read through nearest texels, the
// checker covers the same pixels but where a pixel center falls within those bits of a texel's
// edge: none on lavapipe, 2 of 8,651 on Intel Arc, isolated pixels of a card on the checker's
// edges. Filtered, its alpha crosses the cutoff over the width of a filtering step, where a pixel
// center may fall on the other side in either path: on lavapipe 18 to 20 of the 8,656 covered
// pixels differ, at most 0.25 percent, all on the checker's edges.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device

    let nearest = Prism.Sampler{magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .Nearest}
    let samplers:   [3] Prism.Sampler = [nearest, nearest, Prism.Sampler{}]
    let names:      [3] string        = ["cards", "cards-culled", "cards-filtered"]
    let tolerances: [3] f64           = [0.001, 0.001, 0.005]
    for sampler, index in samplers
    {
        var scene = cardsScene(sampler)
        var camera: Prism.OrbitCamera
        camera.yaw   = Angle.fromDegrees(15)
        camera.pitch = Angle.fromDegrees(-8)
        camera.fit(scene.bounds())
        camera.distance *= 0.4
        let culled = index == 1
        let frames = drawModes(gpu, ref scene, camera, names[index], 160, 120, gpuCulling: culled)
        requireSameFrames(frames, names[index], 8000, tolerances[index])
        Swag.require(frames.rasterPasses == 2)

        // No masked pixel is rasterized in compute at the first threshold; at the default one,
        // the small cards are, the large ones and those that clip are left to the tail.
        let none  = frames.software[0].counters.masked
        let usual = frames.software[1].counters.masked
        let all   = frames.software[2].counters.masked
        Swag.require(not none.computeClusters and not none.computePixels and none.hardwareClusters > 0)
        Swag.require(usual.computeClusters > 0 and usual.computePixels > 5000)
        Swag.require(usual.clusterTriangles > 0 and usual.clippedTriangles > 0)
        Swag.require(all.computePixels > usual.computePixels and not all.hardwareClusters)
        if culled
        {
            Swag.require(frames.buckets > 0 and frames.softwareBuckets == frames.buckets)
        }
    }
}

// Adds to `primitive` a ground of `columns` by `rows` cells of side `side` on the plane Y = 0,
// from X = -columns * side / 2 and Z = 0 toward -Z, each triangle with its own corners and a
// random color, far from its neighbours' so that a pixel given to another triangle shows.
func addTiledGround(primitive: *Prism.Primitive, columns, rows: u32, side: f32)
{
    var noise: TestNoise
    let left = -cast(f32, columns) * side * 0.5
    for row in rows
    {
        for column in columns
        {
            let x = left + cast(f32, column) * side
            let z = -cast(f32, row) * side
            let a = Vector3{x, 0, z}
            let b = Vector3{x + side, 0, z}
            let c = Vector3{x, 0, z - side}
            let d = Vector3{x + side, 0, z - side}
            let corners: [6] Vector3 = [a, b, d, a, d, c]
            for corner, index in corners
            {
                if index % 3 == 0
                {
                    let color = Vector4{noise.range(0.05, 1), noise.range(0.05, 1), noise.range(0.05, 1), 1}
                    for _ in 3
                    {
                        primitive.colors.add(color)
                    }
                }

                primitive.indices.add(cast(u32, primitive.positions.count))
                primitive.positions.add(corner)
                primitive.normals.add(Vector3{0, 1, 0})
            }
        }
    }
}

// A ground receding from under the camera to the horizon mixes near chunks of large triangles
// and far chunks of small ones. Each chunk goes to one raster as a whole: the far ones to the
// compute pass, the near ones to the hardware tail, which also takes the triangles that cross the
// view's edge or the near plane. The pixels stay those of the hardware visibility buffer.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {1, 1, 1, 1}, metallic: 0, roughness: 0.6})
    var ground = primitiveOf(0)
    addTiledGround(ref ground, 24, 96, 0.5)
    var mesh: Prism.Mesh
    mesh.primitives.add(#move ground)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Prism.Node{mesh: 0, translation: {0, 0, 4}})
    scene.roots.add(0)

    var camera: Prism.OrbitCamera
    camera.pitch = Angle.fromDegrees(20)
    camera.fit(scene.bounds())
    camera.distance *= 0.3
    let frames = drawModes(gpu, ref scene, camera, "ground", 160, 120)
    requireSameFrames(frames, "ground", 8000)

    // At the default threshold the ground splits: chunks of both rasters, and the triangles that
    // clip in the tail beside those of the hardware chunks. No triangle is too wide for the
    // compute pass, whose chunks hold small triangles only.
    let none  = frames.software[0].counters.opaque
    let usual = frames.software[1].counters.opaque
    let all   = frames.software[2].counters.opaque
    Swag.require(not none.computeClusters and none.hardwareClusters > 0)
    Swag.require(usual.computeClusters > 0 and usual.hardwareClusters > 0)
    Swag.require(usual.clusterTriangles > 0 and usual.clippedTriangles > 0)
    Swag.require(not usual.wideTriangles)
    Swag.require(all.computeClusters == usual.computeClusters + usual.hardwareClusters and not all.hardwareClusters)
}
