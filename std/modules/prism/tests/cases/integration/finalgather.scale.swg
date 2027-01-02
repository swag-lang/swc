#global private

using Core.Math, Core, Gpu.Vulkan

const ArcadeGiColumns = 24
const ArcadeGiRows    = 14
alias ArcadeGiReading = [ArcadeGiColumns * ArcadeGiRows] Vector3

// Measure the diffuse diagnostic in blocks so a subpixel edge cannot dominate the error.
func arcadeGiReading(gpu: IDevice, target: TargetHandle)->ArcadeGiReading
{
    let image = expect Prism.readTarget(gpu, target)
    var result: ArcadeGiReading
    for row in ArcadeGiRows
    {
        for column in ArcadeGiColumns
        {
            let x0 = cast(u32, column * image.width / ArcadeGiColumns)
            let y0 = cast(u32, row * image.height / ArcadeGiRows)
            let x1 = cast(u32, (column + 1) * image.width / ArcadeGiColumns)
            let y1 = cast(u32, (row + 1) * image.height / ArcadeGiRows)
            var sum: Vector3
            for y in y0 until y1
            {
                for x in x0 until x1
                {
                    let color = image.pixelColor(x, y)
                    sum += Vector3{cast(f32, color.r), cast(f32, color.g), cast(f32, color.b)}
                }
            }

            result[row * ArcadeGiColumns + column] = sum / cast(f32, (x1 - x0) * (y1 - y0))
        }
    }

    return result
}

func arcadeGiDistance(a, b: *const ArcadeGiReading)->f32
{
    var error: f32
    for value, index in deref a
    {
        let delta = value - (deref b)[index]
        error += abs(delta.x) + abs(delta.y) + abs(delta.z)
    }

    return error / (3 * ArcadeGiColumns * ArcadeGiRows)
}

// The diffuse gather warms up from a cold probe volume and keeps its settled light across
// consecutive scale changes, including two returns to the output resolution.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice({shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    if not gpu.features().rayQuery or
       not GlobalIllumination.isSupported(gpu) or
       not Upscaler.supports(gpu.features())
    {
        return
    }

    let scene = expect Scene.load(testFixturePath("arcade-glow.glb"))
    var camera: OrbitCamera
    Swag.require(camera.fitScene(ref scene, 0))
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .High})
    renderer.settings.targetFps             = 0     // Force each scale without following the clock.
    renderer.settings.resolution.minScale   = 0.5
    renderer.settings.autoExposure.enabled  = false
    renderer.settings.screenSpace.debugView = .IndirectDiffuse
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 320, height: 188})
    defer gpu.destroyTarget(target)

    renderer.setRenderScale(1)
    const Checkpoints     = [4, 8, 16, 24, 32, 64]
    const WarmFrames      = 288
    const ReferenceFrames = 32
    var early:    [Checkpoints.count] ArcadeGiReading
    var settled:  ArcadeGiReading
    var previous: ArcadeGiReading
    var still:    f32
    for index in WarmFrames + ReferenceFrames
    {
        expect renderer.render(ref world, camera, target, {})
        let frame = index + 1
        for checkpoint, slot in Checkpoints where checkpoint == frame
        {
            early[slot] = arcadeGiReading(gpu, target)
        }

        if frame > WarmFrames
        {
            let reading = arcadeGiReading(gpu, target)
            for value, pixel in reading
            {
                settled[pixel] += value / ReferenceFrames
            }

            if frame > WarmFrames + 1
            {
                still += arcadeGiDistance(ref reading, ref previous) / (ReferenceFrames - 1)
            }

            previous = reading
        }
    }

    let cold = arcadeGiDistance(ref early[0], ref settled)
    Swag.check(cold > 1 and arcadeGiDistance(ref early[4], ref settled) < cold * 0.5,
               "the diffuse gather does not settle after a cold start")
    for checkpoint, slot in Checkpoints
    {
        Console.printf("arcade GI frame %: error %\n", checkpoint, arcadeGiDistance(ref early[slot], ref settled))
    }

    Console.printf("arcade GI still variation: %\n", still)
    for scale in [0.7_f32, 0.85, 0.5, 1, 0.7, 1]
    {
        let previousWidth = renderer.temporal.width
        renderer.setRenderScale(scale)
        expect renderer.render(ref world, camera, target, {})
        Swag.require(renderer.temporal.width != previousWidth and renderer.temporal.outputValid)
        let reading = arcadeGiReading(gpu, target)
        let change  = arcadeGiDistance(ref reading, ref previous)
        Console.printf("arcade GI scale %: error %, change %\n", scale, arcadeGiDistance(ref reading, ref settled), change)
        Swag.check(change < Math.max(1.0, 3 * still), "changing render scale caused a jump in diffuse lighting")
        previous = reading
    }
}

