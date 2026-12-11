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
        Swag.require(primitive.texCoords().count == primitive.positions.count)
        for uv, index in primitive.texCoords()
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
    for slot in [TextureSlot.BaseColor, TextureSlot.MetallicRoughness, TextureSlot.Normal, TextureSlot.Occlusion]
    {
        Swag.require(scene.imageOf(material.texture(slot)) != NoImage)
    }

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

// A clear coat over a normal map whose coordinates are scaled by `KHR_texture_transform`.
#test
{
    let scene = loadKhronos("clear-coat-car-paint")
    requireCounts(scene, 1, 1, 1, 1, 3072)
    Swag.require(scene.ignoredExtensions.isEmpty())

    let material = ref scene.materials[0]
    Swag.require(material.baseColor.isEqualEpsilon({0.7, 0, 0, 1}, Tolerance))
    Swag.require(Math.isEqualEpsilon(material.clearcoat.factor, 1, Tolerance))
    Swag.require(Math.isEqualEpsilon(material.clearcoat.roughness, 0, Tolerance))
    Swag.require(Math.isEqualEpsilon(material.normalScale, 0.2, Tolerance))
    Swag.require(material.features() == .Clearcoat | .TextureTransform)

    let normal = material.texture(.Normal)
    Swag.require(normal.texture == 0 and normal.texCoord == 0)
    Swag.require(normal.transform.scale.isEqualEpsilon({3, 3}, Tolerance))
    Swag.require(normal.transform.offset.isEqualEpsilon({0, 0}, Tolerance))
    Swag.require(material.textureMask() == 1 << cast(u32, TextureSlot.Normal))

    let sampler = scene.samplerOf(normal)
    Swag.require(sampler.minFilter == .Linear and
                 sampler.mipmapFilter == .Linear and
                 sampler.magFilter == .Linear)
}

// Transmissive volumes of growing thickness and attenuation, one read from a thickness texture.
#test
{
    let scene = loadKhronos("attenuation-test")
    requireCounts(scene, 23, 18, 18, 3, 292)

    let textured = ref scene.materials[materialNamed(scene, "R3_ThicknessTex_Mat")]
    Swag.require(Math.isEqualEpsilon(textured.transmission, 1, Tolerance))
    Swag.require(Math.isEqualEpsilon(textured.volume.thickness, 2, Tolerance))
    Swag.require(Math.isEqualEpsilon(textured.volume.attenuationDistance, 1, Tolerance))
    requireVector(textured.volume.attenuationColor, {0.1, 0.5, 0.9})
    Swag.require(textured.texture(.Thickness).texture == 1)
    Swag.require(textured.features() == .Transmission | .Volume)

    let far = ref scene.materials[materialNamed(scene, "R5_Attenuation_1.5")]
    Swag.require(Math.isEqualEpsilon(far.volume.attenuationDistance, 0.6666667, Tolerance))

    let label = ref scene.materials[materialNamed(scene, "LabelMaterial")]
    Swag.require(label.features() == .None and label.volume.attenuationDistance == Swag.F32.Inf)
}

// Emissive cubes whose strength goes beyond one.
#test
{
    let scene = loadKhronos("emissive-strength-test")
    requireCounts(scene, 6, 6, 6, 1, 90)
    let strengths: [5] {name: string, strength: f32} = [{"Emit1", 1}, {"Emit2", 2}, {"Emit4", 4}, {"Emit8", 8}, {"Emit16", 16}]
    for entry in strengths
    {
        let material = ref scene.materials[materialNamed(scene, entry.name)]
        Swag.require(material.emissiveStrength == entry.strength)
        requireVector(material.emissive, {0.1, 0.5, 0.9})
    }
}

// Eight point lights placed by nodes, and an unlit label.
#test
{
    let scene = loadKhronos("point-light-intensity-test")
    requireCounts(scene, 15, 2, 3, 1, 1620)
    Swag.require(scene.ignoredExtensions.isEmpty())
    Swag.require(scene.lights.count == 8)
    for light in scene.lights
    {
        Swag.require(light.kind == .Point and
                     light.intensity == 1 and
                     Math.isEqualEpsilon(light.range, 1.125, Tolerance))
    }

    Swag.require(scene.lights[1].name == "Light Red")
    requireVector(scene.lights[1].color, {1, 0, 0})
    requireVector(scene.lights[4].color, {0.5, 0.5, 0.5})

    var placed = 0
    for node in scene.nodes where node.light != NoLight
    {
        placed += 1
        if node.name == "Light 1 - Red"
        {
            Swag.require(node.light == 1)
        }
    }

    Swag.require(placed == 8)
    Swag.require(scene.materials[materialNamed(scene, "Label Mat")].unlit)
    Swag.require(scene.materials[materialNamed(scene, "Label Mat")].features() == .Unlit)
    Swag.require(not scene.materials[materialNamed(scene, "Frame Material")].unlit)
}

// Spot lights under hidden nodes: a hidden node hides its descendants, and an extension the
// importer does not read is listed.
#test
{
    let scene = loadKhronos("light-visibility")
    requireCounts(scene, 7, 1, 0, 0, 2)
    Swag.require(scene.ignoredExtensions.count == 1 and scene.ignoredExtensions[0] == "KHR_animation_pointer")

    Swag.require(scene.lights.count == 3)
    let blue = scene.lights[2]
    Swag.require(blue.kind == .Spot and blue.intensity == 6 and blue.range == 5)
    requireVector(blue.color, {0, 0.125, 1})
    Swag.require(Math.isEqualEpsilon(blue.innerConeAngle.radians, 0.65, Tolerance))
    Swag.require(Math.isEqualEpsilon(blue.outerConeAngle.radians, 0.8, Tolerance))

    let reached = scene.reachedNodes()
    for node, index in scene.nodes
    {
        let hidden = node.name == "InvisibleLight" or Utf8.endsWith(node.name, "OfInvisibleShouldBeInvisible")
        Swag.require(reached[index] == not hidden)
        Swag.require(node.visible == (node.name != "InvisibleLight"))
    }
}

// One cube drawn 125 times by `EXT_mesh_gpu_instancing`.
#test
{
    let scene = loadKhronos("simple-instancing")
    requireCounts(scene, 1, 1, 0, 0, 1500)
    requireBounds(scene, {-1.6666671, -1.6666671, -1.6666671}, {12.7317074, 12.7317074, 12.7317074})

    let instances = ref scene.nodes[0].instances
    Swag.require(instances.count == 125 and scene.nodes[0].placementCount() == 125)
    requireVector(instances[1].position, {0, 0, 2.5})
    requireVector(instances[1].scale, {1, 1, 1.25})
    Swag.require(Math.isEqualEpsilon(instances[1].rotation.z, 0.0496667, Tolerance))
    Swag.require(Math.isEqualEpsilon(instances[1].rotation.w, 0.9987658, Tolerance))
}

// A mesh tinted by vertex colors next to a label without them.
#test
{
    let scene = loadKhronos("vertex-color-test")
    requireCounts(scene, 2, 2, 2, 2, 36)
    for mesh in scene.meshes
    {
        let primitive = ref mesh.primitives[0]
        if mesh.name == "VertexColorTestMesh"
        {
            Swag.require(primitive.colors.count == 48)
            Swag.require(primitive.colors[0].isEqualEpsilon({0.5019608, 0.5019608, 0.5019608, 1}, Tolerance))
        }
        else
        {
            Swag.require(primitive.colors.isEmpty())
        }
    }
}
