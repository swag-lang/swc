#global private

using Core, Core.Math, Viewers.Model.Unreal

#test
{
    var scene: Prism.Scene
    scene.nodes.add({})
    scene.roots.add(0)
    scene.meshes.add({})
    scene.materials.add({})
    scene.images.add({})
    scene.textures.add({})
    scene.samplers.add({})

    var stage: Prism.Scene
    stage.roots.add(0)
    stage.nodes.add({mesh: 0})
    var mesh: Prism.Mesh
    mesh.primitives.add({material: 0})
    stage.meshes.add(#move mesh)
    var material: Prism.Material
    material.setTexture(.BaseColor, {texture: 0})
    stage.materials.add(#move material)
    stage.images.add({})
    stage.imageFiles.add({path: String.from("usd-stage-texture.png")})
    stage.textures.add({image: 0, sampler: 0})
    stage.samplers.add({})
    var clip: Prism.Animation
    var sampler = Prism.AnimationSampler{components: 3}
    sampler.times.add(0)
    sampler.values.add([1_f32, 1_f32, 1_f32])
    clip.samplers.add(#move sampler)
    clip.channels.add({target: 0, path: .Scale, sampler: 0})
    stage.animations.add(#move clip)

    appendUsdStage(ref scene, ref stage, 0)
    Swag.require(scene.roots.count == 1 and scene.nodes[0].children[0] == 1)
    Swag.require(scene.nodes[1].mesh == 1 and scene.meshes[1].primitives[0].material == 1)
    Swag.require(scene.materials[1].texture(.BaseColor).texture == 1)
    Swag.require(scene.textures[1].image == 1 and scene.textures[1].sampler == 1)
    Swag.require(scene.imageFiles[0].path.isEmpty() and scene.imageFiles[1].path == "usd-stage-texture.png")
    Swag.require(scene.animations[0].channels[0].target == 1)
}

#test
{
    let source = [0_u8, 64, 128, 128, 0, 0, 255, 0,
                  32, 0, 16, 130, 4, 8, 16, 132]
    var image = expect decodeBgreTexture(2, 2, source)
    let pixels = Swag.makeSlice(cast([*] Vector3, image.pixels.storage()), 4)
    Swag.require(image.pixelFormat == .RGBF32)
    Swag.require(pixels[0] == Vector3{0.25, 0, 0.5} and pixels[1] == Vector3{1, 0.5, 0.25})
    Swag.require(pixels[2] == Vector3{0.5, 0.25, 0} and pixels[3].isZero())
}
