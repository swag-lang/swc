#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, 8, 8)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()
    gpu.begin(context)
    defer gpu.end()

    let native: Gpu.IDevice = device
    let supportsBc = native.features().bcTextures
    let compressedRenderer: ICompressedTextureRenderer = ref renderer

    // Four BC6H blocks that differ, so a row order error changes the picture.
    const Block: [16] u8 = [0x03, 0xD0, 0x9B, 0x66, 0x31, 0xFC, 0xC7, 0x92,
                            0x5D, 0x28, 0xF3, 0xBE, 0x89, 0x54, 0x1F, 0xEA]
    for variant in 2_u32
    {
        var blocks: Array!{u8}
        for block in 4
        {
            blocks.add(Block)
            blocks[block * 16 + 2] = cast #wrap(u8, Block[2] + block * 53)
            blocks[block * 16 + 9] = cast #wrap(u8, Block[9] + block * 29)
        }

        let file   = topDownBlocksDds(0, 8, 8, blocks.toSlice(), dxgi: 95 + variant)
        var reader = expect ImageReader.decode("hdr.dds", file.toSlice())
        var source = expect reader.readCompressedTexture(0)
        reader.close()
        Swag.require(source.isTopDown())

        let direct = compressedRenderer.addCompressedImage(cast(*const CompressedTextureSource, ref source))
        Swag.require(not direct.isValid(), "BC6H blocks were uploaded without encoding their light")

        var texture = expect source.upload(gpu)
        let decoded = expect source.decode()
        let shown   = decoded.convertedTo(.RGBA8)
        let pixels  = gpu.readTexturePixels(texture, .RGBA8)
        Swag.require(texture.pixelFormat == .RGBA8 and Slice.equals(pixels.toSlice(), shown.pixels.toSlice()), "BC6H texture did not read back as its encoded image")

        let expected = expect drawDecodedBlocks(ref source)
        let actual   = expect drawTopDownTexture(gpu, texture, 8, 8)
        gpu.removeTexture(ref texture)
        Testing.assertRenderersAgree(ref expected, ref actual, "compressed.texture.bc6h.top-down.cpu-vulkan")
    }

    // Solid red, green, blue and white BC1 blocks decode exactly on every driver.
    var blocks: Array!{u8}
    for color in [0xF800_u16, 0x07E0, 0x001F, 0xFFFF]
    {
        blocks.add([cast(u8, color & 0xFF), cast(u8, color >> 8), 0, 0, 0, 0, 0, 0])
    }

    let file   = topDownBlocksDds(0x31545844, 8, 6, blocks.toSlice())
    var reader = expect ImageReader.decode("partial.dds", file.toSlice())
    var source = expect reader.readCompressedTexture(0)
    reader.close()
    Swag.require(source.isTopDown() and source.hasAlpha)

    var direct = compressedRenderer.addCompressedImage(cast(*const CompressedTextureSource, ref source))
    Swag.require(direct.isValid() == supportsBc, "BC1 upload capability did not match the backend format support")
    if direct.isValid()
    {
        let decoded = expect source.decode()
        let pixels  = gpu.readTexturePixels(direct, .RGBA8)
        Swag.require(Slice.equals(pixels.toSlice(), decoded.pixels.toSlice()), "top-down BC1 texture did not read back as its decoded image")

        let expected = expect drawDecodedBlocks(ref source)
        let actual   = expect drawTopDownTexture(gpu, direct, 8, 6)
        gpu.removeTexture(ref direct)
        Swag.require(Slice.equals(actual.pixels.toSlice(), expected.convertedTo(actual.pixelFormat).pixels.toSlice()), "top-down BC1 texture did not draw as its decoded image")
    }

    Swag.require(device.stats().validationMessages == 0)
}
