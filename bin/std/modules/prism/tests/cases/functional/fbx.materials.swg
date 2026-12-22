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
    Swag.require(material.emissive == Vector3{2, 0, 0} and near(material.roughness, 0.5))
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
