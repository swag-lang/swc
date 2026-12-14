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
    let features     = gpu.features()

    let bytes    = expect File.readAllBytes(testFixturePath("flighthelmet-lenses-basecolor.ktx2"))
    let samplerNames: [1] string = ["image"]
    let pipeline = expect gpu.createPipeline({shaders: {FullScreenVertex, FetchFragment}, samplers: samplerNames, cullMode: .None, depthTest: false})
    defer gpu.destroyPipeline(pipeline)
    let output = expect gpu.createTexture({width: 64, height: 64, format: .Rgba32Float, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(output)

    const Compressions: [3] TextureCompression = [.Bc7, .Astc4x4, .Etc2]
    for compression in Compressions
    {
        var options: Pixel.DecodeOptions
        var format:  TextureFormat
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
        discard expect submitList(gpu, ref commands)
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

// Returns a 16 by 16 DDS file of pseudo-random blocks: legacy under `fourCc` with alpha pixels,
// or DX10 when `dxgi` is set.
func blocksDds(fourCc: u32, blockSize: u64, dxgi: u32)->Array!{u8}
{
    var header: [32] u32
    header[0]  = 0x20534444
    header[1]  = 124
    header[2]  = 0x00081007
    header[3]  = 16
    header[4]  = 16
    header[5]  = cast(u32, blockSize * 16)
    header[19] = 32
    header[20] = 5
    header[21] = dxgi ? 0x30315844 : fourCc
    header[27] = 0x1000

    var result: #returntype
    result.add(Swag.makeSlice(cast([*] const u8, header.buffer), 128))
    if dxgi
    {
        let dx10: [5] u32 = [dxgi, 3, 0, 1, 0]
        result.add(Swag.makeSlice(cast([*] const u8, dx10.buffer), 20))
    }

    var state = 0x9E3779B9_u32
    for blockSize * 16
    {
        state = state * #wrap 1664525 + #wrap 1013904223
        result.add(cast(u8, state >> 24))
    }

    return result
}

// Each BC1 to BC6H format the device samples reads, texel for texel, what Pixel decodes from the
// same blocks. BC4 reads as red alone, and BC6H as the same half floats.
#[Swag.TestTag("integration.renderer.vulkan")]
#[Swag.Safety(.Overflow, false)]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let features     = gpu.features()

    let samplerNames: [1] string = ["image"]
    let pipeline = expect gpu.createPipeline({shaders: {FullScreenVertex, FetchFragment}, samplers: samplerNames, cullMode: .None, depthTest: false})
    defer gpu.destroyPipeline(pipeline)
    let output = expect gpu.createTexture({width: 16, height: 16, format: .Rgba32Float, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(output)

    const Formats: [7] TextureFormat = [.Bc1, .Bc2, .Bc3, .Bc4, .Bc5, .Bc6hUfloat, .Bc6hSfloat]
    const Codes:   [7] u32 = [0x31545844, 0x33545844, 0x35545844, 0x31495441, 0x32495441, 0, 0]
    const Dxgi:    [7] u32 = [0, 0, 0, 0, 0, 95, 96]
    for index in 7
    {
        let format = Formats[index]
        if not features.samplesFormat(format)
        {
            continue
        }

        let file   = blocksDds(Codes[index], format.bytesPerBlock(), Dxgi[index])
        let reader = expect Pixel.ImageReader.decode("blocks.dds", file.toSlice())
        var source = expect reader.readCompressedTexture(0)
        Swag.require(source.turnTopDown())
        let texture = expect gpu.createTexture({width: 16, height: 16, format: format, mipmaps: false}, source.data())
        defer gpu.destroyTexture(texture)

        var commands: CommandList
        commands.beginTexturePass({output}, {})
        commands.setPipeline(pipeline)
        commands.setTexture(0, texture)
        commands.draw(3)
        commands.endPass()
        discard expect submitList(gpu, ref commands)
        let actual   = expect gpu.readTexture({output})
        let expected = expect source.decode()

        if format == .Bc6hUfloat or format == .Bc6hSfloat
        {
            let decoded = expected.convertedTo(.RGBAF32)
            Swag.require(actual.pixelFormat == .RGBAF32 and decoded.pixelFormat == .RGBAF32)
            let a = assume cast([*] const f32, actual.pixels.buffer)
            let e = assume cast([*] const f32, decoded.pixels.buffer)
            for i in 16 * 16
            {
                Swag.require(a[i * 4] == e[i * 4] and
                             a[i * 4 + 1] == e[i * 4 + 1] and
                             a[i * 4 + 2] == e[i * 4 + 2],
                             "BC6H texel differs from its decoded image")
            }

            continue
        }

        // Decoders round the interpolated values of BC3 alpha, BC4 and BC5 differently: Pixel
        // truncates as bcdec does, a driver may round either way, up to two levels apart.
        let colors = actual.convertedTo(.RGBA8)
        for y in 16
        {
            for x in 16
            {
                let a = colors.pixelColor(x, y)
                let e = expected.pixelColor(x, y)
                Swag.require(Math.abs(cast(s32, a.r) - e.r) <= 2, "BC texel differs from its decoded image")
                if format == .Bc4
                {
                    Swag.require(a.g == 0 and a.b == 0 and a.a == 255)
                    continue
                }

                Swag.require(Math.abs(cast(s32, a.g) - e.g) <= 2 and
                             Math.abs(cast(s32, a.b) - e.b) <= 2 and
                             Math.abs(cast(s32, a.a) - e.a) <= 2,
                             "BC texel differs from its decoded image")
            }
        }
    }
}

// The encoded blocks sample in the correct orientation on Vulkan, including partial edge blocks.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Width  = 9
    const Height = 7
    var image  = Pixel.Image.create(Width, Height, .RGBA8)
    let pixels = image.pixels.storage()
    for y in Height
    {
        for x in Width
        {
            let at    = (y * Width + x) * 4
            let alpha = y >= 3 ? 255_u8 : 0_u8
            let red   = cast(u8, 24 + 20 * x + (alpha & 1))
            pixels[at]     = red
            pixels[at + 1] = red
            pixels[at + 2] = red
            pixels[at + 3] = alpha
        }
    }

    var encoder = VulkanBc7Encoder{validation: true}
    let blocks  = encoder.tryEncode(image)
    Swag.require(blocks.count == TextureFormat.Bc7.byteCount(Width, Height))
    let gpu: IDevice = unwrap encoder.device
    let texture      = expect gpu.createTexture({width: Width, height: Height, format: .Bc7, mipmaps: false}, blocks.toSlice())
    defer gpu.destroyTexture(texture)
    let output = expect gpu.createTexture({width: Width, height: Height, format: .Rgba32Float, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(output)
    let samplers: [1] string = ["image"]
    let pipeline = expect gpu.createPipeline({shaders: {FullScreenVertex, FetchFragment}, samplers: samplers, cullMode: .None, depthTest: false})
    defer gpu.destroyPipeline(pipeline)

    var commands: CommandList
    commands.beginTexturePass({output}, {})
    commands.setPipeline(pipeline)
    commands.setTexture(0, texture)
    commands.draw(3)
    commands.endPass()
    discard expect submitList(gpu, ref commands)
    let actual = (expect gpu.readTexture({output})).convertedTo(.RGBA8)
    for y in Height
    {
        for x in Width
        {
            let a = actual.pixelColor(x, y)
            let e = image.pixelColor(x, y)
            Swag.require(Math.abs(cast(s32, a.r) - e.r) <= 5 and a.a == e.a)
        }
    }

    Swag.require(encoder.device.stats().validationMessages == 0)
}
