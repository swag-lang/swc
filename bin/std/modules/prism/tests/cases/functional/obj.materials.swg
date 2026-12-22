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

// A directory with a model and a library, removed with the value.
struct Fixture
{
    folder: String
}

impl Fixture
{
    func create()->Fixture
    {
        let result = Fixture{makeTestPath("obj")}
        expect Directory.create(Path.combine(result.folder, "textures"), recurse: true)
        return result
    }

    mtd opDrop()
    {
        discard catch Directory.delete(.folder, recurse: true)
    }

    mtd write(name, text: string)
    {
        discard expect File.writeAllText(Path.combine(.folder, name), text)
    }

    // Saves an image of one pixel.
    mtd paint(name: string, color: [4] u8)
    {
        let image = Image.create(1, 1, .RGBA8, color)
        expect image.save(Path.combine(.folder, name))
    }

    mtd load(options: ImportOptions = {})->Scene => expect Scene.load(Path.combine(.folder, "model.obj"), options)

    // Returns the material that `library` gives a textured triangle.
    mtd materialOf(library: string)->Material
    {
        .write("model.obj", "mtllib model.mtl\nv 0 0 0\nv 1 0 0\nv 0 1 0\nvt 0 0\nvt 1 0\nvt 0 1\nusemtl m\nf 1/1 2/2 3/3\n")
        .write("model.mtl", library)
        let scene = .load()
        return scene.materials[scene.meshes[0].primitives[0].material]
    }

    // Returns the only pixel of the image that a slot reads in the scene of `library`.
    mtd texelOf(library: string, slot: TextureSlot)->Pixel.Color
    {
        let material = .materialOf(library)
        Swag.require(material.texture(slot).isPresent(), library)
        let scene = .load()
        return scene.images[scene.imageOf(material.texture(slot))].pixelColor(0, 0)
    }
}

func near(a, b: f32)->bool => Math.abs(a - b) < 1e-3

const PlainModel = "v 0 0 0\nv 1 0 0\nv 0 1 0\nusemtl red\nf 1 2 3\nusemtl blue # sky\nf 1 3 2\n"