// Share of the history image whose temporal pass kept more than two frames of samples.
func accumulatedScreenShare(gpu: IDevice, graph: *const RenderGraph, name: string)->f32
{
    for resource in graph.resources where resource.name == name and not resource.previous and resource.texture.isValid()
    {
        let state       = expect Prism.readTexture(gpu, {resource.texture})
        var accumulated = 0_u64
        for y in state.height
        {
            for x in state.width where texelAt(state, x, y).x > 2
            {
                accumulated += 1
            }
        }

        return cast(f32, accumulated) / (cast(f32, state.width) * state.height)
    }

    return 0
}

// Keep the lighting and output accumulation across render-scale changes at a fixed camera and
// output size, including a return to the native render size and the next scale down.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice({shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    if not gpu.features().rayQuery or
       not GlobalIllumination.isSupported(gpu) or
       not Upscaler.supports(gpu.features())
    {
        return
    }

    let scene = expect Scene.load(testFixturePath("arcade-glow.glb"))
    var camera: OrbitCamera
    Swag.require(camera.fitScene(ref scene, 0))
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .High})
    renderer.settings.targetFps            = 0     // Force each scale through the dynamic renderer without following the clock.
    renderer.settings.resolution.minScale  = 0.5
    renderer.settings.autoExposure.enabled = false
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 193, height: 145})
    defer gpu.destroyTarget(target)

    renderer.setRenderScale(0.75)
    for _ in 12
    {
        expect renderer.render(ref world, camera, target, {})
    }

    // The unified trace owns a single reflection history. The screen-only
    // path is checked separately below, after switching off scene traversal.
    let histories = ["gather history length", "ambient occlusion history length", "traced reflections history length", "upscale weights"]
    var warm: [4] f32
    for name, index in histories
    {
        warm[index] = accumulatedScreenShare(gpu, ref renderer.graph, name)
        Swag.require(warm[index] > 0, name)
    }

    for scale in [0.5_f32, 1, 0.85]
    {
        let previousWidth = renderer.temporal.width
        renderer.setRenderScale(scale)
        expect renderer.render(ref world, camera, target, {})
        Swag.require(renderer.temporal.width != previousWidth and renderer.temporal.outputValid)

        for name, index in histories
        {
            let accumulated = accumulatedScreenShare(gpu, ref renderer.graph, name)
            Swag.check(accumulated > warm[index] * 0.5, Format.toString("% at scale % retains a share of % (was %)", name, scale, accumulated, warm[index]))
        }
    }

    renderer.settings.tracedReflections.enabled = false
    for _ in 12
    {
        expect renderer.render(ref world, camera, target, {})
    }

    let screen = accumulatedScreenShare(gpu, ref renderer.graph, "reflection history length")
    Swag.require(screen > 0, "screen-only reflection history")
    for scale in [0.5_f32, 1, 0.85]
    {
        renderer.setRenderScale(scale)
        expect renderer.render(ref world, camera, target, {})
        Swag.check(accumulatedScreenShare(gpu, ref renderer.graph, "reflection history length") > screen * 0.5)
    }

    // With spatial upscaling, temporal AA still accumulates on the changing render grid.
    renderer.settings.resolution.upscaling = .Spatial
    for _ in 8
    {
        expect renderer.render(ref world, camera, target, {})
    }

    let before = accumulatedScreenShare(gpu, ref renderer.graph, "anti-aliasing samples")
    Swag.require(before > 0.5)
    for scale in [0.6_f32, 1]
    {
        renderer.setRenderScale(scale)
        expect renderer.render(ref world, camera, target, {})
        Swag.check(accumulatedScreenShare(gpu, ref renderer.graph, "anti-aliasing samples") > before * 0.5)
    }
}
