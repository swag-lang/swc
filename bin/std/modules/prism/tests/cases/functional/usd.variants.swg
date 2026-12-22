#global private

using Core, Core.Math

func box(material: u32)->Primitive
{
    var result: #returntype
    result.positions.add([Vector3{0, 0, 0}, Vector3{1, 0, 0}, Vector3{0, 1, 0}])
    result.normals.add([Vector3.UnitZ, Vector3.UnitZ, Vector3.UnitZ])
    result.texCoordSets.resize(2)
    result.texCoordSets[0].add([Vector2{0, 0}, Vector2{1, 0}, Vector2{0, 1}])
    result.texCoordSets[1].add([Vector2{0.5, 0}, Vector2{0.75, 0}, Vector2{0, 0.25}])
    result.indices.add([0_u32, 1, 2])
    result.material = material
    return result
}

// Returns the name of the material of `primitive` under the variant named `variant`, or without
// one when it is empty.
func lookOf(scene: Scene, primitive: Primitive, variant: string)->String
{
    if variant.count == 0
    {
        return scene.materials[primitive.material].name
    }

    for name, index in scene.variants where deref name == variant
    {
        return scene.materials[primitive.materialFor(cast(u32, index))].name
    }

    Swag.require(false)
    return {}
}

func primitiveOf(scene: *const Scene, node: string)->*const Primitive
{
    let mesh = scene.nodes[nodeNamed(scene, node)].mesh
    Swag.require(mesh != NoMesh)
    return ref scene.meshes[mesh].primitives[0]
}

// Variants of shared, single, skinned and instanced meshes keep their names and their materials.
#test
{
    var scene: Scene
    for name in ["Plain", "Oak", "Gold", "Glass"]
    {
        scene.materials.add(Material{name: name})
    }

    scene.materials[2].doubleSided = true
    scene.variants.add(["Dark Wood", "metal", "default"])
    for name in ["Shared", "Single", "Fixed", "Crowd"]
    {
        var mesh: Mesh
        mesh.name = name
        mesh.primitives.add(box(0))
        scene.meshes.add(mesh)
    }

    scene.meshes[0].primitives[0].variants.add([VariantMaterial{0, 1}, VariantMaterial{1, 2}])
    scene.meshes[1].primitives[0].variants.add(VariantMaterial{2, 3})
    scene.meshes[3].primitives[0].variants.add(VariantMaterial{0, 3})
    for mesh, index in [0_u32, 0, 1, 2, 3]
    {
        scene.nodes.add(Node{name: Format.toString("Node%", index), mesh: mesh})
        scene.roots.add(cast(u32, index))
    }

    scene.nodes[4].instances.add(Transform3{{5, 0, 0}, Quaternion.Identity, {1, 1, 1}})
    scene.nodes[4].instances.add(Transform3{{9, 0, 0}, Quaternion.Identity, {1, 1, 1}})

    for format in [Usd.FileFormat.Text, .Crate, .Package]
    {
        let read = roundTripUsd(scene, format)
        Swag.require(read.ignoredExtensions.isEmpty())
        Swag.require(read.variants.count == 3)
        Swag.require(read.variants[0] == "Dark Wood" and
                     read.variants[1] == "metal" and
                     read.variants[2] == "default")
        var varying = 0
        for ref mesh in read.meshes
        {
            for ref source in scene.meshes where source.name == mesh.name
            {
                varying += mesh.primitives[0].variants.isEmpty() ? 0 : 1
                for name in ["", "Dark Wood", "metal", "default"]
                {
                    let expected = lookOf(scene, source.primitives[0], name)
                    Swag.require(lookOf(read, mesh.primitives[0], name) == expected)
                }
            }
        }

        Swag.require(varying == 3)
        for ref material in read.materials
        {
            Swag.require(material.doubleSided == (material.name == "Gold"))
        }
    }
}

// The looks of a mesh can read different texture coordinates, and show both of their sides or not.
#test
{
    var scene:  Scene
    let pixels: [4] u8 = [255, 0, 0, 255]
    scene.images.add(Pixel.Image.create(1, 1, .RGBA8, pixels))
    scene.textures.add(Texture{"dot", 0})
    scene.materials.add(Material{name: "First"})
    scene.materials.add(Material{name: "Second", doubleSided: true})
    scene.materials[0].setTexture(.BaseColor, TextureRef{texture: 0})
    scene.materials[1].setTexture(.BaseColor, TextureRef{texture: 0, texCoord: 1})
    scene.variants.add("other")
    scene.meshes.add(Mesh{name: "Card"})
    scene.meshes[0].primitives.add(box(0))
    scene.meshes[0].primitives[0].variants.add(VariantMaterial{0, 1})
    scene.nodes.add(Node{name: "Card", mesh: 0})
    scene.roots.add(0)

    let read      = roundTripUsd(scene, .Package)
    let primitive = ref read.meshes[0].primitives[0]
    Swag.require(primitive.positions.count == 3)
    for variant in [NoMaterial, 0_u32]
    {
        let material = ref read.materials[primitive.materialFor(variant)]
        let source   = ref scene.materials[variant == 0 ? 1 : 0]
        Swag.require(material.name == source.name and material.doubleSided == source.doubleSided)

        let given  = ref scene.meshes[0].primitives[0].texCoordSets[source.texture(.BaseColor).texCoord]
        let actual = ref primitive.texCoordSets[material.texture(.BaseColor).texCoord]
        for texCoord, vertex in deref given
        {
            Swag.require(actual[vertex].isEqualEpsilon(texCoord, 1e-5))
        }
    }
}

