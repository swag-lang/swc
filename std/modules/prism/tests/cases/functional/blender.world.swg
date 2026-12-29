#global private

using Core, Core.Math

// Blender 5.3 gives every number here: the radiance Cycles renders along a direction, turned to
// Y up, the projection of its cameras, and the sizes of its area lights.

// The radiance of the environment toward `direction`, read between its texels.
private func radiance(scene: *const Scene, direction: Vector3)->Vector3
{
    let image  = ref scene.environment
    let column = (Math.atan2(direction.z, direction.x) / Math.ConstF32.TwoPi + 0.5) * image.width - 0.5
    let row    = Math.clamp(Math.acos(direction.y) / Math.ConstF32.Pi * image.height - 0.5, 0, cast(f32, image.height - 1))
    let left   = cast(s32, Math.floor(column))
    let top    = cast(s32, row)
    let across = column - left
    let down   = row - top

    func texel(image: *const Pixel.Image, x, y: s32)->Vector3
    {
        let line = image.pixels.storage() + cast(u64, image.height - 1 - y) * cast(u64, image.rowStride)
        return (cast([*] Vector3, line))[(x + image.width) % image.width]
    }

    let bottom = Math.min(top + 1, image.height - 1)
    let upper  = texel(image, left, top) * (1 - across) + texel(image, left + 1, top) * across
    let lower  = texel(image, left, bottom) * (1 - across) + texel(image, left + 1, bottom) * across
    return upper * (1 - down) + lower * down
}

// A packed OpenEXR panorama behind a Mapping node rotated on all three axes, at strength 2.
#test
{
    let scene = expect Scene.load(testFixturePath("world-5.3.blend"))
    Swag.require(scene.environment.isValid() and scene.environment.width == 64)

    let directions = [Vector3{1, 0, 0}, {-1, 0, 0}, {0, 0, -1}, {0, 0, 1}, {0, 1, 0}, {0, -1, 0},
                      {-0.86387, -0.25916, -0.43193}]
    let shown      = [Vector3{1.0156, 1.7018, 1.0742}, {1.732, 1.1748, 1.0742}, {1.9457, 1.5822, 1.0742},
                      {1.3868, 1.3441, 1.0742}, {1.6318, 1.7925, 1.0742}, {0.7992, 1.0099, 1.0742},
                      {1.8378, 1.1744, 1.0742}]
    for direction, index in directions
    {
        // Blender's watts per square meter and steradian are 683 nits, as its lamps are.
        let got = radiance(ref scene, direction) * (1 / 683_f32)
        Swag.require(got.isEqualEpsilon(shown[index], 0.04), Format.toString("direction %: %", index, got).toString())
    }
}

// A plain color at strength 2, and an 8-bit sRGB panorama in a file beside the scene, whose
// bottom left texel is blue and top right texel a pale yellow.
#test
{
    let plain = expect Scene.load(testFixturePath("world-plain-5.3.blend"))
    Swag.require(plain.ignoredExtensions.isEmpty())
    Swag.require((radiance(ref plain, {0, 1, 0}) * (1 / 683_f32)).isEqualEpsilon({1, 0.5, 0.25}, 1e-3))

    let linked = expect Scene.load(testFixturePath("world-png-5.3.blend"))
    Swag.require(linked.environment.isValid() and linked.environment.width == 4 and linked.environment.height == 2)
    let texels = cast([*] f32, linked.environment.pixels.storage())
    Swag.require(Math.abs(texels[0]) < 1e-3 and Math.abs(texels[2] - 0.2158605 * 683) < 0.5)
    Swag.require(Math.abs(texels[21] - 683) < 0.5 and Math.abs(texels[22] - 683) < 0.5)
}

#test
{
    let scene = expect Scene.load(testFixturePath("world-5.3.blend"))
    let points = [Vector3{0.5, 0.25, -3}, {-1, 1, -2}]
    let names  = ["Auto", "Wide", "Tall", "Flat", "FlatWide"]
    let wanted: [5] [2] Vector2 = [[{0.2067901, 0.2620370}, {-1.9537038, 1.0722221}],
                                   [{0.1240741, 0.1572222}, {-1.1722222, 0.6433332}],
                                   [{0.6388889, 0.3916667}, {-3.25, 1.85}],
                                   [{0.0833333, 0.225}, {-1.1666666, 0.6}],
                                   [{0.05, 0.135}, {-0.7, 0.36}]]
    var checked = 0_u64
    for ref camera in scene.cameras
    {
        for name, index in names where camera.name == name
        {
            let projection = camera.projectionMatrix(2)
            for point, order in points
            {
                func row(m: *const Matrix4x4, point: Vector3, column: u32)->f32
                    => point.x * m.m[0, column] + point.y * m.m[1, column] + point.z * m.m[2, column] + m.m[3, column]

                let w = row(ref projection, point, 3)
                Swag.require(Math.abs(row(ref projection, point, 0) / w - wanted[index][order].x) < 1e-4 and
                             Math.abs(row(ref projection, point, 1) / w - wanted[index][order].y) < 1e-4, name)
            }

            checked += 1
        }
    }

    Swag.require(checked == 5)
}

// The objects scale the area lights, and their power stays: one data-block gives one light per
// scale.
#test
{
    let scene = expect Scene.load(testFixturePath("world-5.3.blend"))
    Swag.require(scene.lights.count == 5)

    func lightOf(scene: *const Scene, name: string)->Light
    {
        for ref node in scene.nodes where node.name == name and node.light != NoLight
        {
            return scene.lights[node.light]
        }

        Swag.require(false, name)
        return {}
    }

    let square = lightOf(ref scene, "Square")
    Swag.require(square.kind == .Rect and Math.abs(square.width - 1) < 1e-5 and Math.abs(square.height - 1.5) < 1e-5)

    let panel = lightOf(ref scene, "Panel")
    let large = lightOf(ref scene, "PanelLarge")
    let same  = lightOf(ref scene, "PanelSame")
    Swag.require(panel.width == 0.5 and panel.height == 0.25 and same.intensity == panel.intensity)
    Swag.require(Math.abs(large.width - 2) < 1e-5 and Math.abs(large.height - 0.5) < 1e-5)
    Swag.require(Math.abs(large.intensity * 8 - panel.intensity) < panel.intensity * 1e-5)

    let round = lightOf(ref scene, "Round")
    let oval  = lightOf(ref scene, "Oval")
    Swag.require(round.kind == .Disk and Math.abs(round.radius - 0.5) < 1e-5)
    Swag.require(oval.kind == .Disk and Math.abs(oval.radius - 0.25) < 1e-5)
}
