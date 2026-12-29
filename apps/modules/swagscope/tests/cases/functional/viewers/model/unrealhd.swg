#global private

using Core, Core.Math, Viewers.Model.Unreal

#test
{
    var path: String
    scope
    {
        var scene: Prism.Scene
        var library: MaterialLibrary
        var image = Pixel.Image.create(4096, 2, .RGBA8)
        image.pixels[0] = 123
        image.pixels[32767] = 32
        scene.images.add(Pixel.Image.create(8, 8, .RGBA8))
        let index = expect library.recordTexture(ref scene, #move image, "Leaves")
        Swag.require(scene.imageFiles.count == 2 and scene.imageFiles[0].path.isEmpty())
        Swag.require(scene.images[0].width == 8 and scene.images[1].pixels.isEmpty())
        path = scene.imageFiles[1].path
        var storage: Pixel.Image
        let restored = expect materialPixels(ref scene, {texture: index}, ref storage)
        Swag.require(restored.width == 4096 and restored.height == 2)
        Swag.require(restored.pixels[0] == 123 and restored.pixels[32767] == 32)
    }

    Swag.require(not File.exists(path))
}

#test
{
    var path: String
    scope
    {
        var files: SceneFiles
        var part = Prism.Primitive{material: 7}
        part.positions.add([Vector3{}, {1, 0, 0}, {0, 1, 0}])
        part.indices.add([0_u32, 1, 2])
        part.texCoordSets.resize(1)
        part.texCoordSets[0].add([Vector2{}, {1, 0}, {0, 1}])
        expect files.storeGeometry(ref part)
        Swag.require(part.positions.isEmpty() and part.material == 7)
        Swag.require(part.deferred.vertexCount == 3 and part.deferred.indexCount == 3)
        path = part.deferred.ranges[0].path
        let data = expect File.readAllBytes(path)
        let decoded = expect part.deferred.decode([data.toSlice()])
        Swag.require(decoded.triangleCount() == 1 and decoded.bounds().max == Vector3{1, 1, 0})
        Swag.require(decoded.texCoords()[2] == Vector2{0, 1})
    }

    Swag.require(not File.exists(path))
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

#[Swag.TestTag("stress")]
#test
{
    var scene: Prism.Scene
    var library: MaterialLibrary
    var image = Pixel.Image.create(8192, 8192, .RGBA8)
    image.pixels[image.pixels.count - 4] = 217
    let index = expect library.recordTexture(ref scene, #move image, "Rock")
    Swag.require(scene.images[0].pixels.isEmpty())
    let data = expect File.readAllBytes(scene.imageFiles[0].path)
    let header = expect Pixel.ImageReader.probe("", data.toSlice())
    Swag.require(header.frames[0].width == 8192 and header.frames[0].height == 8192)
    var storage: Pixel.Image
    let full = expect materialPixels(ref scene, {texture: index}, ref storage)
    Swag.require(full.width == 8192 and full.height == 8192)
    Swag.require(full.pixels[full.pixels.count - 4] == 217)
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
