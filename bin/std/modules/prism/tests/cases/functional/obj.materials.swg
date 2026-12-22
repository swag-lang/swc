#global private

using Core, Core.Math, Pixel

const Model = """
              mtllib materials/model.mtl
              v -1 -1 0
              v 1 -1 0
              v 0 1 0
              vt 0 0
              vt 1 0
              vt 0.5 1
              usemtl Painted
              f 1/1 2/2 3/3
              usemtl Painted
              f 1 2 3
              """

const Library = """
                newmtl Painted
                Kd 0.5 0.75 1
                map_Kd -s 2 3 -o 0.25 -0.5 -clamp on "../textures/paint tile.png"
                map_Ks "../textures/paint tile.png"
                map_Ke "../textures/paint tile.png"
                norm -bm 0.5 ../textures/normal.png
                bump -bm 2 "../textures/paint tile.png"
                """

#test
{
    let folder = makeTestPath("obj")
    expect Directory.create(Path.combine(folder, "materials"), recurse: true)
    defer discard catch Directory.delete(folder, recurse: true)
    expect Directory.create(Path.combine(folder, "textures"))

    let model = Path.combine(folder, "model.obj")
    let mtl   = Path.combine(folder, "materials", "model.mtl")
    discard expect File.writeAllText(model, Model)
    discard expect File.writeAllText(mtl, Library)
    let paintFile = Path.combine(folder, "textures", "paint tile.png")
    let paint     = Image.create(1, 1, .RGBA8, [16_u8, 120_u8, 220_u8, 255_u8])
    let normal    = Image.create(1, 1, .RGBA8, [128_u8, 128_u8, 255_u8, 255_u8])
    expect paint.save(paintFile)
    expect normal.save(Path.combine(folder, "textures", "normal.png"))

    let scene    = expect Scene.load(model)
    let first    = ref scene.meshes[0].primitives[0]
    let second   = ref scene.meshes[0].primitives[1]
    let material = ref scene.materials[first.material]
    let base     = material.texture(.BaseColor)
    let specular = material.texture(.SpecularColor)
    let emissive = material.texture(.Emissive)
    let bump     = material.texture(.Normal)
    Swag.require(scene.images.count == 2 and scene.textures.count == 3)
    Swag.require(scene.imageOf(base) == scene.imageOf(specular) and specular.texture == emissive.texture)
    Swag.require(scene.samplerOf(base).wrapS == .ClampToEdge and scene.samplerOf(base).wrapT == .ClampToEdge)
    Swag.require(scene.samplerOf(specular).wrapS == .Repeat)
    Swag.require(base.transform.apply({0, 1}) == Vector2{0.25, 1.5})
    Swag.require(first.texCoords()[0] == Vector2{0, 1} and first.texCoords()[2] == Vector2{0.5, 0})
    Swag.require(scene.images[scene.imageOf(base)].pixelColor(0, 0).g == 120)
    Swag.require(material.baseColor == Vector4{0.5, 0.75, 1, 1} and material.emissive == Vector3{1, 1, 1})
    Swag.require(bump.isPresent() and
                 material.normalScale == 0.5 and
                 first.tangents.count == first.positions.count)
    let scalar = ref scene.materials[second.material]
    Swag.require(not scalar.textureMask() and
                 scalar.baseColor == material.baseColor and
                 scalar.emissive == Vector3{})

    // The streamer receives the same paths and sampler mapping as the eager decoder.
    let deferred = expect Scene.load(model, {deferImageFiles: true})
    Swag.require(deferred.imageFiles.count == 2 and not deferred.images[0].isValid())
    Swag.require(Path.equals(deferred.imageFiles[0].path, paintFile))

    // With no budget for texture files, the geometry and authored scalar colors still import.
    let geometryBytes = (expect File.info(model)).size + (expect File.info(mtl)).size
    let bounded       = expect Scene.load(model, {maxInputBytes: geometryBytes})
    Swag.require(bounded.images.isEmpty() and bounded.triangleCount() == 2)
    Swag.require(bounded.materials[0].baseColor == Vector4{0.5, 0.75, 1, 1})

    // Broken optional maps remain a scalar material and cannot escape the model directory.
    discard expect File.writeAllText(mtl, "newmtl Painted\nKd 0.5 0.75 1\nmap_Kd ../../outside.png\nmap_Ks ../textures/broken.png\n")
    discard expect File.writeAllText(Path.combine(folder, "textures", "broken.png"), "not an image")
    let damaged = expect Scene.load(model)
    Swag.require(damaged.images.isEmpty() and damaged.triangleCount() == 2)
    Swag.require(damaged.materials[0].baseColor == material.baseColor)
}

