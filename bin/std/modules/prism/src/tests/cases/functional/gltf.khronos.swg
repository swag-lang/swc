#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Imports from the Khronos glTF sample models in `fixtures/glb/khronos`. Each expected value is read
// from the file's own JSON, independently of this importer: node and mesh counts follow the
// default scene, triangle counts sum the index accessors of the placed meshes, and boxes transform
// the corners of each POSITION accessor's declared bounds through the node hierarchy. Other
// viewers that load these files report the same values.

// Loads `fixtures/glb/khronos/<name>.glb`.
func loadKhronos(name: string)->Scene
{
    return expect Scene.load(testFixturePath(Format.toString("khronos/%.glb", name)))
}

// Requires the counts every viewer reports for a scene.
func requireCounts(scene: Scene, nodes, meshes, materials, images: u64, triangles: u64)
{
    Swag.require(scene.nodes.count == nodes)
    Swag.require(scene.meshes.count == meshes)
    Swag.require(scene.materials.count == materials)
    Swag.require(scene.images.count == images)
    Swag.require(scene.triangleCount() == triangles)
}

// Requires the world-space box of `scene` to match the one the file declares.
func requireBounds(scene: Scene, min, max: Vector3)
{
    let bounds = scene.bounds()
    Swag.require(bounds.min.isEqualEpsilon(min, 0.001))
    Swag.require(bounds.max.isEqualEpsilon(max, 0.001))
}

// Returns the index of the material named `name`.
func materialNamed(scene: Scene, name: string)->u64
{
    for material, index in scene.materials where material.name == name
    {
        return index
    }

    Swag.require(false)
    return 0
}

// A grid of 98 spheres, from dielectric to metal and from smooth to rough, without textures.
#test
{
    let scene = loadKhronos("metal-rough-spheres-no-textures")
    requireCounts(scene, 119, 102, 98, 0, 1040409)
    requireBounds(scene, {-0.0009, -0.001, -0.0033}, {0.0065, 0.0065, 0.0003})

    let smooth = ref scene.materials[materialNamed(scene, "mat_0")]
    Swag.require(smooth.baseColor.isEqualEpsilon({0.603827, 0.603827, 0.603827, 1}, Tolerance))
    Swag.require(Math.isEqualEpsilon(smooth.metallic, 0, Tolerance))
    Swag.require(Math.isEqualEpsilon(smooth.roughness, 0, Tolerance))
    Swag.require(smooth.doubleSided)

    let next = ref scene.materials[materialNamed(scene, "mat_1")]
    Swag.require(Math.isEqualEpsilon(next.roughness, 0.1666667, Tolerance))
}

// Arrows rotated onto each axis around a target: the box only matches when every rotation does.
#test
{
    let scene = loadKhronos("orientation-test")
    requireCounts(scene, 13, 13, 7, 0, 524)
    requireBounds(scene, {-5.3307, -5.3307, -5.3307}, {5.3307, 5.3307, 5.3307})

    let base = ref scene.materials[materialNamed(scene, "BaseMaterial")]
    Swag.require(base.baseColor.isEqualEpsilon({0.340194, 0.678103, 1, 1}, Tolerance))
    Swag.require(Math.isEqualEpsilon(base.metallic, 1, Tolerance))
    Swag.require(Math.isEqualEpsilon(base.roughness, 0.5, Tolerance))
    for name in ["MatX1", "MatX2", "MatY1", "MatY2", "MatZ1", "MatZ2"]
    {
        discard materialNamed(scene, name)
    }
}

// Nodes mirrored by a scale of -1, alone and through a parent.
#test
{
    let scene = loadKhronos("negative-scale-test")
    requireCounts(scene, 14, 8, 6, 2, 7724)
    requireBounds(scene, {-5.1617, -4.4535, -0.5}, {5.1617, 4.4535, 0.5})

    var mirrored = 0
    for node in scene.nodes where node.scale.x < 0
    {
        Swag.require(node.scale.isEqualEpsilon({-1, -1, -1}, 0.0001))
        mirrored += 1
    }

    Swag.require(mirrored == 6)
}

// Four quads labelled by corner: texture coordinate (0, 0) is the top left of the image.
#test
{
    let scene = loadKhronos("texture-coordinate-test")
    requireCounts(scene, 5, 5, 5, 1, 10)
    requireBounds(scene, {-1.2, -1.2, -0.0526}, {1.2, 1.2, 0})

    for mesh in scene.meshes where mesh.name == "TopLeftMesh"
    {
        let primitive = ref mesh.primitives[0]
        Swag.require(primitive.texCoords.count == primitive.positions.count)
        for uv, index in primitive.texCoords
        {
            // The texture's top left quarter: low u on the left, low v at the top.
            let position = primitive.positions[index]
            Swag.require(uv.x >= 0 and uv.x <= 0.5 and uv.y >= 0 and uv.y <= 0.5)
            Swag.require((position.x < -0.6) == (uv.x < 0.25))
            Swag.require((position.y > 0.6) == (uv.y < 0.25))
        }
    }
}

// Single-sided and double-sided materials, and the wrap modes of five samplers.
#test
{
    let scene = loadKhronos("texture-settings-test")
    requireCounts(scene, 11, 10, 10, 3, 72)
    requireBounds(scene, {-5.1617, -5.6186, -0.15}, {5.1617, 4.4535, 0.1})
    Swag.require(scene.materials[materialNamed(scene, "DoubleSidedMaterial")].doubleSided)
    Swag.require(not scene.materials[materialNamed(scene, "SingleSidedMaterial")].doubleSided)
}

// A normal-mapped mesh whose texture coordinates are mirrored on half of it: tangents keep the
// bitangent sign that tells the halves apart.
#test
{
    let scene = loadKhronos("normal-tangent-mirror-test")
    requireCounts(scene, 1, 1, 1, 3, 5240)
    requireBounds(scene, {-1.4246, -1.2, -0.01}, {1.4139, 1.0468, 0.0805})

    let primitive = ref scene.meshes[0].primitives[0]
    Swag.require(primitive.tangents.count == primitive.positions.count)
    var positive, negative = 0
    for tangent in primitive.tangents
    {
        Swag.require(Math.isEqualEpsilon(Vector3{tangent.x, tangent.y, tangent.z}.length(), 1, 0.01))
        if tangent.w > 0
        {
            positive += 1
        }
        else
        {
            Swag.require(tangent.w < 0)
            negative += 1
        }
    }

    Swag.require(positive != 0 and negative != 0)

    let material = ref scene.materials[0]
    Swag.require(material.baseColorTexture != NoTexture)
    Swag.require(material.metallicRoughnessTexture != NoTexture)
    Swag.require(material.normalTexture != NoTexture)
    Swag.require(material.occlusionTexture != NoTexture)
    Swag.require(material.doubleSided)
}

// Positions and normals interleaved in one buffer view with a byte stride.
#test
{
    let scene = loadKhronos("box-interleaved")
    requireCounts(scene, 2, 1, 1, 0, 12)
    requireBounds(scene, {-0.5, -0.5, -0.5}, {0.5, 0.5, 0.5})
    Swag.require(scene.materials[0].baseColor.isEqualEpsilon({0.8, 0, 0, 1}, Tolerance))

    let primitive = ref scene.meshes[0].primitives[0]
    Swag.require(primitive.positions.count == 24 and primitive.normals.count == 24)
    for normal in primitive.normals
    {
        Swag.require(Math.isEqualEpsilon(normal.length(), 1, Tolerance))
    }
}