// The geometry loads whatever happens to its libraries, which are found by several names.
#test
{
    var fixture = Fixture.create()
    fixture.write("model.obj", #stringof("mtllib missing.mtl\nmtllib\nmtllib ../outside.mtl\n", PlainModel))
    let bare = fixture.load()
    Swag.require(bare.triangleCount() == 2 and bare.materials.count == 2)
    Swag.require(bare.materials[0].name == "red" and bare.materials[0].baseColor == Vector4{1, 1, 1, 1})
    let detached = expect Scene.decode(#stringof("mtllib model.mtl\n", PlainModel), "model.obj")
    Swag.require(detached.triangleCount() == 2)

    // The library of the same name stands for a missing one.
    fixture.write("model.mtl", "newmtl red\nKd 1 0 0\n")
    Swag.require(fixture.load().materials[0].baseColor == Vector4{1, 0, 0, 1})

    // A name with spaces, two of them on one line, another case, and the path of another machine.
    fixture.write("First Colors.mtl", "newmtl red\nKd 0.5 0 0\n")
    fixture.write("second.mtl", "newmtl blue\nKd 0 0 0.5\nnewmtl red\nKd 0 1 0\n")
    for names in ["First Colors.mtl second.mtl", "\"first colors.MTL\"\nmtllib second.mtl", "C:\\models\\First Colors.mtl\nmtllib SECOND.mtl"]
    {
        fixture.write("model.obj", Format.toString("mtllib %\n%", names, PlainModel))
        let scene = fixture.load()
        Swag.require(scene.materials.count == 2, names)
        Swag.require(scene.materials[0].baseColor == Vector4{0.5, 0, 0, 1} and scene.materials[1].baseColor == Vector4{0, 0, 0.5, 1}, names)
    }

    // A library read after the faces that name its materials still describes them.
    fixture.write("model.obj", #stringof(PlainModel, "mtllib second.mtl\n"))
    Swag.require(fixture.load().materials[1].baseColor == Vector4{0, 0, 0.5, 1})

    // Limits still hold.
    var error: Swag.Error
    var name:  String
    for 5000
    {
        name += 'n'
    }

    fixture.write("second.mtl", Format.toString("newmtl %\n", name))
    discard catch Scene.load(Path.combine(fixture.folder, "model.obj")) into error
    Swag.require(error.value() is Errors.OverflowError)
}

// Scalars, in any case, and with values that cannot be read left out.
#test
{
    var fixture  = Fixture.create()
    let physical = fixture.materialOf("NEWMTL ignored\nnewmtl m\nKD 0.5\nkS 0.1 0.2 0.3\nKe 2 0 0\nNs 30\nPr 0.25\nPm 0.75\nPs 0.5\nPc 0.6\nPcr 0.7\naniso 0.8\nanisor 0.25\nNi 1.4\nd -halo 0.5\n")
    Swag.require(physical.baseColor == Vector4{0.5, 0.5, 0.5, 0.5} and physical.alphaMode == .Blend)
    Swag.require(physical.specular.color == Vector3{0.1, 0.2, 0.3} and physical.emissive == Vector3{2, 0, 0})
    Swag.require(physical.roughness == 0.25 and physical.metallic == 0.75 and physical.ior == 1.4)
    Swag.require(physical.sheen.color.x == 0.5 and
                 physical.clearcoat.factor == 0.6 and
                 physical.clearcoat.roughness == 0.7)
    Swag.require(physical.anisotropy.strength == 0.8 and near(physical.anisotropy.rotation.radians, Math.ConstF32.Pi / 2))

    let damaged = fixture.materialOf("Kd 1 0 0\nnewmtl m\nKd spectral red.rfl 1\nKs a b c\nNs many\nNi 0\nd\nTr 1\nillum\nmap_Kd\nmap_Kd none.png\nbump \"open\n")
    Swag.require(damaged.baseColor == Vector4{1, 1, 1, 1} and damaged.roughness == 1 and damaged.ior == 1.5)
    Swag.require(damaged.specular.color == Vector3{1, 1, 1} and
                 damaged.alphaMode == .Opaque and
                 not damaged.textureMask())

    // CIE XYZ of the white point, and the opacity that wins over a transparency.
    let white = fixture.materialOf("newmtl m\nKd xyz 0.9505 1 1.089\nd 1\nTr 0.5\n").baseColor
    Swag.require(near(white.x, 1) and near(white.y, 1) and near(white.z, 1) and white.w == 1)
    Swag.require(near(fixture.materialOf("newmtl m\nTr 0.25\n").baseColor.w, 0.75))
    Swag.require(near(fixture.materialOf("newmtl m\nNs 30\n").roughness, 0.5))
}

// Refracting models let light through, and a black material that mirrors is a metal.
#test
{
    var fixture = Fixture.create()
    let glass   = fixture.materialOf("newmtl m\nKd 0 0 0\nd 0.25\nTf 0.5 1 0.5\nNi 1\nillum 7\n")
    Swag.require(glass.transmission == 0.75 and
                 glass.alphaMode == .Opaque and
                 glass.baseColor == Vector4{0.375, 0.75, 0.375, 1})
    Swag.require(glass.ior == 1 and glass.roughness == 0)
    Swag.require(fixture.materialOf("newmtl m\nTf 1 1 1\nillum 6\n").transmission == 1)

    // Maya writes a full filter and this model for opaque surfaces.
    let opaque = fixture.materialOf("newmtl m\nTf 1 1 1\nNi 1\nillum 4\n")
    Swag.require(opaque.transmission == 0 and opaque.alphaMode == .Opaque and opaque.ior == 1.5)

    let mirror = fixture.materialOf("newmtl m\nKd 0 0 0\nKs 0.9 0.8 0.7\nillum 3\n")
    Swag.require(mirror.metallic == 1 and mirror.baseColor == Vector4{0.9, 0.8, 0.7, 1})
    Swag.require(fixture.materialOf("newmtl m\nKd 0 0 0\nKs 0.9 0.8 0.7\nillum 2\n").metallic == 0)
}

// Scalar maps end in the channels the renderer reads.
#test
{
    var fixture = Fixture.create()
    fixture.paint("rough.png", [64, 64, 64, 255])
    fixture.paint("metal.png", [200, 200, 200, 255])
    fixture.paint("packed.png", [10, 20, 30, 255])

    let packed = fixture.texelOf("newmtl m\nPm 0\nPr 0\nmap_Pr rough.png\nmap_Pm metal.png\n", .MetallicRoughness)
    Swag.require(packed.g == 64 and packed.b == 200)
    let both = fixture.materialOf("newmtl m\nPm 0\nPr 0\nmap_Pr rough.png\nmap_Pm metal.png\n")
    Swag.require(both.metallic == 1 and both.roughness == 1)

    // A roughness alone uses its file, and a metalness alone keeps the scalar roughness.
    let rough = fixture.materialOf("newmtl m\nmap_Pr rough.png\n")
    Swag.require(rough.roughness == 1 and rough.metallic == 0 and rough.texture(.MetallicRoughness).isPresent())
    let metal = fixture.materialOf("newmtl m\nPr 0.5\nmap_Pm -imfchan r metal.png\n")
    Swag.require(metal.roughness == 0.5 and metal.metallic == 1)
    let missing = fixture.materialOf("newmtl m\nPm 0.5\nmap_Pr rough.png\nmap_Pm none.png\n")
    Swag.require(missing.metallic == 0.5 and not missing.texture(.MetallicRoughness).isPresent())

    for directive in ["map_RMA", "map_ORM"]
    {
        let library  = Format.toString("newmtl m\n% packed.png\n", directive)
        let material = fixture.materialOf(library)
        let texel    = fixture.texelOf(library, .MetallicRoughness)
        let isOrm    = directive == "map_ORM"
        Swag.require(texel.r == (isOrm ? 10 : 30) and
                     texel.g == (isOrm ? 20 : 10) and
                     texel.b == (isOrm ? 30 : 20),
                     directive)
        Swag.require(material.texture(.Occlusion).texture == material.texture(.MetallicRoughness).texture, directive)
    }

    // An exponent of 30 is a roughness of 0.5, and half of it is a rougher surface.
    let shiny = fixture.texelOf("newmtl m\nNs 119.53125\nmap_Ns rough.png\n", .MetallicRoughness)
    Swag.require(shiny.g >= 127 and shiny.g <= 128 and shiny.b == 255)

    // Sheen is read as an sRGB color: a linear 64 is stored as 137.
    Swag.require(fixture.texelOf("newmtl m\nmap_Ps rough.png\n", .SheenColor).r == 137)

    // The alpha of an image is its opacity when it has some.
    fixture.paint("leaf.png", [250, 250, 250, 40])
    Swag.require(fixture.texelOf("newmtl m\nmap_d leaf.png\n", .Opacity).r == 40)
    Swag.require(fixture.texelOf("newmtl m\nmap_d rough.png\n", .Opacity).r == 64)

    // Every derived image is left out of streaming, and has an entry beside the compressed ones.
    discard fixture.materialOf("newmtl m\nmap_Kd rough.png\nmap_Pm metal.png\n")
    let deferred = fixture.load({deferImageFiles: true})
    Swag.require(deferred.images.count == 2 and deferred.imageFiles.count == 2 and deferred.images[1].isValid())
    Swag.require(fixture.load({maxImagePixels: 0, maxImageBytes: 2}).triangleCount() == 1)
}

// Every option is consumed, before or after the name, and names are found as published files write them.
#test
{
    var fixture = Fixture.create()
    fixture.paint("textures/Wood 1#2.png", [128, 128, 255, 255])
    fixture.paint("textures/gray.png", [90, 90, 90, 255])
    let lines: [?] string = [
        "map_Kd textures/Wood 1#2.png",
        "Map_kd -blendu on -blendv off -cc off -boost 1.5 -mm 0 1 -texres 512 -type sphere -t 0 0 0 -o 0 0 0 -s 1 1 1 -future 2 3 textures/Wood 1#2.png",
        "map_KD TEXTURES\\wood 1#2.PNG   # oak",
        "map_Kd ./textures/Wood 1#2.png -bm 1"]
    for line in lines
    {
        let color = fixture.texelOf(Format.toString("newmtl m\n%\n", line), .BaseColor)
        Swag.require(color.b == 255, line)
    }

    // A file moved next to the model is found by its name alone, and a black factor does not hide it.
    fixture.paint("Wood 1#2.png", [128, 128, 255, 255])
    let moved = fixture.materialOf("newmtl m\nKd 0 0 0\nmap_Kd \"D:\\work\\Wood 1#2.png\" -clamp off\n")
    Swag.require(moved.texture(.BaseColor).isPresent() and moved.baseColor == Vector4{1, 1, 1, 1})

    // Normals named in `bump` are used as they are, and heights are converted.
    let normal = fixture.texelOf("newmtl m\nbump textures/Wood 1#2.png -bm 0.5\n", .Normal)
    Swag.require(normal.r == 128 and normal.b == 255)
    Swag.require(fixture.materialOf("newmtl m\nbump textures/Wood 1#2.png -bm 0.5\n").normalScale == 0.5)
    Swag.require(fixture.texelOf("newmtl m\nmap_bump textures/gray.png\n", .Normal).b == 255)

    discard fixture.materialOf("newmtl m\nbump textures/gray.png\nnorm textures/Wood 1#2.png\n")
    Swag.require(fixture.load().images.count == 1)

    let clamped = fixture.materialOf("newmtl m\nmap_Kd -s 2 -o 0.5 -clamp on textures/gray.png\n").texture(.BaseColor)
    Swag.require(clamped.transform.scale == Vector2{2, 1} and clamped.transform.offset == Vector2{0.5, 0})
}

// Materials without a map draw faces with and without coordinates in one primitive.
#test
{
    let scene     = expect Scene.decode("v 0 0 0\nv 1 0 0\nv 0 1 0\nvt 0 0\nusemtl m\nf 1/1 2/1 3/1\nf 1 2 3\n", "model.obj")
    let primitive = ref scene.meshes[0].primitives[0]
    Swag.require(scene.meshes[0].primitives.count == 1 and primitive.texCoords().count == primitive.positions.count)
}