#test
{
    const ScalarMaps = """
                       newmtl Painted
                       d 0.75
                       map_Kd ../textures/channels.png
                       map_d -imfchan m -s 2 3 -o 0.25 -0.5 -clamp on ../textures/channels.png
                       norm ../textures/unavailable.png
                       map_Bump -imfchan g -bm 2 -clamp on ../textures/channels.png
                       """
    let folder = makeTestPath("obj")
    expect Directory.create(Path.combine(folder, "materials"), recurse: true)
    defer discard catch Directory.delete(folder, recurse: true)
    expect Directory.create(Path.combine(folder, "textures"))

    let model = Path.combine(folder, "model.obj")
    discard expect File.writeAllText(model, Model)
    discard expect File.writeAllText(Path.combine(folder, "materials", "model.mtl"), ScalarMaps)
    let texture         = Path.combine(folder, "textures", "channels.png")
    let pixels: [16] u8 = [255, 0, 0, 255, 255, 64, 0, 192, 255, 128, 0, 0, 255, 255, 0, 64]
    let source          = Image.create(2, 2, .RGBA8, pixels)
    expect source.save(texture)

    // The diffuse image streams independently of the two derived images from the same file.
    let scene     = expect Scene.load(model, {deferImageFiles: true})
    let primitive = ref scene.meshes[0].primitives[0]
    let material  = ref scene.materials[primitive.material]
    let opacity   = material.texture(.Opacity)
    let bump      = material.texture(.Normal)
    Swag.require(scene.images.count == 3 and scene.imageFiles.count == 3)
    Swag.require(Path.equals(scene.imageFiles[scene.imageOf(material.texture(.BaseColor))].path, texture))
    Swag.require(scene.imageFiles[scene.imageOf(opacity)].path.isEmpty() and scene.imageFiles[scene.imageOf(bump)].path.isEmpty())
    Swag.require(material.alphaMode == .Blend and material.baseColor.w == 0.75)
    Swag.require(scene.samplerOf(opacity).wrapS == .ClampToEdge)
    Swag.require(opacity.transform.apply({0, 1}) == Vector2{0.25, 1.5})
    let mask = ref scene.images[scene.imageOf(opacity)]
    Swag.require(mask.pixelColor(0, 0).r == 0 and mask.pixelColor(1, 0).r == 64)
    Swag.require(mask.pixelColor(0, 1).r == 255 and mask.pixelColor(1, 1).r == 192)

    let normal = scene.images[scene.imageOf(bump)].pixelColor(0, 1)
    Swag.require(normal.r < 128 and normal.g > 128 and normal.b > 128)
    Swag.require(material.normalScale == 2 and primitive.tangents.count == primitive.positions.count)
    let scalar = ref scene.materials[scene.meshes[0].primitives[1].material]
    Swag.require(not scalar.textureMask() and scalar.baseColor.w == 0.75)
}

// One textured triangle and one without coordinates, painted with the library `scan.mtl`.
const ScanModel = """
                  mtllib scan.mtl
                  v -1 -1 0
                  v 1 -1 0
                  v 0 1 0
                  vt 0 0
                  vt 1 0
                  vt 0.5 1
                  usemtl Scan
                  f 1/1 2/2 3/3
                  usemtl Scan
                  f 1 2 3
                  """

// Writes the model with the MTL statements `statements`, and returns the path to load.
func writeScan(folder, statements: string)->String
{
    let model = Path.combine(folder, "scan.obj")
    discard expect File.writeAllText(model, ScanModel)
    discard expect File.writeAllText(Path.combine(folder, "scan.mtl"), Format.toString("newmtl Scan\n%", statements))
    return model
}

