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
    var context        = expect gpu.createContext(null, 4, 4)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()
    gpu.begin(context)
    defer gpu.end()

    let native: Gpu.IDevice = device
    let supportsBc = native.features().bcTextures
    let compressedRenderer: ICompressedTextureRenderer = ref renderer
    for format in [CompressedTextureFormat.BC1, .BC2, .BC3, .BC4, .BC5]
    {
        let encoded = compressedDdsFixture(format)
        var reader  = expect ImageReader.decode("compressed.dds", nnBytes(encoded.toSlice()))
        var source  = expect reader.readCompressedTexture(0)
        reader.close()

        // A direct upload is accepted when this format and the source metadata are supported.
        // Every source also goes through upload() so the CPU fallback remains covered.
        var direct   = compressedRenderer.addCompressedImage(cast(*const CompressedTextureSource, ref source))
        let eligible = not source.isSrgb and
                       source.alphaMode == .Straight and
                       (source.format != .BC1 or source.hasAlpha) and
                       not source.sourceTopDown
        Swag.require(eligible, "BC fixture must exercise the direct-upload eligibility checks")
        Swag.require(direct.isValid() == (supportsBc and eligible), "BC texture upload capability did not match the backend format support")
        if direct.isValid()
        {
            gpu.removeTexture(ref direct)
        }

        var expectedImage = expect source.decode()
        var cpu:         RenderCpu
        let cpuRenderer: IRenderer = ref cpu
        cpuRenderer.init()
        var cpuTexture = cpuRenderer.addImage(#move expectedImage)
        let expected   = expect renderCompressedTexture(cpuRenderer, cpuTexture)
        cpuRenderer.removeTexture(ref cpuTexture)

        var texture = expect source.upload(gpu)
        Swag.require(texture.isValid())
        let actual = expect renderCompressedTexture(gpu, texture)
        gpu.removeTexture(ref texture)

        // BC endpoint interpolation and framebuffer conversion can round by a few channel levels
        // across hardware; the shared parity check allows that without accepting changed texel rows.
        Testing.assertRenderersAgree(ref expected, ref actual, "compressed.texture.cpu-vulkan")
    }

    var bc7Bytes = expect File.readAllBytes(getTestFixturePath("bc7-srgb-clipped.ktx2"))
    Swag.require(deref cast(*const u32, bc7Bytes.storage() + 12) == 146 and bc7Bytes.storage()[168] == 'd')
    deref cast(*u32, bc7Bytes.storage() + 12) = 145
    bc7Bytes.storage()[168] = 'u'
    var bc7Reader       = expect ImageReader.decode("bc7-linear-bottom-up.ktx2", nnBytes(bc7Bytes.toSlice()))
    var bc7SourceLinear = expect bc7Reader.readCompressedTexture(0)
    bc7Reader.close()
    var bc7Direct   = compressedRenderer.addCompressedImage(cast(*const CompressedTextureSource, ref bc7SourceLinear))
    let bc7Eligible = not bc7SourceLinear.isSrgb and
                      bc7SourceLinear.alphaMode == .Straight and
                      not bc7SourceLinear.sourceTopDown
    Swag.require(bc7Eligible, "BC7 fixture must exercise the direct-upload eligibility checks")
    Swag.require(bc7Direct.isValid() == (supportsBc and bc7Eligible), "BC7 upload capability did not match the backend format support")
    if bc7Direct.isValid()
    {
        gpu.removeTexture(ref bc7Direct)
    }

    var bc7ExpectedImage = expect bc7SourceLinear.decode()
    var bc7Cpu:         RenderCpu
    let bc7CpuRenderer: IRenderer = ref bc7Cpu
    bc7CpuRenderer.init()
    var bc7CpuTexture = bc7CpuRenderer.addImage(#move bc7ExpectedImage)
    let bc7Expected   = expect renderCompressedTexture(bc7CpuRenderer, bc7CpuTexture)
    bc7CpuRenderer.removeTexture(ref bc7CpuTexture)
    var bc7Texture = expect bc7SourceLinear.upload(gpu)
    Swag.require(bc7Texture.isValid() and bc7Texture.width == 13 and bc7Texture.height == 7)
    let bc7Actual = expect renderCompressedTexture(gpu, bc7Texture)
    gpu.removeTexture(ref bc7Texture)
    Testing.assertRenderersAgree(ref bc7Expected, ref bc7Actual, "compressed.texture.bc7.cpu-vulkan")

    var bc7SrgbReader = expect ImageReader.load(getTestFixturePath("bc7-srgb-clipped.ktx2"))
    var bc7Source     = expect bc7SrgbReader.readCompressedTexture(0)
    bc7SrgbReader.close()
    var bc7SrgbDirect = compressedRenderer.addCompressedImage(cast(*const CompressedTextureSource, ref bc7Source))
    Swag.require(not bc7SrgbDirect.isValid(), "BC7 must use the decoded-image upload fallback")
    var bc7SrgbTexture = expect bc7Source.upload(gpu)
    Swag.require(bc7SrgbTexture.width == 13 and bc7SrgbTexture.height == 7)
    gpu.removeTexture(ref bc7SrgbTexture)
    Swag.require(device.stats().validationMessages == 0)
}
