#global private

using Core, Core.Math, Pixel

const Square = """
               Geometry: 10, "Geometry::G", "Mesh" {
                   Vertices: *12 {
                       a: 0,0,0,1,0,0,1,1,0,0,1,0
                   }
                   PolygonVertexIndex: *4 {
                       a: 0,1,2,-4
                   }
                   LayerElementUV: 0 {
                       Name: "first"
                       MappingInformationType: "ByVertice"
                       ReferenceInformationType: "Direct"
                       UV: *8 {
                           a: 0,0,1,0,1,1,0,1
                       }
                   }
                   LayerElementUV: 1 {
                       Name: "second"
                       MappingInformationType: "ByVertice"
                       ReferenceInformationType: "Direct"
                       UV: *8 {
                           a: 0,0,2,0,2,2,0,2
                       }
                   }
               }
               Model: 20, "Model::M", "Mesh" {
               }

               """

// Returns a document with a square using material 40.
func document(material, others, connections: string)->String
{
    return Format.toString("""
                           ; FBX 7.4.0 project file
                           Objects: {
                           %
                           Material: 40, "Material::Paint", "" {
                               %
                           }
                           %
                           }
                           Connections: {
                               C: "OO",10,20
                               C: "OO",20,0
                               C: "OO",40,20
                               %
                           }

                           """, Square, material, others, connections)
}

func decode(material, others, connections: string, directory: maybe string = null, options: ImportOptions = {})->Scene fail
{
    let text = document(material, others, connections)
    return try Scene.decode(cast([..] const u8, text.toString()), "paint.fbx", directory, options)
}

func texture(id: s64, content: string)->String
{
    return Format.toString("Texture: %, \"Texture::T%\", \"\" {\n%\n}\n", id, id, content)
}

func paint(scene: *const Scene)->*const Material => ref scene.materials[scene.meshes[0].primitives[0].material]

func near(a, b: f32)->bool => Math.abs(a - b) < 1.0e-4

func encode(color: [..] const u8)->Array!{u8} fail
{
    let image  = Image.create(1, 1, .RGBA8, color)
    let result = try image.encode(".png")
    return result.toArray()
}

#test
{
    // Phong values map the way the OBJ importer maps an MTL library.
    let scene    = expect decode("""
                              ShadingModel: "Phong"
                              Properties70: {
                                  P: "DiffuseColor", "Color", "", "A",0.5,1,0.25
                                  P: "DiffuseFactor", "Number", "", "A",0.5
                                  P: "EmissiveColor", "Color", "", "A",1,0,0
                                  P: "EmissiveFactor", "Number", "", "A",2
                                  P: "SpecularColor", "Color", "", "A",1,1,1
                                  P: "SpecularFactor", "Number", "", "A",0.25
                                  P: "ShininessExponent", "Number", "", "A",6
                                  P: "TransparentColor", "Color", "", "A",1,1,1
                                  P: "TransparencyFactor", "Number", "", "A",0.25
                              }
                              """, "", "")
    let material = paint(ref scene)
    Swag.require(material.name == "Paint" and material.metallic == 0)
    Swag.require(material.baseColor == Vector4{0.25, 0.5, 0.125, 0.75} and material.alphaMode == .Blend)
    Swag.require(material.emissive == Vector3{2, 0, 0} and near(material.roughness, 0.707107))
    Swag.require(material.specular.color == Vector3{0.25, 0.25, 0.25})
}

#test
{
    // An explicit opacity wins, even when padded, and a transparency of one alone means nothing.
    let padded = expect decode("""
                               Properties70: {
                                   P: "TransparencyFactor", "Number", "", "A",1
                                   P: "Opacity", "Number", "", "A",0.5,0,0
                               }
                               """, "", "")
    Swag.require(paint(ref padded).baseColor.w == 0.5)
    let opaque = expect decode("Properties70: {\nP: \"TransparencyFactor\", \"Number\", \"\", \"A\",1\n}", "", "")
    Swag.require(paint(ref opaque).baseColor.w == 1 and paint(ref opaque).alphaMode == .Opaque)
}