// The physically based parameters reach the material whatever their order. `Pr` wins over the
// roughness a shininess implies, and values stay within their range.
#test
{
    let folder = makeTestPath("obj")
    expect Directory.create(folder, recurse: true)
    defer discard catch Directory.delete(folder, recurse: true)

    let scene    = expect Scene.load(writeScan(folder, "Pr 0.25\nNs 98\nPm 0.75\nPs 0.5\nPc 0.4\nPcr 0.3\naniso 2\nanisor 0.25\n"))
    let material = ref scene.materials[0]
    Swag.require(scene.materials.count == 1 and material.roughness == 0.25 and material.metallic == 0.75)
    Swag.require(material.sheen.color == Math.Vector3{0.5, 0.5, 0.5} and material.sheen.roughness == 0.5)
    Swag.require(material.clearcoat.factor == 0.4 and material.clearcoat.roughness == 0.3)
    Swag.require(material.anisotropy.strength == 1 and Math.abs(material.anisotropy.rotation.radians - Math.ConstF32.PiBy2) < 1e-5)

    // Anisotropic highlights read tangents, which a primitive with coordinates gets.
    Swag.require(scene.meshes[0].primitives[0].tangents.count == 3 and scene.meshes[0].primitives[1].tangents.isEmpty())

    // Without them, a material keeps the look of a library that has none.
    let plain = expect Scene.load(writeScan(folder, "Ns 98\n"))
    Swag.require(Math.abs(plain.materials[0].roughness - 0.14142) < 1e-4 and plain.materials[0].features() == .None)
    Swag.require(plain.materials[0].metallic == 0 and plain.meshes[0].primitives[0].tangents.isEmpty())

    var error: Swag.Error
    discard catch Scene.load(writeScan(folder, "Pm shiny\n")) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}

// The metalness and roughness maps share one image, roughness in green and metalness in blue, at
// the size of the larger one. A map multiplies its factor, unless that factor is zero or absent.
#test
{
    let folder = makeTestPath("obj")
    expect Directory.create(folder, recurse: true)
    defer discard catch Directory.delete(folder, recurse: true)

    let wide:  [8] u8 = [10, 0, 0, 255, 20, 0, 0, 255]
    let small: [4] u8 = [0, 0, 200, 40]
    expect Image.create(2, 1, .RGBA8, wide).save(Path.combine(folder, "rough.png"))
    expect Image.create(1, 1, .RGBA8, small).save(Path.combine(folder, "metal.png"))

    let both     = expect Scene.load(writeScan(folder, "Pr 0.5\nPm 0\nmap_Pr -imfchan r rough.png\nmap_Pm -imfchan b metal.png\n"))
    let material = ref both.materials[both.meshes[0].primitives[0].material]
    let packed   = ref both.images[both.imageOf(material.texture(.MetallicRoughness))]
    Swag.require(both.images.count == 1 and packed.width == 2 and packed.height == 1)
    Swag.require(packed.pixelColor(0, 0).g == 10 and
                 packed.pixelColor(1, 0).g == 20 and
                 packed.pixelColor(1, 0).b == 200)
    Swag.require(material.roughness == 0.5 and material.metallic == 1)

    // The primitive without coordinates keeps the factors.
    let scalar = ref both.materials[both.meshes[0].primitives[1].material]
    Swag.require(not scalar.textureMask() and scalar.metallic == 0 and scalar.roughness == 0.5)

    // Alone, a map leaves the other factor. A second map that is missing, or placed otherwise on the
    // surface, is left out.
    for rest in ["", "map_Pm missing.png\n", "map_Pm -s 2 2 metal.png\n"]
    {
        let scene = expect Scene.load(writeScan(folder, Format.toString("Ns 98\nPm 0.25\nmap_Pr -imfchan r rough.png\n%", rest)))
        let alone = ref scene.materials[scene.meshes[0].primitives[0].material]
        Swag.require(scene.images.count == 1 and alone.roughness == 1 and alone.metallic == 0.25)
        Swag.require(scene.images[0].pixelColor(0, 0).b == 255)
    }

    // One file that already holds both channels where glTF reads them is used as it is, and streams.
    let stored = expect Scene.load(writeScan(folder, "map_Pr -imfchan g metal.png\nmap_Pm -imfchan b metal.png\n"), {deferImageFiles: true})
    Swag.require(stored.imageFiles.count == 1 and not stored.imageFiles[0].path.isEmpty())
}

// A sheen map is linear, and its color slot reads sRGB.
#test
{
    let folder = makeTestPath("obj")
    expect Directory.create(folder, recurse: true)
    defer discard catch Directory.delete(folder, recurse: true)

    let gray: [4] u8 = [55, 55, 55, 255]
    expect Image.create(1, 1, .RGBA8, gray).save(Path.combine(folder, "sheen.png"))
    let scene    = expect Scene.load(writeScan(folder, "map_Ps sheen.png\n"))
    let material = ref scene.materials[scene.meshes[0].primitives[0].material]
    Swag.require(material.sheen.color == Math.Vector3{1, 1, 1} and material.features() == .Sheen)
    Swag.require(scene.images[scene.imageOf(material.texture(.SheenColor))].pixelColor(0, 0).r == 128)
}
