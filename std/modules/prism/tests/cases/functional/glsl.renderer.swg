#global private

using Core

// A shader of the renderer, with the prelude of the device before it.
struct RendererShader
{
    stage: Vulkan.Shader.Stage
    text:  String
}

// The shaders the renderer ships compile: those of its fixed passes, which the device compiles and
// reads as the renderer is created, then the material shaders of every pass and alpha mode, with
// each property of a material or of a primitive alone.
#test
{
    const Properties = ShaderKey.PassShift
    let passes: [?] ShadingPass = [.Depth, .Opaque, .Transparent, .Shadow, .GBuffer, .ShadowFilter, .Picking, .TransmissionDepth, .AlphaCapture, .Visibility, .VisibilityResolve]
    let directory = makeTestPath("glsl-renderer")
    defer catch Directory.delete(directory, recurse: true)
    let device = expect CpuDevice.open({cacheDirectory: directory.toString()})
    defer CpuDevice.close(device)

    var renderer = expect Prism.Renderer.create(device, {quality: .Reference, brdfTableSize: 64, brdfTableSamples: 128, cook: {enabled: false}})
    Swag.require(device.stats().shaderCompiles != 0)
    let prelude = Format.toString("#version 450\n%\n", VulkanPrelude)
    var shaders: Array!{RendererShader}
    var known:   HashSet!{String}
    for pass in passes
    {
        for alpha in 3_u64
        {
            for property in Properties + 1
            {
                // The last turn draws a plain material.
                let bits = property < Properties ? 1_u64 << property : 0
                let key  = ShaderKey.forPass(bits | alpha << ShaderKey.AlphaShift, pass, false, false)
                if pass == .AlphaCapture and (key.features() & .Transmission)
                {
                    // Transmissive surfaces are drawn apart from the alpha layers.
                    continue
                }

                let texts = renderer.forwardShaders(key)
                let stages: [2] RendererShader = [{.Vertex, texts.vertex}, {.Fragment, texts.fragment}]
                for shader in stages where not shader.text.isEmpty()
                {
                    if known.contains(shader.text)
                    {
                        continue
                    }

                    known.add(shader.text)
                    shaders.add({shader.stage, vulkanSource(shader.text, prelude)})
                }
            }
        }
    }

    Swag.require(shaders.count > passes.count * 2)
    var failures: Array!{String}
    failures.resize(shaders.count)
    parallel for |ref shaders, ref failures| index in shaders.count
    {
        var compiler: Vulkan.Shader.Compiler
        let source:   Vulkan.Shader.Source = {text: shaders[index].text, stage: shaders[index].stage, fileName: "renderer"}
        discard catch compiler.compile(source) as error
        {
            failures[index] = Errors.message(error)
        }
    }

    for failure in failures
    {
        Swag.require(failure.isEmpty(), failure.toString())
    }
}
