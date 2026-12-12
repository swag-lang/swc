#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

const Width  = 96_u32
const Height = 64_u32

// Frames each image accumulates: enough for the jitter sequence of an upscale by two, twice.
const Frames = 64

// Returns a fence of narrow light bars before a dark wall, slanted away from the camera, and a
// sphere in front of it: bars and gaps a few texels wide at half the target's size, whose edges
// only the accumulated jitter places.
func fenceScene()->Scene
{
    var result: #returntype
    result.materials.add(lambertian({0.9, 0.85, 0.7}))
    result.materials.add(lambertian({0.05, 0.08, 0.12}))
    result.materials.add(lambertian({0.2, 0.5, 0.9}))

    var bars = primitiveOf(0)
    for bar in 12
    {
        let x = -1 + cast(f32, bar) * 0.17
        addQuad(ref bars, {x, -0.7, x * 0.4}, {0.07, 0, 0.028}, {0, 1.4, 0})
    }

    var wall = primitiveOf(1)
    addQuad(ref wall, {-1.2, -0.9, -0.98}, {2.4, 0, 0.96}, {0, 1.8, 0})

    var sphere = primitiveOf(2)
    addSphere(ref sphere, 0.25, 16)
    for ref position in sphere.positions
    {
        deref position += {0.3, -0.2, 0.6}
    }

    var primitives: Array!{Primitive}
    primitives.add(#move bars)
    primitives.add(#move wall)
    primitives.add(#move sphere)
    placeMesh(ref result, #move primitives)
    return result
}

// Returns the mean distance between the channels of two images of the same size, from 0 to 255.
func meanDistance(a, b: *const Pixel.Image)->f32
{
    var total: f64
    for y in a.height
    {
        for x in a.width
        {
            let p = a.pixelColor(x, y)
            let q = b.pixelColor(x, y)
            total += Math.abs(cast(s32, p.r) - q.r) + Math.abs(cast(s32, p.g) - q.g) + Math.abs(cast(s32, p.b) - q.b)
        }
    }

    return cast(f32, total / (a.width * a.height * 3))
}

// The fence uploaded to a renderer, and the camera that frames it.
struct Fence
{
    scene:  Scene
    world:  RenderWorld
    camera: OrbitCamera
}

// Uploads the fence to `renderer`, framed close enough that the bars fill the target.
func uploadFence(renderer: *Renderer)->Fence
{
    var result = Fence{scene: fenceScene()}
    expect renderer.upload(ref result.scene)
    result.world.extract(ref result.scene)
    result.camera.yaw   = Angle.fromDegrees(-15)
    result.camera.pitch = Angle.fromDegrees(5)
    result.camera.fit(result.scene.bounds())
    result.camera.distance *= 0.55
    return result
}

// Renders `frames` frames of `fence` with `renderer` and returns the last.
func drawFence(gpu: IDevice, renderer: *Renderer, fence: *const Fence, frames: u32)->Pixel.Image
{
    let target = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(target)
    for frames
    {
        expect renderer.render(ref fence.world, fence.camera, target, {0, 0, 0, 1})
    }

    return expect gpu.readTarget(target)
}

// Uploads the fence to `renderer`, renders `frames` frames of it and returns the last.
func renderFence(gpu: IDevice, renderer: *Renderer, frames: u32)->Pixel.Image
{
    let fence = uploadFence(renderer)
    return drawFence(gpu, renderer, ref fence, frames)
}

// A renderer that resolves frames over time, with the screen-space passes that give their motion
// and nothing else they compute, and `resolution`.
func upscalingRenderer(gpu: IDevice, resolution: ResolutionSettings)->Renderer
{
    var result = studioRenderer(gpu)
    with ref result.settings
    {
        .samples = 1
        .screenSpace.enabled              = true
        .screenSpace.occlusion.enabled    = false
        .screenSpace.reflections.enabled  = false
        .screenSpace.diffuse.enabled      = false
        .screenSpace.antiAliasing.enabled = true
        .resolution                       = resolution
    }

    return result
}

// A still frame rendered at half the target's width and height and upscaled temporally converges
// near the frame anti-aliased at the target's size, much nearer than the same frame upscaled from
// one image: the jitter of the upscale puts samples near every output pixel over the frames, and
// the history keeps them. Sharpening moves the result a little and keeps it near.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not Upscaler.supports(gpu.features())
    {
        return
    }

    var native = upscalingRenderer(gpu, {})
    let reference = renderFence(gpu, ref native, Frames)

    var temporal = upscalingRenderer(gpu, {maxScale: 0.5, minScale: 0.25})
    let upscaled = renderFence(gpu, ref temporal, Frames)
    Swag.require(temporal.renderScale() == 0.5 and temporal.temporal.width == Width / 2)

    var spatial = upscalingRenderer(gpu, {maxScale: 0.5, minScale: 0.25, upscaling: .Spatial})
    let single = renderFence(gpu, ref spatial, Frames)

    var sharpened = upscalingRenderer(gpu, {maxScale: 0.5, minScale: 0.25, sharpness: 0.5})
    let sharp = renderFence(gpu, ref sharpened, Frames)

    let temporalError = meanDistance(ref upscaled, ref reference)
    let spatialError  = meanDistance(ref single, ref reference)
    let sharpError    = meanDistance(ref sharp, ref reference)
    Swag.require(temporalError < 6, "the temporal upscale does not converge near the native frame")
    Swag.require(temporalError < spatialError * 0.75, "the temporal upscale recovers no more detail than the spatial one")
    Swag.require(sharpError < 8 and meanDistance(ref sharp, ref upscaled) > 0.05)
}

// The render scale can change from frame to frame: the scene passes resize, the history at the
// output size carries on, and the frames after the change stay near the native frame.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not Upscaler.supports(gpu.features())
    {
        return
    }

    var native = upscalingRenderer(gpu, {})
    let reference = renderFence(gpu, ref native, Frames)

    var moving = upscalingRenderer(gpu, {maxScale: 1, minScale: 0.25})
    let fence  = uploadFence(ref moving)
    let scales: [4] f32 = [0.5, 0.75, 0.6, 0.8]
    var image: Pixel.Image
    for scale in scales
    {
        moving.setRenderScale(scale)
        image = drawFence(gpu, ref moving, ref fence, 16)
        Swag.require(moving.temporal.outputValid, "a change of the render scale keeps the upscaler's history")
    }

    Swag.require(meanDistance(ref image, ref reference) < 6)
}
