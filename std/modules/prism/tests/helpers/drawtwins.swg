#global internal

using Core, Core.Math

// Reads the depth of a target as a color.
private const ReadDepthFragment = """

    PRISM_PUSH_CONSTANTS { uint depth; } pc;
    layout(location = 0) out vec4 fragment;
    void main() { fragment = vec4(texelFetch(prismTexture2D(none, pc.depth, 1), ivec2(gl_FragCoord.xy), 0).x); }

    """

// How [[ShaderTwins.draw]] draws.
struct DrawTwin
{
    desc:     PipelineDesc     // The formats of its attachments are those of the target.
    vertices: u32     = 3
    width:    u32     = 16
    height:   u32     = 16
    clear:    Vector4 = {0.25, 0.5, 0.75, 1}
}

impl ShaderTwins
{
    // Draws with a pipeline in both languages into a target of its own, and compares its colors, its depth and every buffer.
    //
    // The colors are floats of 32 bits, unless the attachments of the pipeline ask for another format.
    mtd draw!{T}(twin: DrawTwin, push: T, place: func||(*T, [..] const u32))
    {
        let shaders = twin.desc.shaders
        for language in [ShaderLanguage.Glsl, .Swag]
        {
            let device = expect CpuDevice.open({cacheDirectory: testShaderDirectory(), checkShaders: true, shaderLanguage: language})
            defer CpuDevice.close(device)
            let gpu:      IDevice = device
            let readback: ITargetTexelReadback = device
            let isSwag = isSwagStage(shaders.text(.Fragment, language))
            Swag.require(isSwag == (language == .Swag), "the shader is not in the two languages")

            var desc = twin.desc
            if desc.attachments.color == .Rgba8
            {
                desc.attachments.color = .Rgba32Float
            }

            desc.attachments.samples = 1
            desc.attachments.depth   = true
            desc.pushConstantBytes   = cast(u32, #sizeof(T))
            let work      = .createWork(gpu)
            let target    = expect gpu.createTarget({width: twin.width, height: twin.height, format: desc.attachments.color, sampled: true, sampledDepth: true})
            var constants = push
            place(ref constants, work.tables.toSlice())
            var list: CommandList
            list.beginPass(target, twin.clear)
            list.setPipeline(expect gpu.createPipeline(desc))
            list.setPushConstants(constants)
            list.draw(twin.vertices)
            list.endPass()
            discard expect submitList(gpu, ref list)
            .keepTexels(expect readback.readTargetTexels(target), desc.attachments.color, isSwag)

            // The depth, through a pass that shows it.
            let depth = expect gpu.createTargetDepthDescriptor(target)
            let shown = expect gpu.createTarget({width: twin.width, height: twin.height, format: .R32Float})
            var show: CommandList
            show.beginPass(shown, {})
            show.setPipeline(expect gpu.createPipeline({shaders: {Renderer.FullScreenShader, ReadDepthFragment, name: "test.ReadDepth"},
                                                        cullMode: .None,
                                                        depthTest: false,
                                                        attachments: {color: .R32Float, samples: 1},
                                                        pushConstantBytes: 4}))
            show.setPushConstants(depth.index)
            show.draw(3)
            show.endPass()
            discard expect submitList(gpu, ref show)
            .keep(expect readback.readTargetTexels(shown), isSwag)
            for buffer, i in work.buffers
            {
                let mapped = expect gpu.mapBuffer(buffer)
                var bytes: Array!{u8}
                bytes.add(Swag.makeSlice(cast([*] const u8, mapped.buffer), .contents[i].count))
                .keep(#move bytes, isSwag)
            }
        }

        .compareRuns()
    }
}
