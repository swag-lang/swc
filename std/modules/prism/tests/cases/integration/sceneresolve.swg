#global private

using Core, Core.Math, Pixel

// Size of the targets, in pixels.
const EdgeSize = 16_u32

// Draws the edge scene into the multisampled targets of one test and reads them back.
struct EdgeScene
{
    gpu:      IDevice
    vertices: BufferHandle
    pipeline: PipelineHandle
}

impl EdgeScene
{
    // Prepares one triangle whose long edge crosses the target at a shallow slope, so its pixels
    // cover every share of their four samples.
    func create(device: *VulkanDevice)->EdgeScene
    {
        let gpu:         IDevice             = device
        let corners:    [6] f32             = [-1, -1, 1, -0.35, -1, 1]
        let attributes: [1] VertexAttribute  = [{location: 0, format: .Float2, slot: 0}]
        let vertices                         = expect gpu.createBuffer(BufferDesc{size: #sizeof(corners), usage: .Vertex}, Swag.makeSlice(cast([*] const u8, ref corners[0]), #sizeof(corners)))
        let pipeline                         = expect gpu.createPipeline({shaders: {PlaceSwag, PaintSwag, name: "test.PaintSwag"},
                                                                          attributes: attributes,
                                                                          pushConstantBytes: cast(u32, #sizeof(Vector4)),
                                                                          cullMode: .None,
                                                                          depthTest: false,
                                                                          attachments: {color: .Rgba16Float, samples: 4}})
        return {gpu, vertices, pipeline}
    }

    mtd release()
    {
        .gpu.destroyPipeline(.pipeline)
        .gpu.destroyBuffer(.vertices)
    }

    // Clears a target of four samples resolved by `resolve` to `background`, draws the triangle in
    // `color` over it in a second pass, and returns its resolved texels, bottom row first.
    mtd draw(resolve: PipelineHandle, background, color: Vector4)->Array!{#type [4] f32}
    {
        let target = expect .gpu.createTarget({width: EdgeSize, height: EdgeSize, samples: 4, format: .Rgba16Float, sampled: true, resolve: resolve})
        defer .gpu.destroyTarget(target)
        Swag.require((expect .gpu.targetDesc(target)).samples == 4)

        var commands: CommandList
        commands.beginPass(target, background)
        commands.endPass()
        orderPasses(ref commands, target)
        commands.resumePass(target)
        commands.setPipeline(.pipeline)
        commands.setVertexBuffer(0, .vertices, 8)
        commands.setPushConstants(color)
        commands.draw(3)
        commands.endPass()
        discard expect submitList(.gpu, ref commands)

        let readback = expect .gpu.readTargetTexels(target)
        var result: #returntype
        for index in EdgeSize * EdgeSize
        {
            result.add(Gpu.readTexel(readback.format, readback.bytes.storage(), index))
        }

        return result
    }
}

// Returns the Rec. 709 luminance of `color`.
func luma(color: Vector4)->f32 => 0.2126 * color.x + 0.7152 * color.y + 0.0722 * color.z

// Returns the tone-mapped resolve of `covered` of four samples in `color` over samples in
// `background`, both opaque: their average weighted by 1 / (1 + luma).
func weightedResolve(covered: s32, background, color: Vector4)->Vector4
{
    let near = cast(f32, covered) / (1 + luma(color))
    let far  = cast(f32, 4 - covered) / (1 + luma(background))
    return (color * near + background * far) * (1 / (near + far))
}

// Requires `actual` within the precision of a half float of `expected`, channel by channel.
func requireTexel(actual: [4] f32, expected: Vector4)
{
    let values: [4] f32 = [expected.x, expected.y, expected.z, expected.w]
    for channel in 4
    {
        Swag.require(Math.abs(actual[channel] - values[channel]) <= 0.002 + 0.002 * Math.abs(values[channel]))
    }
}

// A bright edge over a dark opaque background resolves to the average of its samples weighted by
// 1 / (1 + luma), not to their plain average. The box resolve of the same edge counts the covered
// samples of each pixel, from which the weighted value follows analytically.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    var scene    = EdgeScene.create(device)
    var renderer = expect Renderer.create(scene.gpu, {quality: .Reference})
    defer scene.release()

    let dark   = Vector4{0.05, 0.04, 0.03, 1}
    let bright = Vector4{16, 6, 1, 1}
    let box    = scene.draw({}, dark, bright)
    let mapped = scene.draw(renderer.resolvePipeline, dark, bright)

    // Equal shares of a unit surface and a brighter sample at one sixteenth coverage.
    let fractional = scene.draw(renderer.resolvePipeline, {1, 1, 1, 1}, {0.25, 0.25, 0.25, 0.0625})
    var shares: [5] u32
    for index in EdgeSize * EdgeSize
    {
        // The box resolve is dark plus a quarter of the step per covered sample.
        let share   = (box[index][0] - dark.x) / (bright.x - dark.x) * 4
        let covered = cast(s32, Math.round(share))
        Swag.require(Math.abs(share - cast(f32, covered)) < 0.01)
        shares[covered] += 1
        let full     = cast(f32, 4 - covered)
        let thin     = cast(f32, covered) / 16
        let alpha    = (full + thin) / 4
        let radiance = alpha * (full / 2 + 4 * thin / 5) / (full / 2 + thin / 5)
        requireTexel(fractional[index], {radiance, radiance, radiance, alpha})
        requireTexel(mapped[index], weightedResolve(covered, dark, bright))

        // A half-covered pixel shows about a fifth of the edge's radiance, not half of it.
        if covered == 2
        {
            Swag.require(mapped[index][0] < box[index][0] * 0.25)
        }
    }

    // The target holds uncovered and covered pixels, and the edge crosses pixels covered by one,
    // two and three samples.
    for share in shares
    {
        Swag.require(share != 0)
    }
}

// Over uncovered samples, which hold no radiance and no coverage, the covered samples keep their
// radiance and the coverage stays the share of covered samples: the output pass composites the
// edge over its background as the box resolve lets it. A target with one sample ignores the
// resolve pipeline.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    var scene    = EdgeScene.create(device)
    var renderer = expect Renderer.create(scene.gpu, {quality: .Reference})
    defer scene.release()

    let bright = Vector4{16, 6, 1, 1}
    let box    = scene.draw({}, {}, bright)
    let mapped = scene.draw(renderer.resolvePipeline, {}, bright)
    for index in EdgeSize * EdgeSize
    {
        let coverage = box[index][3]
        requireTexel(mapped[index], bright * coverage)
    }

    let single = expect scene.gpu.createTarget({width: 4, height: 4, format: .Rgba16Float, sampled: true, resolve: renderer.resolvePipeline})
    defer scene.gpu.destroyTarget(single)
    Swag.require(not (expect scene.gpu.targetDesc(single)).resolve.isValid())
}

// The resolve of a preview-sized target preserves full coverage inside a solid surface,
// including on a second frame reusing the renderer and its target.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect Renderer.create(gpu, {mode: .Thumbnail})
    renderer.settings.samples = 4

    var scene: Scene
    scene.materials.add(Material{baseColor: {1, 1, 1, 1}})
    var quad = primitiveOf(0)
    addQuad(ref quad, {-1, -1, 0}, {2, 0, 0}, {0, 2, 0})
    var primitives: Array!{Primitive}
    primitives.add(#move quad)
    placeMesh(ref scene, #move primitives)
    var world: RenderWorld
    world.extract(ref scene)
    expect renderer.upload(ref scene)

    var camera = OrbitCamera{yaw: Angle.fromDegrees(30), pitch: Angle.fromDegrees(20)}
    Swag.require(camera.tryFit(world.bounds(), 1, 0.88))
    let target = expect gpu.createTarget({width: 320, height: 320})
    defer gpu.destroyTarget(target)
    for _ in 2
    {
        expect renderer.render(ref world, camera, target, {})
        let image = expect Prism.readTarget(gpu, target)
        var holes = 0
        for y in 120 until 200
        {
            for x in 120 until 200 where image.pixelColor(x, y).a != 255
            {
                holes += 1
            }
        }

        Swag.require(holes == 0, Format.toString("% interior pixels lost coverage", holes))
    }
}

// A color format with fewer samples than the device supports in general selects
// the same graph and material coverage as a view that requests the supported count.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice({validation: true})
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let scene = screenCube()
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.neutralLighting = true
    expect renderer.upload(ref scene)
    let camera = OrbitCamera{distance: 3, sceneRadius: 2}

    for width in [64_u32, 65]
    {
        let target = expect gpu.createTarget({width: width, height: 48})
        defer gpu.destroyTarget(target)
        for requested in [1_u32, 2, 4, 8]
        {
            let actual = (expect device.chosenTarget({width: width, height: 48, samples: requested, format: .Rgba16Float, sampled: true})).samples
            renderer.settings.samples = requested
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
            let passes = unwrap renderer.viewPasses
            Swag.require(passes.overlayContext.sceneAttachments.samples == actual,
                         Format.toString("Prism declared % samples for a scene target limited to %", passes.overlayContext.sceneAttachments.samples, actual))
            Swag.require(renderer.settings.samples == requested and renderer.drawSamples == actual)
            if actual != requested
            {
                let reduced = expect Prism.readTarget(gpu, target)
                renderer.settings.samples = actual
                expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
                let reference = expect Prism.readTarget(gpu, target)
                Swag.require(reduced.pixels.toSlice() == reference.pixels.toSlice())
            }
        }
    }

    Swag.require(device.stats().validationMessages == 0)
}
