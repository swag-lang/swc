#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Returns three balls on a floor, which two variants give other materials: the first turns to glass
// in "night" and glows in "neon", the second is masked in "night", the third never changes.
func showroom()->Scene
{
    var result: #returntype
    result.variants.add("night")
    result.variants.add("neon")
    result.materials.add(lambertian({0.6, 0.6, 0.6}))
    result.materials.add(lambertian({0.8, 0.15, 0.1}))
    result.materials.add(lambertian({0.15, 0.6, 0.2}))
    result.materials.add(Material{baseColor: {0.8, 0.9, 1, 1}, metallic: 0, roughness: 0, transmission: 1})
    result.materials.add(Material{emissive: {0.2, 0.6, 1}, emissiveStrength: 3})
    result.materials.add(Material{baseColor: {1, 1, 1, 0.2}, alphaMode: .Mask})

    var floor: Array!{Primitive}
    var ground = primitiveOf(0)
    addQuad(ref ground, {-4, 0, 3}, {8, 0, 0}, {0, 0, -6})
    floor.add(#move ground)
    placeMesh(ref result, #move floor)
    for ball in 1_u32 until 4
    {
        var parts: Array!{Primitive}
        var part = primitiveOf(ball == 1 ? 1_u32 : 2)
        addSphere(ref part, 0.8, 12)
        if ball == 1
        {
            part.variants.add({0, 3})
            part.variants.add({1, 4})
        }
        else if ball == 2
        {
            part.variants.add({0, 5})
        }

        parts.add(#move part)
        placeMesh(ref result, #move parts)
        result.nodes[ball].translation = {cast(f32, ball) * 2 - 4, 0.8, 0}
    }

    result.lights.add(Light{kind: .Directional, intensity: 1})
    result.nodes.add(Node{light: 0, rotation: Quaternion.fromAxisAngle({1, 0, 0}, Angle.fromDegrees(-50).radians)})
    result.roots.add(4)
    return result
}

// Returns `showroom` with the materials of variant `variant` as its own.
func painted(variant: u32)->Scene
{
    var result = showroom()
    for ref mesh in result.meshes
    {
        for ref primitive in mesh.primitives
        {
            primitive.material = primitive.materialFor(variant)
            primitive.variants.clear()
        }
    }

    return result
}

// Renders `variant` of the scene of `rig`, then the scene authored with its materials, and requires
// both images to be within `limit` of each other. Returns the first.
func checkVariant(rig: *GoldenRig, scene: *const Scene, world: *const RenderWorld, variant: u32, limit: f32, frames: u32 = 1)->Pixel.Image
{
    let camera = orbit(scene, 20, 25, 0.8)
    expect rig.renderer.setVariant(scene, variant)
    Swag.require(rig.renderer.shownVariant() == variant)
    var result: Pixel.Image
    for _ in frames
    {
        result = expect rig.frame(world, camera, 64, 64)
    }

    var still = expect GoldenRig.open()
    defer still.close()
    still.renderer.settings = rig.renderer.settings
    let twin = painted(variant)
    expect still.renderer.upload(ref twin)
    settleUploadedImages(still.renderer)
    var other: RenderWorld
    other.extract(ref twin)
    var authored: Pixel.Image
    for _ in frames
    {
        authored = expect still.frame(ref other, camera, 64, 64)
    }

    let distance = meanDifference(result, authored)
    Swag.require(distance <= limit, "a variant differs from the scene authored with its materials")
    return result
}

// A variant shows exactly what a scene authored with its materials shows, and leaving it brings the
// first image back.
#[Swag.TestTag("golden")]
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()
    let scene = showroom()
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(rig.renderer)
    var world: RenderWorld
    world.extract(ref scene)
    let own   = checkVariant(ref rig, ref scene, ref world, NoVariant, 0)
    var night = checkVariant(ref rig, ref scene, ref world, 0, 0)
    var neon  = checkVariant(ref rig, ref scene, ref world, 1, 0)
    goldenCheck(ref night, "cpu/variants/night")
    goldenCheck(ref neon, "cpu/variants/neon")
    requireDifferent(own, night, 200, "the variant changes nothing")
    requireDifferent(night, neon, 200, "two variants show the same image")
    Swag.require(countDifferent(own, checkVariant(ref rig, ref scene, ref world, NoVariant, 0)) == 0)

    requireError(try rig.renderer.setVariant(ref scene, 2))
}

// The rays see the materials of the variant too: the ball that glows lights the floor.
#[Swag.TestTag("golden")]
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()
    rig.renderer.settings.emissiveLights = true
    let scene = showroom()
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(rig.renderer)
    var world: RenderWorld
    world.extract(ref scene)
    var neon = checkVariant(ref rig, ref scene, ref world, 1, 0.5, 2)
    goldenCheck(ref neon, "cpu/variants/neon-traced")
}
