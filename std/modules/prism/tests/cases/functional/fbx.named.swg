#global private

using Core, Core.Math

// Documents of version 6.1, which know their objects by name.

const Epsilon = 1.0e-3_f32

const Second = 46186158000_s64     // Units of time in one second.

const Square = """
               Vertices: 0,0,0,1,0,0,1,1,0
                         ,0,1,0
               PolygonVertexIndex: 0,1,2,-4

               """

// Returns a document in meters with Y up.
func document(objects, connections, channels: string)->String
{
    return Format.toString("""
                           ; FBX 6.1.0 project file
                           FBXHeaderExtension: {
                               FBXVersion: 6100
                           }
                           Objects: {
                               %
                               GlobalSettings: {
                                   Properties60: {
                                       Property: "UnitScaleFactor", "double", "",100
                                   }
                               }
                           }
                           Connections: {
                               %
                           }
                           Takes: {
                               Current: "Walk"
                               Take: "Walk" {
                                   LocalTime: 0,%
                                   Model: "Model::A" {
                                       %
                                   }
                               }
                           }

                           """, objects, connections, Second * 2, channels)
}

func decode(objects, connections: string, channels = "")->Scene fail
{
    let text = document(objects, connections, channels)
    return try Scene.decode(cast([..] const u8, text.toString()), "old.fbx")
}

func modelOf(name, class, content: string, properties = "")->String
{
    return Format.toString("Model: \"Model::%\", \"%\" {\nProperties60: {\n%\n}\n%\n}\n", name, class, properties, content)
}

func link(child, parent: string)->String => Format.toString("Connect: \"OO\", \"%\", \"%\"\n", child, parent)

const RootA = "Connect: \"OO\", \"Model::A\", \"Model::Scene\"\n"

func near(a, b: Vector3)->bool => a.distanceTo(b) < Epsilon

func samplerOf(scene: *const Scene, path: AnimationPath)->*const AnimationSampler
{
    let clip = ref scene.animations[0]
    for channel in clip.channels where channel.path == path
    {
        return ref clip.samplers[channel.sampler]
    }

    Swag.require(false)
    return ref clip.samplers[0]
}

#test
{
    // A model holds its geometry, whose lists can go on after a line that starts with a comma, and
    // its parent places it.
    var objects = modelOf("A", "Null", "", "Property: \"Lcl Translation\", \"Lcl Translation\", \"A+\",0,5,0")
    objects.append(modelOf("B", "Mesh", Square, "Property: \"Lcl Scaling\", \"Lcl Scaling\", \"A+\",2,2,2"))
    objects.append("Material: \"Material::Paint\", \"\" {\nShadingModel: \"lambert\"\nProperties60: {\nProperty: \"DiffuseColor\", \"ColorRGB\", \"\",1,0.5,0\n}\n}\n")

    // The cameras of the viewports belong to no scene.
    objects.append(modelOf("Producer Top", "Camera", ""))
    var links = String.from(RootA)
    links.append(link("Model::B", "Model::A"))
    links.append(link("Material::Paint", "Model::B"))
    let scene  = expect decode(objects, links)
    let worlds = scene.worldTransforms()
    Swag.require(scene.nodes.count == 2 and scene.cameras.isEmpty() and scene.triangleCount() == 2)
    Swag.require(scene.nodes[1].name == "B" and near(worlds[1].transformPoint({1, 1, 0}), {2, 7, 0}))
    let color = scene.materials[scene.meshes[0].primitives[0].material].baseColor
    Swag.require(near({color.x, color.y, color.z}, {1, 0.5, 0}))
}

#test
{
    // The light of a model is a part of it.
    let properties = "Property: \"LightType\", \"enum\", \"N\",2\nProperty: \"Intensity\", \"Number\", \"AN\",200\nProperty: \"Cone angle\", \"Number\", \"AN\",90\nProperty: \"HotSpot\", \"Number\", \"AN\",30"
    let scene      = expect decode(modelOf("A", "Light", "", properties), RootA)
    let light      = ref scene.lights[0]
    Swag.require(light.kind == .Spot and light.intensity == 2)
    Swag.require(Math.abs(light.outerConeAngle.toDegrees() - 45) < Epsilon)
    Swag.require(Math.abs(light.innerConeAngle.toDegrees() - 15) < Epsilon)
}

