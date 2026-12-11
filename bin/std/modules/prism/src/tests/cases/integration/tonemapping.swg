#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Khronos PBR Neutral, as its reference implementation computes it.
func pbrNeutral(color: Vector3)->Vector3
{
    let startCompression: f32 = 0.8 - 0.04
    let desaturation: f32     = 0.15

    let x      = Math.min(color.x, Math.min(color.y, color.z))
    let offset = x < 0.08 ? x - 6.25 * x * x : 0.04
    var result = color - Vector3{offset, offset, offset}

    let peak = Math.max(result.x, Math.max(result.y, result.z))
    if peak < startCompression
    {
        return result
    }

    let d       = 1 - startCompression
    let newPeak = 1 - d * d / (peak + d - startCompression)
    result = result * (newPeak / peak)

    let g = 1 - 1 / (desaturation * (peak - newPeak) + 1)
    return result * (1 - g) + Vector3{newPeak, newPeak, newPeak} * g
}

// The ACES fit of Stephen Hill, with its matrices written row by row.
func aces(color: Vector3)->Vector3
{
    func fit(x: f32)->f32 => (x * (x + 0.0245786) - 0.000090537) / (x * (0.983729 * x + 0.4329510) + 0.238081)

    let v = Vector3{0.59719 * color.x + 0.35458 * color.y + 0.04823 * color.z,
                    0.07600 * color.x + 0.90834 * color.y + 0.01566 * color.z,
                    0.02840 * color.x + 0.13383 * color.y + 0.83777 * color.z}
    let f = Vector3{fit(v.x), fit(v.y), fit(v.z)}
    return {Math.clamp(1.60475 * f.x - 0.53108 * f.y - 0.07367 * f.z, 0, 1),
            Math.clamp(-0.10208 * f.x + 1.10813 * f.y - 0.00605 * f.z, 0, 1),
            Math.clamp(-0.00327 * f.x - 0.07276 * f.y + 1.07602 * f.z, 0, 1)}
}

// Returns the 8-bit sRGB code of the linear value `x`.
func encode(x: f32)->s32
{
    let clamped = Math.clamp(x, 0, 1)
    let encoded = clamped <= 0.0031308 ? clamped * 12.92 : 1.055 * Math.pow(clamped, 1 / 2.4) - 0.055
    return cast(s32, encoded * 255 + 0.5)
}

// A pass that clears its scene color to one value.
struct FillPass
{
    resource: GraphResource
    color:    Vector4
}

impl IRenderPass for FillPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList)
    {
        commands.beginPass(graph.target(.resource), .color)
        commands.endPass()
    }
}

// The output pass maps a uniform HDR scene color with each tone mapper as the reference formulas
// do, encodes it as sRGB, and shows the background where nothing covers the scene color.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    let device = expect OglDevice.open()
    defer OglDevice.close(device)
    let gpu: IDevice = device

    var renderer = expect Renderer.create(gpu)
    let display  = expect gpu.createTarget({width: 4, height: 4})
    defer gpu.destroyTarget(display)
    var graph: RenderGraph
    defer graph.release(gpu)

    // Draws the scene color `color` through the output pass and returns the displayed pixel.
    func show(graph: *RenderGraph, gpu: IDevice, pipeline: PipelineHandle, display: TargetHandle, color: Vector4, mapper: ToneMapper)->Pixel.Color
    {
        graph.begin()
        let scene  = graph.createTarget("scene", {width: 4, height: 4, format: .Rgba16Float, sampled: true})
        let shown  = graph.importTarget("display", display)
        var fill   = FillPass{scene, color}
        var output = ToneMapPass{pipeline: pipeline, sceneColor: scene, display: shown}
        output.uniforms.background = {0.25, 0.5, 0.75, 1}
        output.uniforms.toneMapper = cast(s32, mapper)
        graph.write(graph.addPass("fill"), scene)
        let mapped = graph.addPass("output")
        graph.read(mapped, scene)
        graph.write(mapped, shown)

        let recorders: [2] IRenderPass = [ref fill, ref output]
        expect graph.execute(gpu, recorders)
        let image = expect gpu.readTarget(display)
        return image.pixelColor(1, 1)
    }

    // Requires each channel of `actual` within two codes of the encoded `expected`.
    func requireShown(actual: Pixel.Color, expected: Vector3)
    {
        Swag.require(Math.abs(cast(s32, actual.r) - encode(expected.x)) <= 2)
        Swag.require(Math.abs(cast(s32, actual.g) - encode(expected.y)) <= 2)
        Swag.require(Math.abs(cast(s32, actual.b) - encode(expected.z)) <= 2)
    }

    let colors: [4] Vector3 = [{0.02, 0.03, 0.05}, {0.2, 0.5, 0.7}, {1.5, 0.8, 0.3}, {6, 3, 0.5}]
    for color in colors
    {
        let hdr = Vector4{color.x, color.y, color.z, 1}
        requireShown(show(ref graph, gpu, renderer.toneMapPipeline, display, hdr, .PbrNeutral), pbrNeutral(color))
        requireShown(show(ref graph, gpu, renderer.toneMapPipeline, display, hdr, .Aces), aces(color))
        requireShown(show(ref graph, gpu, renderer.toneMapPipeline, display, hdr, .Clamp), color)
    }

    // Nothing covers the scene color: the background shows as given.
    let empty = show(ref graph, gpu, renderer.toneMapPipeline, display, {0, 0, 0, 0}, .PbrNeutral)
    Swag.require(empty.r == 64 and empty.g == 128 and empty.b == 191)
}