#test
{
    // Embedded content is Base64 in an ASCII file. The texture names its coordinate set and its
    // placement, seen here from the top-left origin.
    let bytes   = expect encode([200_u8, 100, 50, 255])
    let encoded = Base64.encode(bytes.toSlice())
    let content = Format.toString("""
                                  Properties70: {
                                      P: "UVSet", "KString", "", "","second"
                                      P: "WrapModeU", "enum", "", "",1
                                      P: "Scaling", "Vector", "", "A",0.5,0.25,1
                                      P: "Translation", "Vector", "", "A",0.25,0,0
                                  }
                                  """)
    var others  = texture(50, content)
    others.append(Format.toString("Video: 51, \"Video::V\", \"Clip\" {\nContent: ,\n\"%\",\"%\"\n}\n", encoded.toString()[until 8], encoded.toString()[8 to]))
    let scene     = expect decode("Properties70: {\nP: \"DiffuseFactor\", \"Number\", \"\", \"A\",0.5\n}", others, "C: \"OP\",50,40,\"DiffuseColor\"\nC: \"OO\",51,50")
    let material  = paint(ref scene)
    let reference = material.texture(.BaseColor)
    Swag.require(reference.isPresent() and reference.texCoord == 1)
    Swag.require(material.baseColor == Vector4{0.5, 0.5, 0.5, 1})
    Swag.require(scene.images[scene.imageOf(reference)].pixelColor(0, 0).r == 200)
    Swag.require(scene.samplerOf(reference).wrapS == .ClampToEdge and scene.samplerOf(reference).wrapT == .Repeat)

    // The image covers U from 0.25 to 0.75 and the bottom quarter of V.
    let low  = reference.transform.apply({0.25, 1})
    let high = reference.transform.apply({0.75, 0.75})
    Swag.require(near(low.x, 0) and near(low.y, 1) and near(high.x, 1) and near(high.y, 0))
}

#test
{
    // External files are read next to the document, by relative path or by name alone.
    let root   = makeTestPath("fbx")
    let folder = Path.combine(root, "model")
    expect Directory.create(Path.combine(folder, "maps"), recurse: true)
    defer discard catch Directory.delete(root, recurse: true)
    let outside = Path.combine(root, "secret.png")
    let secret  = Image.create(1, 1, .RGBA8, [9_u8, 9, 9, 255])
    expect secret.save(outside)
    let near1 = Image.create(1, 1, .RGBA8, [10_u8, 20, 30, 255])
    let near2 = Image.create(1, 1, .RGBA8, [40_u8, 50, 60, 255])
    expect near1.save(Path.combine(folder, "maps", "one.png"))
    expect near2.save(Path.combine(folder, "two.png"))

    func imageFor(stated, folder: string)->s32
    {
        let others   = texture(50, stated)
        let scene    = expect decode("Properties70: {\nP: \"DiffuseColor\", \"Color\", \"\", \"A\",0.5,0.5,0.5\n}", others, "C: \"OP\",50,40,\"DiffuseColor\"", folder)
        let material = paint(ref scene)
        let base     = material.texture(.BaseColor)
        if not base.isPresent()
        {
            // The scalar color stays when the texture is missing.
            Swag.require(material.baseColor == Vector4{0.5, 0.5, 0.5, 1})
            return -1
        }

        return scene.images[scene.imageOf(base)].pixelColor(0, 0).r
    }

    Swag.require(imageFor("RelativeFilename: \"maps\\one.png\"", folder.toString()) == 10)
    Swag.require(imageFor("FileName: \"C:\\Users\\artist\\two.png\"", folder.toString()) == 40)
    Swag.require(imageFor("RelativeFilename: \"missing.png\"", folder.toString()) == -1)

    // A path never leaves the directory of the document.
    let parent = "RelativeFilename: \"../secret.png\""
    let direct = Format.toString("FileName: \"%\"", outside)
    Swag.require(imageFor(parent, folder.toString()) == -1)
    Swag.require(imageFor(direct, folder.toString()) == -1)

    // Streaming keeps the file instead of its pixels.
    let deferred = expect decode("", texture(50, "RelativeFilename: \"two.png\""), "C: \"OP\",50,40,\"DiffuseColor\"", folder, {deferImageFiles: true})
    Swag.require(deferred.imageFiles.count == 1 and deferred.imageFiles[0].path == Path.combine(folder, "two.png"))
}

