#global if #command == Swag.CompilerCommand.Test
#global private

using Core

const FullScreenVertex = """
    #version 450
    void main() { gl_Position = vec4(vec2((gl_VertexIndex << 1) & 2, gl_VertexIndex & 2) * 2.0 - 1.0, 0.0, 1.0); }
    """

// Copies texel for texel the first level of the texture into the target.
const FetchFragment = """
    #version 450
    uniform sampler2D image;
    out vec4 fragment;
    void main() { fragment = texelFetch(image, ivec2(gl_FragCoord.xy), 0); }
    """

// Each block format the device samples reads, texel for texel, what Pixel decodes from the same
// blocks: the FlightHelmet lenses texture transcoded to it, every level uploaded.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let features = gpu.features()

    let bytes = expect File.readAllBytes(testFixturePath("flighthelmet-lenses-basecolor.ktx2"))
    let samplerNames: [1] string = ["image"]
    let pipeline = expect gpu.createPipeline({shaders: {FullScreenVertex, FetchFragment}, samplers: samplerNames, cullMode: .None, depthTest: false})
    defer gpu.destroyPipeline(pipeline)
    let output = expect gpu.createTexture({width: 64, height: 64, format: .Rgba32Float, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(output)

    const Compressions: [3] TextureCompression = [.Bc7, .Astc4x4, .Etc2]
    for compression in Compressions
    {
        var options: Pixel.DecodeOptions
        var format: TextureFormat
        switch compression
        {
        case .Bc7:
            options.transcodeTarget = .BC7
            format = .Bc7
        case .Astc4x4:
            options.transcodeTarget = .ASTC4x4
            format = .Astc4x4
        default:
            options.transcodeTarget = .ETC2
            format = .Etc2Rgb
        }

        if not features.samplesFormat(format)
        {
            continue
        }

        let reader = expect Pixel.ImageReader.decode("lenses.ktx2", bytes.toSlice(), options)
        var blocks: Array!{u8}
        for level in reader.info.frames.count
        {
            let source = expect reader.readCompressedTexture(cast(u32, level))
            Swag.require(source.isTopDown())
            blocks.add(source.data())
        }

        let expected = expect (expect reader.readCompressedTexture(0)).decode()
        let texture  = expect gpu.createTexture({width: 64, height: 64, format: format, levels: 7}, blocks.toSlice())
        defer gpu.destroyTexture(texture)

        var commands: CommandList
        commands.beginTexturePass({output}, {})
        commands.setPipeline(pipeline)
        commands.setTexture(0, texture)
        commands.draw(3)
        commands.endPass()
        expect gpu.submit(ref commands)
        let actual = (expect gpu.readTexture({output})).convertedTo(.RGBA8)

        // ASTC decoders may round its 16-bit interpolation either way to 8 bits.
        for y in 64
        {
            for x in 64
            {
                let a = actual.pixelColor(x, y)
                let e = expected.pixelColor(x, y)
                Swag.require(Math.abs(cast(s32, a.r) - e.r) <= 1 and Math.abs(cast(s32, a.g) - e.g) <= 1)
                Swag.require(Math.abs(cast(s32, a.b) - e.b) <= 1 and Math.abs(cast(s32, a.a) - e.a) <= 1)
            }
        }
    }
}
