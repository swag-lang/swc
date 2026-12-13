#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// Repository-owned transparency scenes retain their material, texture, and light contracts.
#test
{
    let layering = expect Prism.Scene.load(testFixturePath("transparency-layering.glb"))
    Swag.require(layering.materials.count == 4 and layering.nodes.count == 4)
    Swag.require(layering.materials[1].alphaMode == .Blend and layering.materials[2].alphaMode == .Blend)

    let intersection = expect Prism.Scene.load(testFixturePath("transparency-intersection.glb"))
    Swag.require(intersection.nodes.count == 3 and intersection.materials[1].alphaMode == .Blend)

    let depth = expect Prism.Scene.load(testFixturePath("transparency-depth.glb"))
    Swag.require(depth.materials.count == 3 and depth.materials[1].alphaMode == .Blend)
    Swag.require(depth.materials[2].alphaMode == .Opaque)

    let mask = expect Prism.Scene.load(testFixturePath("transparency-mask.glb"))
    Swag.require(mask.images.count == 1 and mask.materials[1].alphaMode == .Mask)
    Swag.require(mask.materials[1].textures[0].isPresent())

    let overdraw = expect Prism.Scene.load(testFixturePath("transparency-overdraw.glb"))
    Swag.require(overdraw.nodes.count == 17 and overdraw.materials[1].alphaMode == .Blend)

    let lighting = expect Prism.Scene.load(testFixturePath("transparency-lighting.glb"))
    Swag.require(lighting.lights.count == 2)
    Swag.require(lighting.lights[0].kind == .Point and lighting.lights[1].kind == .Point)
}

// The showroom keeps independently placed objects and both transparent material paths.
#test
{
    let scene = expect Prism.Scene.load(testFixturePath("transparency-vitrine.glb"), {deferImageFiles: true, deferMeshBuffers: true})
    Swag.require(scene.roots.count == 14 and scene.meshes.count > scene.roots.count)
    var blended, refractive: u32
    for material in scene.materials
    {
        if material.alphaMode == .Blend
        {
            blended += 1
        }

        if material.transmission > 0
        {
            refractive += 1
        }
    }

    Swag.require(blended >= 3 and refractive >= 5)
}