#test
{
    // Maya's standard surface, with its metalness and roughness maps packed in one image.
    let gray    = expect encode([64_u8, 64, 64, 255])
    let encoded = Base64.encode(gray.toSlice())
    var others  = texture(50, "")
    others.append(Format.toString("Video: 51, \"Video::V\", \"Clip\" {\nContent: , \"%\"\n}\n", encoded))
    let scene    = expect decode("""
                              ShadingModel: "unknown"
                              Properties70: {
                                  P: "Maya|base", "Float", "", "A",0.5
                                  P: "Maya|baseColor", "Vector3D", "Vector", "A",1,0.5,0
                                  P: "Maya|metalness", "Float", "", "A",0.75
                                  P: "Maya|specularRoughness", "Float", "", "A",0.25
                                  P: "Maya|emission", "Float", "", "A",2
                                  P: "Maya|emissionColor", "Vector3D", "Vector", "A",0,1,0
                                  P: "Maya|coat", "Float", "", "A",1
                              }
                              """, others, "C: \"OP\",50,40,\"Maya|specularRoughness\"\nC: \"OO\",51,50")
    let material = paint(ref scene)
    Swag.require(material.baseColor == Vector4{0.5, 0.25, 0, 1} and material.emissive == Vector3{0, 2, 0})
    Swag.require(material.metallic == 0.75 and material.roughness == 1 and material.clearcoat.factor == 1)
    let pixel = scene.images[scene.imageOf(material.texture(.MetallicRoughness))].pixelColor(0, 0)
    Swag.require(pixel.g == 64 and pixel.b == 255)
}

#test
{
    // Stingray writes a switch next to each map.
    let gray    = expect encode([64_u8, 64, 64, 255])
    let encoded = Base64.encode(gray.toSlice())
    var others  = texture(50, "")
    others.append(Format.toString("Video: 51, \"Video::V\", \"Clip\" {\nContent: , \"%\"\n}\n", encoded))
    for enabled in 2
    {
        let material = Format.toString("""
                                       Properties70: {
                                           P: "Maya|TEX_color_map", "Vector3D", "Vector", "A",0,0,0
                                           P: "Maya|use_color_map", "Float", "", "A",%
                                           P: "Maya|base_color", "Vector3D", "Vector", "A",0,1,0
                                           P: "Maya|roughness", "Float", "", "A",0.125
                                       }
                                       """, enabled)
        let scene    = expect decode(material, others, "C: \"OP\",50,40,\"Maya|TEX_color_map\"\nC: \"OO\",51,50")
        let result   = paint(ref scene)
        Swag.require(result.texture(.BaseColor).isPresent() == (enabled == 1) and result.roughness == 0.125)
        Swag.require(result.baseColor == (enabled ? Vector4{1, 1, 1, 1} : Vector4{0, 1, 0, 1}))
    }
}

// Returns the first texel of the metalness and roughness image, and the material, of a 3ds Max
// material with the gray 64 connected to `map`.
func maxMaterial(properties, map: string)->{material: Material, pixel: Color}
{
    let gray    = expect encode([64_u8, 64, 64, 255])
    let encoded = Base64.encode(gray.toSlice())
    var others  = texture(50, "")
    others.append(Format.toString("Video: 51, \"Video::V\", \"Clip\" {\nContent: , \"%\"\n}\n", encoded))
    let scene    = expect decode(Format.toString("Properties70: {\n%\n}", properties), others, map.count ? Format.toString("C: \"OP\",50,40,\"%\"\nC: \"OO\",51,50", map).toString() : "")
    let material = deref paint(ref scene)
    let packed   = material.texture(.MetallicRoughness)
    return {material, packed.isPresent() ? scene.images[scene.imageOf(packed)].pixelColor(0, 0) : Color{}}
}

