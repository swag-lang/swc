#global private

using Core, Core.Math

func triangleMesh(material: u32)->Mesh
{
    var primitive: Primitive
    primitive.positions.add([Vector3{0, 0, 0}, Vector3{1, 0, 0}, Vector3{0, 1, 0}])
    primitive.indices.add([0_u32, 1, 2])
    primitive.material = material
    var result: #returntype
    result.primitives.add(#move primitive)
    return result
}

func texturedMaterial(name: string, texture: u32)->Material
{
    var result = Material{name: name}
    result.setTexture(.BaseColor, TextureRef{texture: texture})
    return result
}

func track(components: u32)->AnimationSampler
{
    var result = AnimationSampler{components: components}
    result.times.add([0_f32, 1])
    result.values.resize(2 * cast(u64, components))
    result.values.fill(1)
    return result
}

// A hidden group moved to the right holds a lamp and two boxes, the second one placed twice, with a
// third box under the first.
func roomScene()->Scene
{
    var result: #returntype
    let pixels: [4] u8 = [255, 0, 0, 255]
    result.images.add(Pixel.Image.create(1, 1, .RGBA8, pixels))
    result.images.add(Pixel.Image.create(1, 1, .RGBA8, pixels))
    result.samplers.add([Sampler{}, Sampler{}])
    result.textures.add(Texture{name: "wood", image: 0, sampler: 1})
    result.textures.add(Texture{name: "steel", image: 1})
    result.materials.add(texturedMaterial("Wood", 0))
    result.materials.add(texturedMaterial("Steel", 1))
    result.meshes.add(triangleMesh(0))
    result.meshes.add(triangleMesh(1))
    result.lights.add(Light{})

    result.nodes.add(Node{name: "Lamp", light: 0})
    result.nodes.add(Node{name: "First", mesh: 0})
    result.nodes.add(Node{name: "Second", mesh: 1, light: 0})
    result.nodes.add(Node{name: "Under", mesh: 0})
    result.nodes.add(Node{name: "Room", translation: {5, 0, 0}, visible: false})
    result.nodes[1].children.add(3)
    result.nodes[2].instances.add([Transform3{}, Transform3{position: {0, 0, 3}}])
    result.nodes[4].children.add([0_u32, 1, 2])
    result.roots.add(4)

    var clip = Animation{name: "Move"}
    clip.samplers.add([track(3), track(1), track(4)])
    clip.channels.add(AnimationChannel{1, .Translation, 0})
    clip.channels.add(AnimationChannel{4, .Visibility, 1})
    clip.channels.add(AnimationChannel{1, .BaseColor, 2})
    result.animations.add(#move clip)
    return result
}

// An object leaves with its place, its look and its instances, and nothing of the others.
#test
{
    let scene  = roomScene()
    let object = scene.isolatedObject(2)
    Swag.require(object.nodes.count == 2 and
                 object.roots.count == 1 and
                 object.meshes.count == 1 and
                 object.lights.isEmpty())
    Swag.require(object.triangleCount() == 2)
    Swag.require(object.materials.count == 1 and object.materials[0].name == "Steel")
    Swag.require(object.textures.count == 1 and
                 object.textures[0].name == "steel" and
                 object.images.count == 1 and
                 object.samplers.isEmpty())
    Swag.require(object.materials[0].texture(.BaseColor).texture == 0 and object.textures[0].image == 0)

    // The group places it, and does not hide it.
    let bounds = object.bounds()
    Swag.require(bounds.min.x == 5 and bounds.max.z == 3)

    // Of the clip, only the color of its material is left.
    Swag.require(object.animations.count == 1 and
                 object.animations[0].channels.count == 1 and
                 object.animations[0].samplers.count == 1)
    Swag.require(object.animations[0].samplers[0].components == 4)
    discard expect Usd.encode(object, .Package)
}

// The children of an object stay out of it, and a clip that does not reach it is dropped.
#test
{
    let scene = roomScene()
    let first = scene.isolatedObject(1)
    Swag.require(first.nodes.count == 2 and
                 first.triangleCount() == 1 and
                 first.samplers.count == 1 and
                 first.textures[0].sampler == 0)
    Swag.require(first.animations.count == 1 and first.animations[0].channels.count == 1)

    let under = scene.isolatedObject(3)
    Swag.require(under.nodes.count == 3 and under.triangleCount() == 1 and under.animations.count == 1)
    discard expect Usd.encode(under, .Package)
}

// A shader parameter track still drives the parameter it named.
#test
{
    var scene = roomScene()
    scene.animations[0].channels.add(AnimationChannel{target: 1, path: .MaterialShaderParameter, sampler: 2, parameterIndex: 3})

    let object = scene.isolatedObject(2)
    Swag.require(object.animations[0].channels.count == 2)
    Swag.require(object.animations[0].channels[1].path == .MaterialShaderParameter and
                 object.animations[0].channels[1].parameterIndex == 3)
}

// A skinned mesh takes its joints along, wherever the scene keeps them.
#test
{
    var scene = roomScene()
    var influences: SkinInfluences
    for _ in 3
    {
        influences.joints.add([0_u16, 1, 0, 0])
        influences.weights.add(Vector4{0.5, 0.5, 0, 0})
    }

    scene.meshes[0].primitives[0].influences.add(#move influences)
    scene.nodes.add(Node{name: "Arm", translation: {0, 2, 0}})
    scene.nodes.add(Node{name: "Hand", translation: {0, 1, 0}})
    scene.nodes[5].children.add(6)
    scene.roots.add(5)
    var skin = Skin{skeleton: 5}
    skin.joints.add([6_u32, 5])
    scene.skins.add(#move skin)
    scene.nodes[3].skin = 0

    let object = scene.isolatedObject(3)
    Swag.require(object.skins.count == 1 and object.roots.count == 2 and object.nodes.count == 5)
    let taken = ref object.skins[0]
    Swag.require(object.nodes[taken.joints[0]].name == "Hand" and object.nodes[taken.joints[1]].name == "Arm")
    Swag.require(taken.skeleton == taken.joints[1])
    discard expect Usd.encode(object, .Package)

    // The skin of a mesh that names no joints is left behind.
    scene.nodes[2].skin = 0
    Swag.require(scene.isolatedObject(2).skins.isEmpty())
}

// The lines of a mesh leave with it, and take the materials of their variants along.
#test
{
    var scene = roomScene()
    scene.variants.add("steel")
    var line = linesOf([Vector3{0, 0, 0}, Vector3{1, 0, 0}], [0_u32, 1], NoMaterial)
    line.variants.add({0, 1})
    scene.meshes[0].marks.add(#move line)
    let object = scene.isolatedObject(1)
    let kept   = ref object.meshes[0].marks[0]
    Swag.require(object.materials.count == 2 and object.variants.count == 1 and kept.count() == 1)
    Swag.require(kept.material == NoMaterial and object.materials[kept.materialFor(0)].name == "Steel")

    scene.meshes[0].primitives.clear()
    scene.meshes[0].marks[0].material = 1
    let drawing = scene.isolatedObject(1)
    Swag.require(drawing.materials.count == 1 and drawing.meshes[0].marks[0].material == 0)
    discard expect Usd.encode(drawing, .Package)
}
