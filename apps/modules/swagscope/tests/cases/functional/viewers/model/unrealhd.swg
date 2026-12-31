#global private

using Core, Core.Math, Viewers.Model.Unreal

// A reduced PNG from a material program keeps the package's BGRA channel order.
#test
{
    var image = Pixel.Image.create(8, 8, .RGBA8)
    image.fill(Pixel.Color.fromArgb(255_u8, 255_u8, 0_u8, 0_u8))
    var encoded = expect image.encode("memory.png")
    encoded.makeLinear()
    var bytes: Array!{u8}
    bytes.add(encoded.toSlice())
    let source = TextureSource{width: 8, height: 8, format: String.from("TSF_BGRA8")}
    let preview = expect decodeProgramTexture(ref source, #move bytes, 2)
    Swag.require(preview.width == 2 and preview.height == 2)
    Swag.require(preview.pixels[0] == 0 and preview.pixels[2] == 255 and preview.pixels[3] == 255)
}

// Writes raw BGRA pixels in the middle of a file, as a package holds them, and returns the
// texture found there. Every pixel has the same color.
func packTexture(path: string, width, height: u32, color: [4] u8)->StoredTexture
{
    const Start = 24_u64
    var bytes: Array!{u8}
    bytes.resize(Start + cast(u64, width) * height * 4 + 8)
    for index in cast(u64, width) * height
    {
        for channel in 4_u64
        {
            bytes[Start + index * 4 + channel] = color[channel]
        }
    }

    expect File.writeAllBytes(path, bytes.toSlice())
    var result: #returntype
    result.source  = {width: width, height: height, format: String.from("TSF_BGRA8"), compression: String.from("TSCF_None")}
    result.payload = {path: String.from(path), offset: Start, size: bytes.count - Start - 8, rawSize: bytes.count - Start - 8}
    return result
}

// A large texture stays in its package: the scene names its bytes there, and no other file is made.
#test
{
    let root = Gui.Testing.tempFilePath("scope-ue-textures-", "")
    expect Directory.create(root)
    defer catch Directory.delete(root, recurse: true)
    let path = Path.combine(root, "Leaves.uasset")
    let stored = packTexture(path, 512, 256, [10, 20, 30, 255])

    var scene: Prism.Scene
    var library: MaterialLibrary
    scene.images.add(Pixel.Image.create(8, 8, .RGBA8))
    let source = TextureProgram.fromSource(ref stored)
    let value  = SurfaceValue{singleChannel: true, channel: 1}
    let index  = expect library.recordProgram(ref scene, TextureProgram.prepared(ref source, .Color, ref value), "Leaves")
    Swag.require(scene.imageFiles.count == 2 and scene.imageFiles[0].path.isEmpty())
    Swag.require(scene.images[0].width == 8 and scene.images[1].pixels.isEmpty())
    Swag.require(scene.textures[index].image == 1)
    let file = ref scene.imageFiles[1]
    Swag.require(file.path == path and file.offset == 24 and file.size == 512 * 256 * 4)
    Swag.require((expect Directory.enumerate(root, {})).count == 1)

    let bytes = expect File.readAllBytes(path)
    let preview = expect file.decoder.preview(bytes[file.offset until file.offset + file.size], 128)
    Swag.require(preview.width == 128 and preview.height == 64 and preview.pixels[0] == 20)
    let image = expect file.decoder.decode(bytes[file.offset until file.offset + file.size])
    Swag.require(image.width == 512 and image.height == 256)
    Swag.require(image.pixels[0] == 20 and image.pixels[1] == 20 and image.pixels[2] == 20)
}

// A combination of two textures reads the first from the range Prism hands it, the second from
// its own package.
#test
{
    let root = Gui.Testing.tempFilePath("scope-ue-textures-", "")
    expect Directory.create(root)
    defer catch Directory.delete(root, recurse: true)
    let roughPath = Path.combine(root, "Rough.uasset")
    let first  = packTexture(roughPath, 512, 256, [10, 20, 30, 255])
    let second = packTexture(Path.combine(root, "Metal.uasset"), 256, 256, [40, 50, 60, 255])
    let plain: SurfaceValue
    let roughSource = TextureProgram.fromSource(ref first)
    let metalSource = TextureProgram.fromSource(ref second)
    let rough  = TextureProgram.prepared(ref roughSource, .Data, ref plain)
    let metal  = TextureProgram.prepared(ref metalSource, .Data, ref plain)
    let bytes  = expect File.readAllBytes(roughPath)
    let range  = bytes[24 until 24 + first.payload.size]

    let packed = TextureProgram.roughMetal(ref rough, ref metal, 0, 2)
    let image  = expect (expect packed.toImageFile("ORM")).decoder.decode(range)
    Swag.require(image.width == 512 and image.height == 256)
    Swag.require(image.pixels[1] == 30 and image.pixels[2] == 40)

    // Two channels of one texture.
    let same = expect (expect TextureProgram.roughMetal(ref rough, ref rough, 0, 2).toImageFile("ORM")).decoder.decode(range)
    Swag.require(same.pixels[1] == 30 and same.pixels[2] == 10)

    // Roughness alone.
    let alone = expect (expect TextureProgram.roughMetal(ref rough, null, 1, 0).toImageFile("ORM")).decoder.decode(range)
    Swag.require(alone.pixels[1] == 20 and alone.pixels[2] == 255)
}

// The graph and its two textures stay in the packages until the image is cooked.
#test
{
    let root = Gui.Testing.tempFilePath("scope-ue-textures-", "")
    expect Directory.create(root)
    defer catch Directory.delete(root, recurse: true)
    let firstPath = Path.combine(root, "First.uasset")
    var first     = packTexture(firstPath, 512, 256, [0, 0, 51, 255])
    var second    = packTexture(Path.combine(root, "Second.uasset"), 256, 256, [0, 0, 102, 255])
    first.srgb  = false
    second.srgb = false

    var graph: TexelProgram
    graph.images.add({})
    graph.images.add({})
    graph.nodes.add({operator: .Sample, width: 4, a: 0})
    graph.nodes.add({operator: .Sample, width: 4, a: 1})
    graph.nodes.add({operator: .Add, width: 3, a: 0, b: 1})
    graph.result = 2
    let program = TextureProgram.texels([TextureProgram.fromSource(ref first), TextureProgram.fromSource(ref second)], ref graph, .Data)
    let bytes   = expect File.readAllBytes(firstPath)
    let file    = expect program.toImageFile("Sum")
    let image   = expect file.decoder.decode(bytes[24 until 24 + first.payload.size])
    Swag.require(image.width == 512 and image.height == 256)
    Swag.require(image.pixels[0] == 153 and image.pixels[1] == 0)
}

#test
{
    let root = Gui.Testing.tempFilePath("scope-ue-project-", "")
    let game = Path.combine(root, "Content")
    let config = Path.combine(root, "Config")
    expect Directory.create(game, recurse: true)
    defer catch Directory.delete(root, recurse: true)
    expect Directory.create(config)
    let main = Path.combine(game, "Main.umap")
    let other = Path.combine(game, "Other.umap")
    discard expect File.writeAllText(main, "map")
    discard expect File.writeAllText(other, "map")
    discard expect File.writeAllText(Path.combine(config, "DefaultEngine.ini"),
        "[/Script/EngineSettings.GameMapsSettings]\r\nGameDefaultMap=/Game/Other.Other\r\nEditorStartupMap=/Game/Main.Main\r\n")
    var mounts = expect ProjectMounts.open(root, true)
    Swag.require((expect projectStartupMap(ref mounts)) == main)
    expect File.delete(main)
    Swag.require((expect projectStartupMap(ref mounts)) == other)
}

#test
{
    let root = Gui.Testing.tempFilePath("scope-ue-bulk-", "")
    expect Directory.create(root)
    defer catch Directory.delete(root, recurse: true)
    var package = Package{path: Path.combine(root, "Rock.uasset")}
    discard expect File.writeAllText(Path.combine(root, "Rock.ubulk"), "abcdEFGH")
    let words = [0x10101_u32, 4, 4, 4, 0]
    var reader = Archive{bytes: Swag.makeSlice(cast([*] const u8, ref words), #sizeof(words))}
    let payload = expect readLegacyPayload(ref package, ref reader)
    Swag.require(Slice.equals(payload.toSlice(), cast([..] const u8, "EFGH")))
}

// A UE5 compressed buffer with one independent Kraken block and a short
// stored tail. No platform-specific decoder should be needed.
#test
{
    var package: Package
    package.data.resize(80)
    let bytes = package.data.toSlice()
    bytes[0] = 0xB7
    bytes[1] = 0x75
    bytes[2] = 0x63
    bytes[3] = 0x62
    bytes[8] = 3
    bytes[11] = 3
    bytes[15] = 2
    bytes[23] = 10
    bytes[31] = 80
    bytes[67] = 6
    bytes[71] = 2
    let block = [0x8C_u8, 6, 7, 255, 255, 42, 17, 18]
    for value, index in block
    {
        bytes[72 + index] = value
    }

    var descriptor: [56] u8
    descriptor[40] = 10
    var reader = Archive{bytes: descriptor}
    let decoded = expect readEditorPayload(ref package, ref reader)
    let expected = [42_u8, 42, 42, 42, 42, 42, 42, 42, 17, 18]
    Swag.require(Slice.equals(decoded.toSlice(), expected))
}

func writeMeshDescriptionName(bytes: *Array!{u8}, name: string)
{
    bytes.addLittleEndian(cast(u32, name.count + 1))
    bytes.add(cast([..] const u8, name))
    bytes.add(0)
}

// UE5.8 records the logical name count, then the number of serialized entries.
// A package can also keep its previous editor's payload after being saved again.
#test
{
    for variant in [0_u32, 1, 2]
    {
        var payload: Array!{u8}
        payload.addLittleEndian(4_u32)     // Element types.
        let counts = [3_u32, 3, 1, 2]
        let kinds = [1_u32, 4, 4, 6]
        let attributes = ["Position", "VertexIndex", "VertexInstanceIndex", "ImportedMaterialSlotName"]
        for element, index in ["Vertices", "VertexInstances", "Triangles", "PolygonGroups"]
        {
            let count = counts[index]
            writeMeshDescriptionName(ref payload, element)
            for field in [1_u32, count, (1_u32 << count) - 1, 0, count, 1]
            {
                payload.addLittleEndian(field)     // One channel, no holes, one attribute.
            }

            writeMeshDescriptionName(ref payload, attributes[index])
            let kind = kinds[index]
            let extent = index == 2 ? 3_u32 : 1_u32
            for field in [kind, extent, count, 1, extent]
            {
                payload.addLittleEndian(field)
            }

            if kind == 6
            {
                payload.addLittleEndian(count)
                if variant == 1
                {
                    payload.addLittleEndian(1_u32)     // The slots share the same name.
                    writeMeshDescriptionName(ref payload, "Paint")
                }
                else
                {
                    writeMeshDescriptionName(ref payload, "Stone")
                    writeMeshDescriptionName(ref payload, "Paint")
                }

                writeMeshDescriptionName(ref payload, "None")
            }
            else if kind == 1
            {
                for field in [12_u32, 3]
                {
                    payload.addLittleEndian(field)
                }
                for coordinate in [0_f32, 0, 0, 100, 0, 0, 0, 100, 0]
                {
                    payload.addLittleEndian(coordinate)
                }
                payload.resize(payload.count + 12)     // Default position.
            }
            else
            {
                for field in [4_u32, 3, 0, 1, 2, 0]     // Integer stride, indices and default.
                {
                    payload.addLittleEndian(field)
                }
            }

            payload.addLittleEndian(0_u32)     // Attribute flags.
        }

        var package = Package{version: variant == 0 ? 1017 : 1018}
        for name in ["None", "Triangle", "StaticMeshDescriptionBulkData"]
        {
            package.names.add(String.from(name))
        }
        package.imports.add({nameIndex: 2})
        package.exports.add({nameIndex: 1, size: 9})
        package.exports.add({classIndex: -1, outer: 1, nameIndex: 2, offset: 9, size: 69})
        package.data.resize(9 + 13 + 40)     // Object properties and bulk flags and ID.
        package.data.addLittleEndian(payload.count)
        package.data.addLittleEndian(package.data.count + 8)     // Compressed-buffer offset.
        let header = package.data.count
        package.data.resize(header + 64)
        Math.writeBigEndian(package.data.toSlice(), header, 0xB7756362_u32)
        Math.writeBigEndian(package.data.toSlice(), header + 16, payload.count)
        Math.writeBigEndian(package.data.toSlice(), header + 24, payload.count + 64)
        package.data.add(payload.toSlice())

        let mesh = expect readMesh(ref package, 0)
        Swag.require(mesh.geometry == .Editor and mesh.mesh.primitives.count == 1)
        Swag.require(mesh.mesh.primitives[0].triangleCount() == 1)
        Swag.require(mesh.mesh.bounds().max == Vector3{1, 0, 1})
    }
}
