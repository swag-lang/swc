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

    // BC4, BC5 and BC6H have no sRGB variant.
    Swag.require(TextureFormat.Bc1.bytesPerBlock() == 8 and TextureFormat.Bc4.bytesPerBlock() == 8)
    Swag.require(TextureFormat.Bc5.bytesPerBlock() == 16 and
                 TextureFormat.Bc6hUfloat.bytesPerBlock() == 16 and
                 TextureFormat.Bc6hSfloat.byteCount(5, 3) == 32)
    Swag.require(TextureFormat.Bc1.srgbVariant() == .Bc1Srgb and TextureFormat.Bc3.srgbVariant() == .Bc3Srgb)
    Swag.require(TextureFormat.Bc5.srgbVariant() == .Bc5 and TextureFormat.Bc6hUfloat.srgbVariant() == .Bc6hUfloat)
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
    features.bcTextures = true
    Swag.require(features.samplesFormat(.Bc7Srgb) and features.preferredTextureCompression() == .Bc7)
    Swag.require(features.samplesFormat(.Bc1Srgb) and features.samplesFormat(.Bc6hSfloat))
}

// A block-compressed texture takes every level at creation, as blocks, and one level at a time
// afterwards; it is never read back, and a device without its feature refuses it.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device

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

    let bc7    = expect Scene.decode(json, "", options: {textureCompression: .Bc7})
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
    let scene    = expect Scene.decode(basisuDocument(), "", options: {textureCompression: .Bc7})
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device)
    var before   = device.textures.count
    expect renderer.upload(scene)
    Swag.require(device.textures.count == before + 1)
    Swag.require(device.textures[before].desc.format == .Bc7Srgb and device.textures[before].desc.levels == 7)

    var plain: RecordingDevice
    plain.featureSet.bcTextures = false
    var fallback = expect Renderer.create(ref plain)
    before = plain.textures.count
    expect fallback.upload(scene)
    Swag.require(plain.textures.count == before + 1 and plain.textures[before].desc.format == .Rgba8Srgb)
}

// Returns a DDS file of `width` by `height` texels with every level down to one texel, under the
// four-character code `fourCc`, or the DXGI format `dxgi` of a DX10 header, and its blocks in
// `blocks`.
func ddsChain(fourCc: u32, width, height: u32, blockSize: u64, blocks: *Array!{u8}, dxgi: u32 = 0)->Array!{u8}
{
    var levels = 0_u32
    var size   = 0_u64
    while (width >> levels) or (height >> levels)
    {
        let w = Math.max(width >> levels, 1)
        let h = Math.max(height >> levels, 1)
        size   += ((w + 3) / 4) * ((h + 3) / 4) * blockSize
        levels += 1
    }

    blocks.resize(size)
    for i in size
    {
        blocks[i] = cast #wrap(u8, i * 29 + 3)
    }

    var header: [32] u32
    header[0]  = 0x20534444
    header[1]  = 124
    header[2]  = 0x000A1007
    header[3]  = height
    header[4]  = width
    header[7]  = levels
    header[19] = 32
    header[20] = 4
    header[21] = fourCc
    header[27] = 0x401008

    var result: #returntype
    result.add(Swag.makeSlice(cast([*] const u8, header.buffer), 128))
    if dxgi
    {
        let dx10: [5] u32 = [dxgi, 3, 0, 1, 0]
        result.add(Swag.makeSlice(cast([*] const u8, dx10.buffer), 20))
    }

    result.add(blocks.toSlice())
    return result
}