#test
{
    // The material of 3ds Max states a roughness, or a glossiness when a switch is one, in its map too.
    const Metal = "P: \"3dsMax|main|baseColor\", \"ColorAndAlpha\", \"\", \"A\",0.5,0.25,0,1\nP: \"3dsMax|main|metalness\", \"Float\", \"\", \"A\",0.5\nP: \"3dsMax|main|roughness\", \"Float\", \"\", \"A\",0.25\nP: \"3dsMax|main|useGlossiness\", \"Integer\", \"\", \"A\",%"
    let rough = maxMaterial(Format.toString(Metal, 2), "")
    let gloss = maxMaterial(Format.toString(Metal, 1), "")
    Swag.require(rough.material.baseColor == Vector4{0.5, 0.25, 0, 1} and rough.material.metallic == 0.5)
    Swag.require(rough.material.roughness == 0.25 and gloss.material.roughness == 0.75)
    Swag.require(maxMaterial(Format.toString(Metal, 2), "3dsMax|main|Roughness_Map").pixel.g == 64)
    Swag.require(maxMaterial(Format.toString(Metal, 1), "3dsMax|main|Roughness_Map").pixel.g == 191)

    // The other material states the light its surface reflects straight on, 4 percent by default here.
    const Reflective = "P: \"3dsMax|main|baseColor\", \"ColorAndAlpha\", \"\", \"A\",0.5,0.25,0,1\nP: \"3dsMax|main|Specular\", \"ColorAndAlpha\", \"\", \"A\",0.04,0.08,0,1\nP: \"3dsMax|main|glossiness\", \"Float\", \"\", \"A\",0.25\nP: \"3dsMax|main|useGlossiness\", \"Integer\", \"\", \"A\",1"
    let specular = maxMaterial(Reflective, "")
    Swag.require(specular.material.metallic == 0 and specular.material.roughness == 0.75)
    Swag.require(specular.material.specular.color.distanceTo({1, 2, 0}) < 1.0e-4)

    let physical = maxMaterial("""
                               P: "3dsMax|Parameters|base_color", "Vector4D", "", "A",1,1,1,1
                               P: "3dsMax|Parameters|roughness", "Float", "", "A",0.25
                               P: "3dsMax|Parameters|roughness_inv", "Bool", "", "A",1
                               P: "3dsMax|Parameters|coat_roughness", "Float", "", "A",0.5
                               P: "3dsMax|Parameters|coat_roughness_inv", "Bool", "", "A",0
                               """, "")
    Swag.require(physical.material.roughness == 0.75 and physical.material.clearcoat.roughness == 0.5)
}

#test
{
    // A quarter turn combines with a scale that differs along the axes: the image, half as wide and
    // a quarter as high as the square, turns around its lower-left corner.
    let bytes   = expect encode([200_u8, 100, 50, 255])
    let encoded = Base64.encode(bytes.toSlice())
    var others  = texture(50, "Properties70: {\nP: \"Scaling\", \"Vector\", \"\", \"A\",0.5,0.25,1\nP: \"Rotation\", \"Vector\", \"\", \"A\",0,0,90\nP: \"Translation\", \"Vector\", \"\", \"A\",0.25,0,0\n}")
    others.append(Format.toString("Video: 51, \"Video::V\", \"Clip\" {\nContent: , \"%\"\n}\n", encoded))
    let scene     = expect decode("", others, "C: \"OP\",50,40,\"DiffuseColor\"\nC: \"OO\",51,50")
    let transform = paint(ref scene).texture(.BaseColor).transform
    let origin    = transform.apply({0.25, 1})
    let right     = transform.apply({0.25, 0.5})
    let top       = transform.apply({0, 1})
    Swag.require(near(origin.x, 0) and near(origin.y, 1))
    Swag.require(near(right.x, 1) and near(right.y, 1) and near(top.x, 0) and near(top.y, 0))
}

#test
{
    // Any other turn skews an image that is scaled unevenly: it is scaled to half its width and a
    // quarter of its height, then turned by 30 degrees around its lower-left corner.
    let bytes   = expect encode([200_u8, 100, 50, 255])
    let encoded = Base64.encode(bytes.toSlice())
    var others  = texture(50, "Properties70: {\nP: \"Scaling\", \"Vector\", \"\", \"A\",0.5,0.25,1\nP: \"Rotation\", \"Vector\", \"\", \"A\",0,0,30\nP: \"Translation\", \"Vector\", \"\", \"A\",0.25,0.125,0\n}")
    others.append(Format.toString("Video: 51, \"Video::V\", \"Clip\" {\nContent: , \"%\"\n}\n", encoded))
    let scene     = expect decode("", others, "C: \"OP\",50,40,\"DiffuseColor\"\nC: \"OO\",51,50")
    let transform = paint(ref scene).texture(.BaseColor).transform
    let cosine    = Math.cos(Math.toRadians(30_f32))
    let sine      = 0.5_f32
    for corner in [Vector2{0, 0}, Vector2{1, 0}, Vector2{0, 1}, Vector2{1, 1}]
    {
        let scaled  = Vector2{corner.x * 0.5, corner.y * 0.25}
        let surface = Vector2{0.25 + cosine * scaled.x - sine * scaled.y, 0.125 + sine * scaled.x + cosine * scaled.y}
        let read    = transform.apply({surface.x, 1 - surface.y})
        Swag.require(near(read.x, corner.x) and near(read.y, 1 - corner.y))
    }

    Swag.require(transform.skew != 0 and not transform.isIdentity())
}

