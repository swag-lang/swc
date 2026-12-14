#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Imports Morgan McGuire's Crytek Sponza, `fixtures/glb/mcguire/crytek-sponza.glb`: a real scene
// of 262,267 triangles in 381 meshes, 25 materials and 64 embedded JPEG and PNG images, converted
// from the archive's OBJ by `tools/std/prism/convert-sponza.py`. The expected values are read from the file's
// own JSON: one mesh per OBJ group, triangle counts summed over the index
// accessors, and the box joining the declared bounds of every POSITION accessor, in meters.
#test
{
    let scene = expect Scene.load(testFixturePath("mcguire/crytek-sponza.glb"))
    requireCounts(scene, 386, 381, 25, 64, 262267)
    requireBounds(scene, {-19.209459, -1.264425, -11.828071}, {17.999081, 14.294332, 11.054260})
    Swag.require(scene.roots.count == 386)
    Swag.require(scene.textures.count == 64)
    Swag.require(scene.ignoredExtensions.isEmpty())

    Swag.require(scene.lights.count == 3 and scene.cameras.count == 2)
    Swag.require(scene.lights[0].kind == .Directional)
    Swag.require(scene.lights[1].kind == .Point and scene.lights[2].kind == .Point)

    var camera: OrbitCamera
    camera.fitScene(ref scene)
    requireVector(camera.position(), {-11.6, 2.05, 0.25})
    Swag.require(camera.target.x > camera.position().x + 5)
    camera.fitScene(ref scene, 1)
    requireVector(camera.position(), {7.4, 6.6, 3.15})

    // Every texture reads an embedded image that decoded.
    for texture in scene.textures
    {
        Swag.require(texture.image < scene.images.count)
        let image = ref scene.images[texture.image]
        Swag.require(image.width > 0 and image.width <= 1024)
        Swag.require(image.height > 0 and image.height <= 1024)
        Swag.require(not image.pixels.isEmpty())
    }

    // Check the authored surfaces as well as texture decoding.
    var baseColors    = 0
    var normals       = 0
    var roughnessMaps = 0
    var woven         = 0
    var occluded      = 0
    for material in scene.materials
    {
        baseColors    += scene.imageOf(material.texture(.BaseColor)) != NoImage ? 1 : 0
        normals       += scene.imageOf(material.texture(.Normal)) != NoImage ? 1 : 0
        roughnessMaps += scene.imageOf(material.texture(.MetallicRoughness)) != NoImage ? 1 : 0

        // The calibrated occlusion shares the red channel of the metallic-roughness texture.
        let occlusion = scene.imageOf(material.texture(.Occlusion))
        if occlusion != NoImage
        {
            occluded += 1
            Swag.require(occlusion == scene.imageOf(material.texture(.MetallicRoughness)))
        }

        if material.sheen.color.x > 0
        {
            woven += 1
            Swag.require(material.diffuseTransmission.factor == 0.5)
            Swag.require(scene.imageOf(material.texture(.DiffuseTransmissionColor)) == scene.imageOf(material.texture(.BaseColor)))
            Swag.require(scene.imageOf(material.texture(.SheenColor)) == scene.imageOf(material.texture(.BaseColor)))
        }
    }

    Swag.require(baseColors == 24)
    Swag.require(normals == 24 and roughnessMaps == 24 and woven == 6 and occluded == 13)
    Swag.require(scene.materials[materialNamed(scene, "bricks")].normalScale == 2.5)
    let floor = ref scene.materials[materialNamed(scene, "floor")]
    Swag.require(floor.metallic == 0 and scene.images[scene.imageOf(floor.texture(.BaseColor))].width == 1024)
    let paving = scene.imageOf(floor.texture(.MetallicRoughness))
    Swag.require(paving != NoImage and paving == scene.imageOf(floor.texture(.Occlusion)))
    Swag.require(scene.imageOf(floor.texture(.Normal)) != NoImage)
    let brocade = ref scene.materials[materialNamed(scene, "fabric_c")]
    Swag.require(brocade.metallic == 1 and scene.imageOf(brocade.texture(.MetallicRoughness)) != NoImage)
    Swag.require(scene.materials[materialNamed(scene, "chain")].metallic == 1)
    Swag.require(scene.imageOf(scene.materials[materialNamed(scene, "Material__47")].texture(.BaseColor)) == NoImage)

    // Leaves, plants and chains are cut out of their base color's alpha, on both faces.
    var masked = 0
    for material in scene.materials where material.alphaMode == .Mask
    {
        Swag.require(Math.isEqualEpsilon(material.alphaCutoff, 0.5, Tolerance))
        Swag.require(material.doubleSided)
        masked += 1
    }

    Swag.require(masked == 3)
    for name in ["leaf", "Material__57", "chain"]
    {
        Swag.require(scene.materials[materialNamed(scene, name)].alphaMode == .Mask)
    }
}