// Returns where model A is on each axis after `time` seconds of the curve `keys` along X.
func movedBy(keys: string, time: f32)->Vector3
{
    let channels = Format.toString("""
                                   Channel: "Transform" {
                                       Channel: "T" {
                                           Channel: "X" {
                                               Default: 9
                                               KeyVer: 4005
                                               KeyCount: 2
                                               %
                                           }
                                           Channel: "Y" {
                                               Default: 4
                                           }
                                       }
                                       Channel: "R" {
                                           Channel: "X" {
                                               Default: 0
                                           }
                                       }
                                   }
                                   """, keys)
    let scene    = expect decode(modelOf("A", "Null", ""), RootA, channels)
    Swag.require(scene.animations.count == 1 and
                 scene.animations[0].name == "Walk" and
                 scene.animations[0].channels.count == 1)
    var result: [3] f32
    sampleValues(samplerOf(ref scene, .Translation), time, result)
    return {result[0], result[1], result[2]}
}

#test
{
    // The keys of a take mix times, values and letters. An axis without a key keeps its value.
    let line = Format.toString("Key: 0,1,L,%,5,L", Second)
    Swag.require(near(movedBy(line, 0.5), {3, 4, 0}) and near(movedBy(line, 2), {5, 4, 0}))

    // The list can start on the line after its name.
    let below = Format.toString("Key:\n0,1,L\n,%,5,L", Second)
    Swag.require(near(movedBy(below, 0.5), {3, 4, 0}))

    let step = Format.toString("Key: 0,1,C,s,%,5,C,s", Second)
    let next = Format.toString("Key: 0,1,C,n,%,5,C,n", Second)
    Swag.require(near(movedBy(step, 0.5), {1, 4, 0}) and near(movedBy(next, 0.5), {5, 4, 0}))

    // Stated slopes, with or without the reach of the tangents, and an automatic key.
    let eased = Format.toString("Key: 0,0,U,s,0,0,n,%,2,U,s,0,0,n", Second)
    let steep = Format.toString("Key: 0,0,U,s,4,-4,a,0.333333,0.333333,%,0,U,s,0,0,n", Second)
    let level = Format.toString("Key: 0,0,U,a,n,%,2,U,a,n", Second)
    Swag.require(near(movedBy(eased, 0.25), {0.3125, 4, 0}) and near(movedBy(steep, 0.5), {1, 4, 0}))
    Swag.require(near(movedBy(level, 0.25), {0.3125, 4, 0}))

    let repeated = Format.toString("Key: 0,1,L,%,5,L\nPost-Extrapolation: {\nType: A\nRepetition: -1\n}", Second)
    Swag.require(near(movedBy(repeated, 1.5), {7, 4, 0}))
}

#test
{
    // Damaged keys are refused.
    for keys in ["Key: 0,1", "Key: 0,1,U", "Key: 0,1,U,s,1", "Key: 0,1,U,s,1,2,a", "Key: 0,1,X", "Key: 0,1,L,0,2,L", "Key: 0,L,L", "Key: 0,1,U,p"]
    {
        let channels = Format.toString("Channel: \"Transform\" {\nChannel: \"T\" {\nChannel: \"X\" {\n%\n}\n}\n}", keys)
        requireError(try decode(modelOf("A", "Null", ""), RootA, channels), Errors.InvalidFormatError)
    }
}

#test
{
    // A blend shape is stored in the model, which holds its percentage under the name of the shape.
    let shape = "Shape: \"Up\" {\nIndexes: 2,3\nVertices: 0,1,0,0,2,0\nNormals: 0,0,0,0,0,0\n}\n"
    var mesh  = String.from(Square)
    mesh.append(shape)
    let model  = modelOf("A", "Mesh", mesh, "Property: \"Up\", \"Number\", \"A+N\",25")
    let scene  = expect decode(model, RootA, Format.toString("Channel: \"Up\" {\nKey: 0,0,L,%,100,L\n}", Second))
    let target = ref scene.meshes[0].primitives[0].targets[0]
    Swag.require(scene.meshes[0].weights[0] == 0.25 and target.positions[3] == Vector3{0, 2, 0})
    var weight: [1] f32
    sampleValues(samplerOf(ref scene, .Weights), 0.5, weight)
    Swag.require(Math.abs(weight[0] - 0.5) < Epsilon)

    // A file cut anywhere, or with a number out of range, fails or gives a scene.
    let whole = document(model, RootA, Format.toString("Channel: \"Up\" {\nKey: 0,0,L,%,100,L\n}", Second))
    let bytes = cast([..] const u8, whole.toString())
    for count in bytes.count
    {
        discard catch Scene.decode(bytes[until count], "cut.fbx")
        if Latin1.isDigit(bytes[count])
        {
            for number in ["-1", "4294967296", "1e300"]
            {
                var damaged = String.from(whole.toString()[until count])
                damaged.append(number)
                damaged.append(whole.toString()[count + 1 until whole.count])
                discard catch Scene.decode(cast([..] const u8, damaged.toString()), "damaged.fbx")
            }
        }
    }
}