// Returns the first texel of the metalness and roughness image, and the material, of a Phong
// material with gray images connected to `maps`, written by Blender or not.
func phongMaterial(properties: string, maps: [..] const string, isBlender: bool)->{material: Material, pixel: Color, ignored: Array!{String}}
{
    var others, links: String
    for name, index in maps
    {
        let level   = cast(u8, Math.min(64 << index, 255))
        let gray    = expect encode([level, level, level, 255])
        let encoded = Base64.encode(gray.toSlice())
        let id      = 50 + cast(s64, index) * 2
        others.append(texture(id, ""))
        others.append(Format.toString("Video: %, \"Video::V\", \"Clip\" {\nContent: , \"%\"\n}\n", id + 1, encoded))
        links.append(Format.toString("C: \"OP\",%,40,\"%\"\nC: \"OO\",%,%\n", id, name, id + 1, id))
    }

    var text = document(Format.toString("ShadingModel: \"Phong\"\nProperties70: {\n%\n}", properties), others, links)
    if isBlender
    {
        text.append("Creator: \"Blender (stable FBX IO) - 4.2.0\"\n")
    }

    let scene    = expect Scene.decode(cast([..] const u8, text.toString()), "phong.fbx")
    let material = deref paint(ref scene)
    let packed   = material.texture(.MetallicRoughness)
    return {material, packed.isPresent() ? scene.images[scene.imageOf(packed)].pixelColor(0, 0) : Color{}, scene.ignoredExtensions}
}

#test
{
    // The image of a highlight holds shares of the exponent beside it.
    const Shiny = "P: \"ShininessExponent\", \"Number\", \"\", \"A\",100"
    let shiny = phongMaterial(Shiny, ["ShininessExponent"], false)
    let level = Math.sqrt(Math.sqrt(2 / (100 * 64 / 255_f32 + 2)))
    Swag.require(shiny.material.roughness == 1 and shiny.material.metallic == 0)
    Swag.require(shiny.pixel.b == 255 and Math.abs(cast(f32, shiny.pixel.g) - level * 255) <= 1)
    Swag.require(shiny.ignored.isEmpty())

    // An image of the surroundings has no place in a material, and is named.
    let mirror = phongMaterial(Shiny, ["ReflectionColor", "DiffuseColor", "ReflectionColor"], false)
    Swag.require(mirror.material.texture(.BaseColor).isPresent() and not mirror.material.texture(.MetallicRoughness).isPresent())
    Swag.require(mirror.ignored.count == 1 and mirror.ignored[0] == "FBX ReflectionColor map")
}

#test
{
    // Blender stores its metallic surface under the names of a Phong one.
    const Surface = "P: \"Shininess\", \"Number\", \"\", \"A\",36\nP: \"ReflectionFactor\", \"Number\", \"\", \"A\",0.75\nP: \"SpecularFactor\", \"Number\", \"\", \"A\",0.25"
    let plain = phongMaterial(Surface, [], true)
    Swag.require(near(plain.material.roughness, 0.4) and plain.material.metallic == 0.75)
    Swag.require(plain.material.specular.color == Vector3{1, 1, 1})

    let mapped = phongMaterial(Surface, ["ReflectionFactor", "Shininess"], true)
    Swag.require(mapped.material.roughness == 1 and mapped.material.metallic == 1)
    Swag.require(mapped.pixel.b == 64 and mapped.pixel.g == 128 and mapped.ignored.isEmpty())
}

#test
{
    // The lowest layer of a texture stays, and the others are named.
    let bytes   = expect encode([200_u8, 100, 50, 255])
    let encoded = Base64.encode(bytes.toSlice())
    var others  = texture(50, "")
    others.append(texture(52, ""))
    others.append(Format.toString("Video: 51, \"Video::V\", \"Clip\" {\nContent: , \"%\"\n}\nLayeredTexture: 60, \"LayeredTexture::L\", \"\" {\n}\n", encoded))
    let scene = expect decode("", others, "C: \"OP\",60,40,\"DiffuseColor\"\nC: \"OO\",50,60\nC: \"OO\",52,60\nC: \"OO\",51,50")
    Swag.require(paint(ref scene).texture(.BaseColor).isPresent())
    Swag.require(scene.ignoredExtensions.count == 1 and scene.ignoredExtensions[0] == "FBX texture layers")
}
