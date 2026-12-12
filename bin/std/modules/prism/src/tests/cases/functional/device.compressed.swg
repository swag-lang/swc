#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// Block formats count their bytes by four-by-four blocks, partial ones included, and have an sRGB
// variant; shaders never store them.
#test
{
    Swag.require(TextureFormat.Bc7.bytesPerBlock() == 16 and TextureFormat.Astc4x4Srgb.bytesPerBlock() == 16)
    Swag.require(TextureFormat.Etc2Rgb.bytesPerBlock() == 8 and TextureFormat.Etc2Rgba.bytesPerBlock() == 16)
    Swag.require(TextureFormat.Rgba8.bytesPerBlock() == 0 and TextureFormat.Bc7.bytesPerTexel() == 0)
    Swag.require(TextureFormat.Etc2RgbaSrgb.isCompressed() and not TextureFormat.Rgba16Float.isCompressed())
    Swag.require(TextureFormat.Bc7.byteCount(5, 3) == 32 and TextureFormat.Etc2Rgb.byteCount(4, 4) == 8)
    Swag.require(TextureFormat.Astc4x4.byteCount(1, 1) == 16 and TextureFormat.Rgba8.byteCount(3, 2) == 24)
    Swag.require(TextureFormat.Bc7.srgbVariant() == .Bc7Srgb and TextureFormat.Astc4x4.srgbVariant() == .Astc4x4Srgb)
    Swag.require(TextureFormat.Etc2Rgb.srgbVariant() == .Etc2RgbSrgb and TextureFormat.Etc2Rgba.srgbVariant() == .Etc2RgbaSrgb)
    Swag.require(TextureFormat.Rgba8.srgbVariant() == .Rgba8Srgb and TextureFormat.R8.srgbVariant() == .R8)
    Swag.require(not TextureFormat.Bc7.supportsStorage() and not TextureFormat.Etc2Rgb.supportsStorage())
}

// A device samples a block format with its feature, and transcoded textures prefer BC7, then
// ASTC, then ETC2.
#test
{
    var features: DeviceFeatures
    Swag.require(features.samplesFormat(.Rgba8) and not features.samplesFormat(.Bc7))
    Swag.require(features.preferredTextureCompression() == .None)
    features.etc2Textures = true
    Swag.require(features.samplesFormat(.Etc2RgbSrgb) and not features.samplesFormat(.Astc4x4))
    Swag.require(features.preferredTextureCompression() == .Etc2)
    features.astcTextures = true
    Swag.require(features.preferredTextureCompression() == .Astc4x4)
    features.bc7Textures = true
    Swag.require(features.samplesFormat(.Bc7Srgb) and features.preferredTextureCompression() == .Bc7)
}

// A block-compressed texture takes every level at creation, as blocks, and one level at a time
// afterwards; it is never read back, and a device without its feature refuses it.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device

    // 7x5 texels: 2x2 blocks, then 1x1 block for 3x2 and 1x1 texels.
    var blocks: Array!{u8}
    blocks.resize(64 + 16 + 16)
    let texture = expect gpu.createTexture({width: 7, height: 5, format: .Bc7Srgb}, blocks.toSlice())
    Swag.require(device.textures.back().desc.levels == 3)
    expect gpu.writeTexture({texture: texture, level: 1}, blocks.toSlice()[0 until 16])

    var error: Swag.Error
    discard catch gpu.readTexture({texture: texture}) into error
    Swag.require(error.value() is Errors.BadParameterError)

    device.featureSet.astcTextures = false
    discard catch gpu.createTexture({width: 4, height: 4, format: .Astc4x4, mipmaps: false}, blocks.toSlice()[0 until 16]) into error
    Swag.require(error.value() != null)
}

// Returns a glTF document whose base color is the FlightHelmet lenses KTX2 texture.
func basisuDocument()->String
{
    let ktx2 = expect File.readAllBytes(testFixturePath("flighthelmet-lenses-basecolor.ktx2"))
    var json: String = #raw """{"asset": {"version": "2.0"}, "extensionsUsed": ["KHR_texture_basisu"], "extensionsRequired": ["KHR_texture_basisu"],
"buffers": [{"uri": "data:application/octet-stream;base64,BUFFER", "byteLength": SIZE}],
"bufferViews": [{"buffer": 0, "byteLength": SIZE}],
"images": [{"bufferView": 0, "mimeType": "image/ktx2"}],
"textures": [{"extensions": {"KHR_texture_basisu": {"source": 0}}}],
"materials": [{"pbrMetallicRoughness": {"baseColorTexture": {"index": 0}}}]}"""
    json.replace("BUFFER", Base64.encode(ktx2.toSlice()))
    json.replace("SIZE", Format.toString("%", ktx2.count))
    return json
}

// A universal texture keeps, beside its decoded image, every level transcoded to the block format
// the import options name, first row at the top.
#test
{
    let json = basisuDocument()
    let none = expect Scene.decode(json, "")
    Swag.require(none.images[0].width == 64 and none.compressedImages[0].levels == 0)

    let bc7 = expect Scene.decode(json, "", options: {textureCompression: .Bc7})
    let blocks = ref bc7.compressedImages[0]
    Swag.require(blocks.format == .Bc7 and blocks.width == 64 and blocks.height == 64 and blocks.levels == 7)
    Swag.require(blocks.blocks.count == 4096 + 1024 + 256 + 64 + 16 * 3)
    Swag.require(bc7.images[0].width == 64)

    let astc = expect Scene.decode(json, "", options: {textureCompression: .Astc4x4})
    Swag.require(astc.compressedImages[0].format == .Astc4x4 and astc.compressedImages[0].levels == 7)
    let etc2 = expect Scene.decode(json, "", options: {textureCompression: .Etc2})
    Swag.require(etc2.compressedImages[0].format == .Etc2Rgb and etc2.compressedImages[0].blocks.count == 2048 + 512 + 128 + 32 + 8 * 3)
}

// The renderer uploads the blocks, every level, where the device samples their format, through
// the sRGB variant for a color, and the decoded image elsewhere.
#test
{
    let scene = expect Scene.decode(basisuDocument(), "", options: {textureCompression: .Bc7})
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device)
    var before = device.textures.count
    expect renderer.upload(scene)
    Swag.require(device.textures.count == before + 1)
    Swag.require(device.textures[before].desc.format == .Bc7Srgb and device.textures[before].desc.levels == 7)

    var plain: RecordingDevice
    plain.featureSet.bc7Textures = false
    var fallback = expect Renderer.create(ref plain)
    before = plain.textures.count
    expect fallback.upload(scene)
    Swag.require(plain.textures.count == before + 1 and plain.textures[before].desc.format == .Rgba8Srgb)
}