#test
{
    // A skin is connected to the model holding the mesh.
    var objects = modelOf("A", "Mesh", Square)
    objects.append(modelOf("Bone", "LimbNode", ""))
    objects.append("Deformer: \"Deformer::Skin\", \"Skin\" {\n}\n")
    objects.append("Deformer: \"SubDeformer::Cluster\", \"Cluster\" {\nIndexes: 0,1,2,3\nWeights: 1,1,1,1\nTransform: 1,0,0,0,0,1,0,0,0,0,1,0,0,-1,0,1\n}\n")
    var links = String.from(RootA)
    links.append(link("Model::Bone", "Model::Scene"))
    links.append(link("Deformer::Skin", "Model::A"))
    links.append(link("SubDeformer::Cluster", "Deformer::Skin"))
    links.append(link("Model::Bone", "SubDeformer::Cluster"))
    let scene = expect decode(objects, links)
    Swag.require(scene.skins.count == 1 and scene.skins[0].joints.count == 1)
    Swag.require(scene.nodes[scene.skins[0].joints[0]].name == "Bone")
    Swag.require(near(scene.skins[0].inverseBindMatrices[0].transformPoint({}), {0, -1, 0}))
}

#test
{
    // The geometry says which of the textures of its model covers each polygon, so each material.
    func imageOf(red: u8)->String
    {
        let image = Pixel.Image.create(1, 1, .RGBA8, [red, 0, 0, 255])
        let bytes = expect image.encode(".png")
        return Base64.encode(bytes.toArray().toSlice())
    }

    let layers  = """
                 Vertices: 0,0,0,1,0,0,1,1,0,0,1,0
                 PolygonVertexIndex: 0,1,-3,0,2,-4
                 LayerElementUV: 0 {
                     MappingInformationType: "ByVertice"
                     ReferenceInformationType: "Direct"
                     UV: 0,0,1,0,1,1,0,1
                 }
                 LayerElementMaterial: 0 {
                     MappingInformationType: "ByPolygon"
                     ReferenceInformationType: "IndexToDirect"
                     Materials: 1,0
                 }
                 LayerElementTexture: 0 {
                     MappingInformationType: "ByPolygon"
                     ReferenceInformationType: "IndexToDirect"
                     TextureId: 0,1
                 }
                 """
    var objects = modelOf("A", "Mesh", layers)
    var links   = String.from(RootA)
    for name, index in ["One", "Two"]
    {
        objects.append(Format.toString("Material: \"Material::%\", \"\" {\n}\nTexture: \"Texture::%\", \"\" {\n}\nVideo: \"Video::%\", \"Clip\" {\nContent: , \"%\"\n}\n", name, name, name, imageOf(100 + cast(u8, index))))
        links.append(link(Format.toString("Material::%", name), "Model::A"))
        links.append(link(Format.toString("Texture::%", name), "Model::A"))
        links.append(link(Format.toString("Video::%", name), Format.toString("Texture::%", name)))
    }

    let scene = expect decode(objects, links)
    Swag.require(scene.materials.count == 2)
    for material in scene.materials
    {
        let red = scene.images[scene.imageOf(material.texture(.BaseColor))].pixelColor(0, 0).r
        Swag.require(red == (material.name == "One" ? 101 : 100))
    }

    // A negative index stands for no texture.
    objects.replace("TextureId: 0,1", "TextureId: -1,1")
    let partial = expect decode(objects, links)
    for material in partial.materials
    {
        Swag.require(material.texture(.BaseColor).isPresent() == (material.name == "One"))
    }

    // A second list gives its texture to what the first one leaves bare, and is named when it covers
    // the texture of the first one.
    Swag.require(partial.ignoredExtensions.isEmpty())
    const Above = "TextureId: -1,1\n}\nLayerElementTexture: 1 {\nTextureId: %"
    objects.replace("TextureId: -1,1", Format.toString(Above, "0,-1"))
    let filled = expect decode(objects, links)
    Swag.require(filled.ignoredExtensions.isEmpty())
    for material in filled.materials
    {
        let red = filled.images[filled.imageOf(material.texture(.BaseColor))].pixelColor(0, 0).r
        Swag.require(red == (material.name == "One" ? 101 : 100))
    }

    objects.replace("TextureId: 0,-1", "TextureId: 0,0")
    let hidden = expect decode(objects, links)
    Swag.require(hidden.ignoredExtensions.count == 1 and hidden.ignoredExtensions[0] == "FBX texture layers")
}