// Returns a glTF document whose DDS image `dds` is read through the material texture `slot`.
func ddsDocument(dds: [..] const u8, slot: string)->String
{
    var json: String = #raw """{"asset": {"version": "2.0"}, "extensionsUsed": ["MSFT_texture_dds"],
"buffers": [{"uri": "data:application/octet-stream;base64,BUFFER", "byteLength": SIZE}],
"bufferViews": [{"buffer": 0, "byteLength": SIZE}],
"images": [{"bufferView": 0, "mimeType": "image/vnd-ms.dds"}],
"textures": [{"extensions": {"MSFT_texture_dds": {"source": 0}}}],
"materials": [{SLOT}]}"""
    json.replace("BUFFER", Base64.encode(dds))
    json.replace("SIZE", Format.toString("%", dds.count))
    json.replace("SLOT", slot)
    return json
}

// A texture stored as BC1 to BC5 blocks keeps them, every level in the file's top-down order,
// whatever block format the options name; `None` keeps only the decoded image.
#test
{
    const Codes:   [5] u32 = [0x31545844, 0x33545844, 0x35545844, 0x31495441, 0x32495441]
    const Sizes:   [5] u64 = [8, 16, 16, 8, 16]
    const Formats: [5] TextureFormat = [.Bc1, .Bc2, .Bc3, .Bc4, .Bc5]
    for index in 5
    {
        var blocks: Array!{u8}
        let dds  = ddsChain(Codes[index], 16, 8, Sizes[index], ref blocks)
        let json = ddsDocument(dds.toSlice(), #raw """"pbrMetallicRoughness": {"baseColorTexture": {"index": 0}}""")
        let none = expect Scene.decode(json, "")
        Swag.require(none.images[0].width == 16 and none.compressedImages[0].levels == 0)

        let scene = expect Scene.decode(json, "", options: {textureCompression: .Astc4x4})
        let kept  = ref scene.compressedImages[0]
        Swag.require(kept.format == Formats[index] and kept.width == 16 and kept.height == 8 and kept.levels == 5)
        Swag.require(Slice.equals(kept.blocks.toSlice(), blocks.toSlice()))
    }
}

// BC1 to BC3 go up through their sRGB variant for a color; BC4 goes up as blocks only where every
// material reads its red channel, since it reads as red alone where its decoded image is gray.
#test
{
    var blocks: Array!{u8}
    let bc3      = ddsChain(0x35545844, 16, 8, 16, ref blocks)
    let color    = expect Scene.decode(ddsDocument(bc3.toSlice(), #raw """"pbrMetallicRoughness": {"baseColorTexture": {"index": 0}}"""), "", options: {textureCompression: .Bc7})
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device)
    var before   = device.textures.count
    expect renderer.upload(color)
    Swag.require(device.textures[before].desc.format == .Bc3Srgb and device.textures[before].desc.levels == 5)

    let bc4  = ddsChain(0x31495441, 16, 8, 8, ref blocks)
    let gray = expect Scene.decode(ddsDocument(bc4.toSlice(), #raw """"pbrMetallicRoughness": {"baseColorTexture": {"index": 0}}"""), "", options: {textureCompression: .Bc7})
    before = device.textures.count
    expect renderer.upload(gray)
    Swag.require(device.textures[before].desc.format == .Rgba8Srgb)

    let red = expect Scene.decode(ddsDocument(bc4.toSlice(), #raw """"occlusionTexture": {"index": 0}"""), "", options: {textureCompression: .Bc7})
    before = device.textures.count
    expect renderer.upload(red)
    Swag.require(device.textures[before].desc.format == .Bc4 and device.textures[before].desc.levels == 5)
}

// BC6H blocks are kept beside their RGB half float image. Like BC4 and BC5, they have no sRGB
// variant: a color read takes the decoded image, a data read the blocks.
#test
{
    const Base = #raw """"pbrMetallicRoughness": {"baseColorTexture": {"index": 0}}"""
    const Data = #raw """"occlusionTexture": {"index": 0}"""
    const Normal = #raw """"normalTexture": {"index": 0}"""
    var blocks: Array!{u8}
    let bc6h  = ddsChain(0x30315844, 16, 8, 16, ref blocks, dxgi: 95)
    let color = expect Scene.decode(ddsDocument(bc6h.toSlice(), Base), "", options: {textureCompression: .Bc7})
    Swag.require(color.images[0].pixelFormat == .RGBF16)
    let kept = ref color.compressedImages[0]
    Swag.require(kept.format == .Bc6hUfloat and
                 kept.levels == 5 and
                 Slice.equals(kept.blocks.toSlice(), blocks.toSlice()))

    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device)
    var before   = device.textures.count
    expect renderer.upload(color)
    Swag.require(device.textures[before].desc.format == .Rgba8Srgb)

    let data = expect Scene.decode(ddsDocument(bc6h.toSlice(), Data), "", options: {textureCompression: .Bc7})
    before = device.textures.count
    expect renderer.upload(data)
    Swag.require(device.textures[before].desc.format == .Bc6hUfloat and device.textures[before].desc.levels == 5)

    let signed = ddsChain(0x30315844, 16, 8, 16, ref blocks, dxgi: 96)
    let sfloat = expect Scene.decode(ddsDocument(signed.toSlice(), Data), "", options: {textureCompression: .Bc7})
    Swag.require(sfloat.compressedImages[0].format == .Bc6hSfloat)

    let bc5 = ddsChain(0x32495441, 16, 8, 16, ref blocks)
    let rg  = expect Scene.decode(ddsDocument(bc5.toSlice(), Base), "", options: {textureCompression: .Bc7})
    before = device.textures.count
    expect renderer.upload(rg)
    Swag.require(device.textures[before].desc.format == .Rgba8Srgb)

    let normal = expect Scene.decode(ddsDocument(bc5.toSlice(), Normal), "", options: {textureCompression: .Bc7})
    before = device.textures.count
    expect renderer.upload(normal)
    Swag.require(device.textures[before].desc.format == .Bc5)
}
