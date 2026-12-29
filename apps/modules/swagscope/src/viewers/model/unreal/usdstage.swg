#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Errors

// An editor USD stage actor stores a project-relative FFilePath for its authored root layer.
func readUsdStagePath(mounts: *const ProjectMounts, package: *const Package, actor: ObjectExport)->String fail
{
    var reader = try package.objectData(actor)
    try package.beginObjectProperties(ref reader)
    var property: Property
    while try package.readProperty(ref reader, ref property)
    {
        if package.name(property.nameIndex) != "RootLayer"
        {
            continue
        }

        var layer = Archive{bytes: property.data}
        while try package.readProperty(ref layer, ref property)
        {
            if package.name(property.nameIndex) != "FilePath"
            {
                continue
            }

            var field = Archive{bytes: property.data}
            var path = try field.text()
            path.replace('\\'_rune, "/")
            let extension = Path.lowercaseExtension(path)
            if extension != ".usd" and extension != ".usda" and extension != ".usdc" and extension != ".usdz"
            {
                fail UnsupportedFormatError{"The Unreal USD actor root is not a local USD file."}
            }

            // UE stores paths such as Content/Art/Model.usdc relative to the project folder.
            let parts = Tokenize.split(path, "/", removeEmpty: false)
            for part in parts
            {
                if part.count == 0 or part == ".." or Utf8.contains(part, ':'_rune)
                {
                    fail UnsupportedFormatError{"The Unreal USD actor root is outside the project-relative file layout."}
                }
            }

            let folder = Path.directoryName(mounts.game) orelse "."
            return try Path.absolute(Path.combine(folder, path))
        }
    }

    fail UnsupportedFormatError{"The Unreal USD actor has no saved root layer."}
}

private struct UsdStageIndices
{
    node, mesh, material, shader, texture, sampler, image, light, camera, skin, variant: u32
}

// Gives the USD import its own entries in the owning Unreal scene. Mesh buffers, image ranges
// and shader sources remain the native assets returned by Prism's USD importer.
func appendUsdStage(scene, stage: *Prism.Scene, parent: s32)
{
    let base = UsdStageIndices{
        node: cast(u32, scene.nodes.count), mesh: cast(u32, scene.meshes.count),
        material: cast(u32, scene.materials.count), shader: cast(u32, scene.materialShaders.count),
        texture: cast(u32, scene.textures.count), sampler: cast(u32, scene.samplers.count), image: cast(u32, scene.images.count),
        light: cast(u32, scene.lights.count), camera: cast(u32, scene.cameras.count), skin: cast(u32, scene.skins.count),
        variant: cast(u32, scene.variants.count)}

    for ref texture in stage.textures
    {
        texture.image = stageIndex(texture.image, base.image)
        texture.sampler = stageIndex(texture.sampler, base.sampler)
        scene.textures.add(#move deref texture)
    }

    for ref material in stage.materials
    {
        material.materialShader = stageIndex(material.materialShader, base.shader)
        for ref texture in material.textures
        {
            texture.texture = stageIndex(texture.texture, base.texture)
        }

        for ref layer in material.terrain.layers
        {
            deref layer = stageIndex(deref layer, base.material)
        }
        scene.materials.add(#move deref material)
    }

    for ref mesh in stage.meshes
    {
        for ref primitive in mesh.primitives
        {
            primitive.material = stageIndex(primitive.material, base.material)
            rebaseStageVariants(ref primitive.variants, base)
        }
        for ref mark in mesh.marks
        {
            mark.material = stageIndex(mark.material, base.material)
            rebaseStageVariants(ref mark.variants, base)
        }
        scene.meshes.add(#move deref mesh)
    }

    for ref skin in stage.skins
    {
        skin.skeleton = stageIndex(skin.skeleton, base.node)
        for ref joint in skin.joints
        {
            deref joint = stageIndex(deref joint, base.node)
        }
        scene.skins.add(#move deref skin)
    }

    for ref node in stage.nodes
    {
        node.mesh = stageIndex(node.mesh, base.mesh)
        node.light = stageIndex(node.light, base.light)
        node.camera = stageIndex(node.camera, base.camera)
        node.skin = stageIndex(node.skin, base.skin)
        node.bakedIrradiance = Prism.NoBakedIrradiance
        for ref child in node.children
        {
            deref child += base.node
        }
        scene.nodes.add(#move deref node)
    }

    for root in stage.roots
    {
        if parent < 0
        {
            scene.roots.add(root + base.node)
        }
        else
        {
            scene.nodes[cast(u32, parent)].children.add(root + base.node)
        }
    }

    let keepEnvironment = not scene.environment.isValid() and stage.environment.isValid()
    if keepEnvironment
    {
        scene.environment = #move stage.environment
        scene.environmentIntensity = stage.environmentIntensity
        scene.drawAtmosphere = stage.drawAtmosphere
    }

    for ref clip in stage.animations
    {
        var index = clip.channels.count
        while index
        {
            index -= 1
            let channel = ref clip.channels[index]
            switch channel.path.target()
            {
            case .Node:     channel.target += base.node
            case .Material: channel.target += base.material
            case .Light:    channel.target += base.light
            case .Camera:   channel.target += base.camera
            case .Environment:
                if not keepEnvironment
                {
                    clip.channels.removeAtOrdered(index)
                }
            }
        }

        if not clip.channels.isEmpty()
        {
            scene.animations.add(#move deref clip)
        }
    }

    // These optional image tables use image indices rather than independent indices.
    if not stage.imageFiles.isEmpty()
    {
        scene.imageFiles.resize(base.image)
        for ref file in stage.imageFiles
        {
            scene.imageFiles.add(#move deref file)
        }
    }
    if not stage.compressedImages.isEmpty()
    {
        scene.compressedImages.resize(base.image)
        for ref image in stage.compressedImages
        {
            scene.compressedImages.add(#move deref image)
        }
    }
    for ref image in stage.images
    {
        scene.images.add(#move deref image)
    }

    scene.samplers.add(stage.samplers.toSlice())
    scene.lights.add(stage.lights.toSlice())
    scene.cameras.add(stage.cameras.toSlice())
    scene.materialShaders.add(stage.materialShaders.toSlice())
    scene.variants.add(stage.variants.toSlice())
    scene.ignoredExtensions.add(stage.ignoredExtensions.toSlice())
    scene.skippedPrimitives += stage.skippedPrimitives
}

private func stageIndex(index, base: u32)->u32 => index == Swag.U32.Max ? index : index + base

private func rebaseStageVariants(variants: *Array!{Prism.VariantMaterial}, base: UsdStageIndices)
{
    for ref mapping in deref variants
    {
        mapping.variant += base.variant
        mapping.material = stageIndex(mapping.material, base.material)
    }
}
