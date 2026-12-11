#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Side of the rendered images: odd, so that the center pixel looks along the camera axis.
const LitSize = 33_u32

// Returns a square of side `side` at height `height`, facing up, as one primitive of material zero.
func square(side, height: f32, center: Vector3 = {})->Primitive
{
    var result: #returntype
    result.material = 0
    let half = side * 0.5
    let corners: [4] Vector3 = [{-half, height, -half}, {half, height, -half}, {half, height, half}, {-half, height, half}]
    for corner in corners
    {
        result.positions.add(corner + center)
        result.normals.add({0, 1, 0})
    }

    let indices: [6] u32 = [0, 2, 1, 0, 3, 2]
    result.indices.add(indices)
    return result
}

// A white rough dielectric ground of 20 meters, and the lights `lights` placed by `places`.
func litGround(lights: [..] const Light, places: [..] const Matrix4x4, occluder: bool = false)->Scene
{
    var result: #returntype
    var mesh:   Mesh
    mesh.primitives.add(square(20, 0))
    if occluder
    {
        mesh.primitives.add(square(1, 1))
    }

    result.meshes.add(#move mesh)
    result.materials.add(Material{baseColor: {1, 1, 1, 1}, metallic: 0, roughness: 1})
    result.nodes.add(Node{mesh: 0})
    result.roots.add(0)
    for light, index in lights
    {
        result.lights.add(light)
        var node = Node{light: cast(u32, index), hasMatrix: true}
        node.matrix = places[index]
        result.nodes.add(#move node)
        result.roots.add(cast(u32, result.nodes.count - 1))
    }

    return result
}

// A camera looking almost straight down at `target`, five meters above it.
func overhead(target: Vector3)->OrbitCamera
{
    var result: #returntype
    result.target      = target
    result.distance    = 5
    result.pitch       = Angle.fromDegrees(89)
    result.sceneRadius = 12
    return result
}

// Renders `scene` from `camera` with linear output and returns the image.
func renderLinear(gpu: IDevice, scene: *const Scene, camera: OrbitCamera, shadows: bool = true)->Pixel.Image fail
{
    var renderer = try Renderer.create(gpu)
    renderer.settings.toneMapper      = .Clamp
    renderer.settings.shadows.enabled = shadows
    try renderer.upload(scene)
    var world: RenderWorld
    world.extract(scene)

    let target = try gpu.createTarget({width: LitSize, height: LitSize})
    defer gpu.destroyTarget(target)
    try renderer.render(ref world, camera, target, {0, 0, 0, 1})
    return try gpu.readTarget(target)
}

// Returns the linear red value of the pixel at `x`, `y`, decoded from sRGB.
func linearRed(image: Pixel.Image, x, y: s32)->f32
{
    let code = cast(f32, image.pixelColor(x, y).r) / 255
    return code <= 0.04045 ? code / 12.92 : Math.pow((code + 0.055) / 1.055, 2.4)
}

// Returns the radiance a white rough dielectric of normal `n` reflects toward `v` under the
// illuminance `illuminance` from `l`, as the glTF Sample Viewer computes it.
func whiteRough(n, v, l: Vector3, illuminance: f32)->f32
{
    let h  = (l + v).normalized()
    let nl = Math.clamp(n.dot(l), 0, 1)
    let nv = Math.clamp(n.dot(v), 0, 1)
    let nh = Math.clamp(n.dot(h), 0, 1)
    let vh = Math.clamp(v.dot(h), 0, 1)
    let a2: f32 = 1
    let f  = nh * nh * (a2 - 1) + 1
    let d  = a2 / (Math.ConstF32.Pi * f * f)
    let gv = nl * Math.sqrt(nv * nv * (1 - a2) + a2)
    let gl = nv * Math.sqrt(nl * nl * (1 - a2) + a2)
    let fresnel  = 0.04 + 0.96 * Math.pow(1 - vh, 5)
    let diffuse  = 1 / Math.ConstF32.Pi
    let specular = 0.5 / (gv + gl) * d
    return illuminance * nl * (diffuse + (specular - diffuse) * fresnel)
}

// A point light's share of a pixel follows the inverse square law and the range window of
// KHR_lights_punctual: doubling the light adds exactly what one light gives, which matches the
// Sample Viewer's formula at three heights and with a range.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    let device = expect OglDevice.open()
    defer OglDevice.close(device)
    let gpu: IDevice = device
    let camera = overhead({})
    let eye    = camera.position()

    // Height, intensity and range of each case: the light sits straight above the center.
    let heights: [4] f32     = [1, 2, 3, 2]
    let intensities: [4] f32 = [0.3, 1.2, 2.7, 2.4]
    let ranges: [4] f32      = [0, 0, 0, 2.5]
    for index in 4
    {
        let light = Light{kind: .Point, intensity: intensities[index], range: ranges[index]}
        let place = Matrix4x4.createTranslation({0, heights[index], 0})
        let one: [1] Light       = [light]
        let two: [2] Light       = [light, light]
        let atOne: [1] Matrix4x4 = [place]
        let atTwo: [2] Matrix4x4 = [place, place]
        let lonely = litGround(one, atOne)
        let paired = litGround(two, atTwo)
        let single = expect renderLinear(gpu, ref lonely, camera)
        let double = expect renderLinear(gpu, ref paired, camera)
        let share  = linearRed(double, 16, 16) - linearRed(single, 16, 16)

        let distance = heights[index]
        var window: f32 = 1
        if ranges[index] > 0
        {
            window = Math.clamp(1 - Math.pow(distance / ranges[index], 4), 0, 1)
        }

        let expected = whiteRough({0, 1, 0}, eye.normalized(), {0, 1, 0}, intensities[index] * window / (distance * distance))
        Swag.require(Math.abs(share - expected) < 0.012 + expected * 0.04, "a point light's share differs from KHR_lights_punctual")
    }
}

// A unit square one meter above the ground shadows it from a sun shining at 45 degrees along
// +X: the ground at x = 1 is in shadow, the ground at x = -1 is lit, and without shadows both are
// lit alike.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    let device = expect OglDevice.open()
    defer OglDevice.close(device)
    let gpu: IDevice = device

    let sun: [1] Light       = [Light{kind: .Directional, intensity: 1}]
    let place: [1] Matrix4x4 = [Matrix4x4.createLookAt({0, 0, 0}, {1, -1, 0}, {0, 1, 0}).inverted()]
    let scene  = litGround(sun, place, occluder: true)
    let camera = overhead({0, 0, 0})

    // The pixels where the ground at x = 1 and x = -1 shows.
    let viewProjection = camera.viewMatrix().multiplied(camera.projectionMatrix(1))
    func pixelOf(viewProjection: Matrix4x4, point: Vector3)->(s32, s32)
    {
        let ndc = viewProjection.transformPoint(point)
        return (cast(s32, (ndc.x + 1) * 0.5 * LitSize), cast(s32, (1 - ndc.y) * 0.5 * LitSize))
    }

    let (shadedX, shadedY) = pixelOf(viewProjection, {1, 0, 0})
    let (litX, litY)       = pixelOf(viewProjection, {-1, 0, 0})

    let shadowed = expect renderLinear(gpu, ref scene, camera)
    let inShadow = linearRed(shadowed, shadedX, shadedY)
    let inLight  = linearRed(shadowed, litX, litY)
    let sunShare = whiteRough({0, 1, 0}, camera.position().normalized(), Vector3{-1, 1, 0}.normalized(), 1)
    Swag.require(Math.abs(inLight - inShadow - sunShare) < 0.012 + sunShare * 0.04, "the ground under the occluder is not in its shadow")

    let unshadowed = expect renderLinear(gpu, ref scene, camera, shadows: false)
    Swag.require(Math.abs(linearRed(unshadowed, shadedX, shadedY) - linearRed(unshadowed, litX, litY)) < 0.03)
    Swag.require(Math.abs(linearRed(unshadowed, litX, litY) - inLight) < 0.03)
}