// The file of a chair with two finishes, and a scene that places it four times.
const Chairs = """def Xform "World"
                  {
                      def "Red" (instanceable = true
                          references = </Chair>
                          variants = { string finish = "red" }) {}
                      def "Blue" (instanceable = true
                          references = </Chair>
                          variants = { string finish = "blue" }) {}
                      def "Bare" (references = </Chair>) {}
                      def "Kept" (references = </Chair>
                          variants = { string finish = "blue" })
                      {
                          over "Seat" { rel material:binding = </World/Kept/Looks/Red> }
                      }
                  }

                  class "Chair" (variantSets = "finish")
                  {
                      def Mesh "Seat"
                      {
                          int[] faceVertexCounts = [3]
                          int[] faceVertexIndices = [0, 1, 2]
                          point3f[] points = [(0, 0, 0), (1, 0, 0), (0, 1, 0)]
                          texCoord2f[] primvars:st = [(0, 0), (1, 0), (0, 1)] (interpolation = "vertex")
                      }
                      def Scope "Looks"
                      {
                          def Material "Red"
                          {
                              token outputs:surface.connect = </Chair/Looks/Red/S.outputs:surface>
                              def Shader "S"
                              {
                                  uniform token info:id = "UsdPreviewSurface"
                                  color3f inputs:diffuseColor = (1, 0, 0)
                                  token outputs:surface
                              }
                          }
                          def Material "Blue"
                          {
                              token outputs:surface.connect = </Chair/Looks/Blue/S.outputs:surface>
                              def Shader "S"
                              {
                                  uniform token info:id = "UsdPreviewSurface"
                                  color3f inputs:diffuseColor = (0, 0, 1)
                                  token outputs:surface
                              }
                          }
                      }
                      variantSet "finish" = {
                          "red" { over "Seat" { rel material:binding = </Chair/Looks/Red> } }
                          "blue" { over "Seat" { rel material:binding = </Chair/Looks/Blue> } }
                      }
                  }"""

// Every prim that has the set follows the variant, whatever it selects, unless a stronger opinion
// binds its material.
#test
{
    let scene = expect sceneOfUsda(Chairs)
    Swag.require(scene.ignoredExtensions.isEmpty())
    Swag.require(scene.variants.count == 2 and scene.variants[0] == "red" and scene.variants[1] == "blue")

    // The seat of each chair is its first child.
    func seatOf(scene: *const Scene, chair: string)->*const Primitive
    {
        for child in scene.nodes[nodeNamed(scene, chair)].children where scene.nodes[child].mesh != NoMesh
        {
            return ref scene.meshes[scene.nodes[child].mesh].primitives[0]
        }

        Swag.require(false)
        return ref scene.meshes[0].primitives[0]
    }

    for name in ["Red", "Blue"]
    {
        let seat = seatOf(ref scene, name)
        Swag.require(lookOf(scene, deref seat, "") == name)
        Swag.require(lookOf(scene, deref seat, "red") == "Red")
        Swag.require(lookOf(scene, deref seat, "blue") == "Blue")
    }

    let bare = seatOf(ref scene, "Bare")
    Swag.require(lookOf(scene, deref bare, "") == "displayColor" and lookOf(scene, deref bare, "blue") == "Blue")
    let kept = seatOf(ref scene, "Kept")
    Swag.require(kept.variants.isEmpty() and lookOf(scene, deref kept, "blue") == "Red")
}

// A set that changes something else stays with its selection, and is named.
#test
{
    let scene = expect sceneOfUsda("""def Xform "Lamp" (
                                          variantSets = "size"
                                          variants = { string size = "big" }
                                      )
                                      {
                                          variantSet "size" = {
                                              "big" { double3 xformOp:scale = (2, 2, 2)
                                                      uniform token[] xformOpOrder = ["xformOp:scale"] }
                                              "small" { rel material:binding = </Lamp> }
                                          }
                                      }""")
    Swag.require(scene.variants.isEmpty())
    Swag.require(scene.ignoredExtensions.count == 1 and scene.ignoredExtensions[0] == "USD variant set \"size\"")
    Swag.require(scene.nodes[nodeNamed(ref scene, "Lamp")].scale.x == 2)
}

// The number of variants is bounded.
#test
{
    var body: String = "def Xform \"Lamp\" (variantSets = \"look\")\n{\nvariantSet \"look\" = {\n"
    for index in 400
    {
        body += Format.toString("\"v%\" { rel material:binding = </Lamp> }\n", index)
    }

    body += "}\n}"
    let scene = expect sceneOfUsda(body)
    Swag.require(scene.variants.count == 256 and scene.ignoredExtensions.count == 1)
}

// A mapping to a variant or a material that the scene lacks cannot be written.
#test
{
    var scene: Scene
    scene.materials.add(Material{})
    scene.variants.add("one")
    scene.meshes.add(Mesh{})
    scene.meshes[0].primitives.add(box(0))
    for mapping in [VariantMaterial{1, 0}, VariantMaterial{0, 1}]
    {
        scene.meshes[0].primitives[0].variants.clear()
        scene.meshes[0].primitives[0].variants.add(mapping)
        var error: Swag.Error
        discard catch Usd.encode(scene, .Text) into error
        Swag.require(not error.isEmpty())
        Swag.require(Utf8.contains(Errors.message(error.value()), "gives variant"))
    }
}
