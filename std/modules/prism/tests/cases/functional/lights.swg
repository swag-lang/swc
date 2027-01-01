#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A sun turned to shine down, a point light in a group moved along X, a spot light, and a hidden
// group holding a light.
func litScene()->Scene
{
    var result: #returntype
    result.lights.add(Light{kind: .Directional, color: {1, 0.5, 0.25}, intensity: 4})
    result.lights.add(Light{kind: .Point, intensity: 10, range: 5})
    result.lights.add(Light{kind: .Spot,
                            intensity: 2,
                            innerConeAngle: Angle.fromDegrees(20),
                            outerConeAngle: Angle.fromDegrees(40)})

    // 0: sun, rotated so that -Z points down.
    result.nodes.add(Node{light: 0, rotation: Quaternion.fromAxisAngle({1, 0, 0}, -Math.ConstF32.Pi / 2)})

    // 1: group moved along X and scaled, 2: its point light.
    var group = Node{translation: {3, 0, 0}, scale: {2, 2, 2}}
    group.children.add(2)
    result.nodes.add(#move group)
    result.nodes.add(Node{light: 1, translation: {0, 1, 0}})

    // 3: spot light at the origin, shining along -Z.
    result.nodes.add(Node{light: 2})

    // 4: hidden group, 5: its light.
    var hidden = Node{visible: false}
    hidden.children.add(5)
    result.nodes.add(#move hidden)
    result.nodes.add(Node{light: 1})

    let roots: [4] u32 = [0, 1, 3, 4]
    result.roots.add(roots)
    return result
}

// Each light a visible node places becomes one world light, placed by its node's world transform
// with its range and intensity untouched by the node's scale.
#test
{
    let scene = litScene()
    var world: RenderWorld
    world.extract(ref scene)
    Swag.require(world.lightCount() == 3)

    let sun   = world.lightOf(0)
    let point = world.lightOf(2)
    let spot  = world.lightOf(3)
    Swag.require(world.containsLight(sun) and world.containsLight(point) and world.containsLight(spot))
    Swag.require(not world.lightOf(5).isValid() and not world.lightOf(1).isValid())

    requireVector(world.lightDirection(sun), {0, -1, 0})
    requireVector(world.lightPosition(point), {3, 2, 0})
    requireVector(world.lightDirection(spot), {0, 0, -1})

    let pointRecord = world.lights.records[point.slot]
    Swag.require(pointRecord.kind == .Point and pointRecord.range == 5)
    requireVector(pointRecord.radiance, {10, 10, 10})
    requireVector(world.lights.records[sun.slot].radiance, {4, 2, 1})
}

// The spot falloff is one inside the inner cone, zero beyond the outer cone, and the square of
// the linear ramp between them, as KHR_lights_punctual describes.
#test
{
    let scene = litScene()
    var world: RenderWorld
    world.extract(ref scene)
    let spot = LightGrid.recordOf(world.lights.records[world.lightOf(3).slot])

    // The vector to the light from a point at an angle of its axis, at any distance.
    func along(degrees: f32)->Shading.F32x3
    {
        let angle = Angle.fromDegrees(degrees)
        return [-3 * angle.sin(), 0, 3 * angle.cos()]
    }

    Swag.require(Math.abs(spot.falloff(along(10)) - 1) < 1e-5)
    Swag.require(spot.falloff(along(45)) == 0)
    let cosInner = Angle.fromDegrees(20).cos()
    let cosOuter = Angle.fromDegrees(40).cos()
    let ramp     = (Angle.fromDegrees(30).cos() - cosOuter) / (cosInner - cosOuter)
    Swag.require(Math.abs(spot.falloff(along(30)) - ramp * ramp) < 1e-4)
}

// A light reaches its authored range or where its intensity falls below the cutoff; a
// directional light reaches everywhere.
#test
{
    let point = RenderLight.from(Light{kind: .Point, intensity: 100})
    Swag.require(Math.abs(point.reach(1) - 10) < 1e-4)

    let ranged = RenderLight.from(Light{kind: .Point, intensity: 100, range: 4})
    Swag.require(ranged.reach(1) == 4)
    Swag.require(RenderLight.from(Light{kind: .Directional}).reach(1) == Swag.F32.Max)
}

// The range of a light fades it by the window of glTF, or by the square of it.
#test
{
    let linear  = Shading.LightRecord{position: [0, 0, 0, 4], kind: cast(u32, LightKind.Point)}
    let squared = Shading.LightRecord{position: [0, 0, 0, 4], kind: cast(u32, LightKind.Point) | 0x200}
    Swag.require(linear.window(2) == 15.0 / 16 and squared.window(2) == 225.0 / 256)
    Swag.require(linear.window(5) == 0 and squared.window(5) == 0)
}

// Refreshing a moved or hidden node moves or removes its light, and showing it again adds one.
#test
{
    var scene = litScene()
    var world: RenderWorld
    world.extract(ref scene)

    scene.nodes[1].translation = {-3, 0, 0}
    world.refresh(ref scene, [1_u32])
    requireVector(world.lightPosition(world.lightOf(2)), {-3, 2, 0})

    let before = world.lightOf(3)
    scene.nodes[3].visible = false
    world.refresh(ref scene, [3_u32])
    Swag.require(world.lightCount() == 2 and not world.containsLight(before))

    scene.nodes[4].visible = true
    world.refresh(ref scene, [4_u32])
    Swag.require(world.lightCount() == 3 and world.containsLight(world.lightOf(5)))
}

// Added lights take free slots under new generations, so a removed light's handle stays dead.
#test
{
    var world: RenderWorld
    let first  = world.addLight(Light{kind: .Point}, Matrix4x4.createTranslation({1, 2, 3}))
    let second = world.addLight(Light{kind: .Spot}, Matrix4x4.createIdentity())
    requireVector(world.lightPosition(first), {1, 2, 3})

    world.removeLight(first)
    Swag.require(not world.containsLight(first) and world.lightCount() == 1)

    let third = world.addLight(Light{kind: .Directional}, Matrix4x4.createIdentity())
    Swag.require(third.slot == first.slot and third.generation != first.generation)
    Swag.require(not world.containsLight(first) and world.containsLight(third) and world.containsLight(second))

    world.setLightTransform(second, Matrix4x4.createTranslation({0, 5, 0}))
    requireVector(world.lightPosition(second), {0, 5, 0})
}

// Luminous flux and intensity convert both ways in the unit of each kind: candela for point,
// spot and tube lights, nits for rect and disk lights, from each face of a two-sided one.
#test
{
    let point = Light{kind: .Point, intensity: 100}
    Swag.require(Math.abs(point.power() - 400 * Math.ConstF32.Pi) < 1e-2)

    var spot = Light{kind: .Spot, outerConeAngle: Angle.fromDegrees(60)}
    spot.setPower(1000)
    Swag.require(Math.abs(spot.intensity - 1000 / Math.ConstF32.Pi) < 1e-2)

    var rect = Light{kind: .Rect, width: 2, height: 0.5}
    rect.setPower(800)
    Swag.require(Math.abs(rect.area() - 1) < 1e-6 and Math.abs(rect.intensity - 800 / Math.ConstF32.Pi) < 1e-2)
    rect.twoSided = true
    Swag.require(Math.abs(rect.power() - 1600) < 1e-1)

    var disk = Light{kind: .Disk, radius: 0.5, intensity: 1000}
    Swag.require(Math.abs(disk.power() - 1000 * Math.ConstF32.Pi * Math.ConstF32.Pi * 0.25) < 1e-1)
    disk.setPower(disk.power() * 2)
    Swag.require(Math.abs(disk.intensity - 2000) < 1e-2)

    // A sphere spreads its intensity over its disk; a tube is a Lambertian capsule of the flux.
    let sphere = Light{kind: .Point, radius: 0.1, intensity: 10}
    Swag.require(Math.abs(sphere.luminance() - 10 / (Math.ConstF32.Pi * 0.01)) < 1e-1)
    let tube = Light{kind: .Tube, radius: 0.05, length: 1, intensity: 10}
    Swag.require(Math.abs(tube.luminance() * tube.area() * Math.ConstF32.Pi - tube.power()) < 1e-2)

    // The sun: 100000 lux over a disk of 0.53 degrees is about 1.6 gigacandela per square meter.
    let sun = Light{kind: .Directional, intensity: 100000, angularDiameter: Angle.fromDegrees(0.53)}
    Swag.require(Math.abs(sun.luminance() / 1.5e9 - 1) < 0.1)

    // An area light without area emits nothing.
    var empty = Light{kind: .Rect, width: 0}
    empty.setPower(100)
    Swag.require(empty.intensity == 0 and RenderLight.from(Light{kind: .Rect, width: 0}).radiance.isZero())
}

// Measure illuminance from the shader records, including the spot's smooth cone edge.
#test
{
    var world: RenderWorld
    let place = Matrix4x4.createIdentity()
    let point = world.addLight({kind: .Point, intensity: 10}, place)
    let spot = Light{kind: .Spot, intensity: 10,
                     innerConeAngle: Angle.fromDegrees(15), outerConeAngle: Angle.fromDegrees(30)}
    let beam = world.addLight(spot, place)

    var grid: LightGrid
    grid.build(ref world, gridView())
    let pointRecord = grid.gpuLights[grid.lightIndex(point.slot)]
    let beamRecord  = grid.gpuLights[grid.lightIndex(beam.slot)]
    for distance in [1.0_f32, 2, 4]
    {
        let toward: Shading.F32x3 = [0, 0, distance]
        let lux = 10 / (distance * distance)
        Swag.require(Math.abs(pointRecord.localIlluminance(toward).x - lux) < 1e-5)
        Swag.require(Math.abs(beamRecord.localIlluminance(toward).x - lux) < 1e-5)
    }

    Swag.require(beamRecord.localIlluminance([0, 0, -1]).x == 0)
    let outer = spot.outerConeAngle.cos()
    let inner = spot.innerConeAngle.cos()
    const Samples = 4096
    var mean: f64
    for i in Samples
    {
        let cosine = outer + (1 - outer) * (cast(f32, i) + 0.5) / Samples
        let sine   = Math.sqrt(1 - cosine * cosine)
        mean += beamRecord.localIlluminance([sine, 0, cosine]).x / Samples
    }

    let flux = mean * (2 * Math.ConstF64.Pi * (1 - outer))
    // The full-intensity inner region is followed by a squared ramp in the cosine.
    let reference = 2 * Math.ConstF64.Pi * spot.intensity * (1 - inner + (inner - outer) / 3)
    Swag.require(Math.abs(flux - reference) < 1e-5)
    Console.printf("15/30 degree spot: integrated % lumens, uniform-cone power % lumens\n", flux, spot.power())
}

// A node orients the shape of an area light: its X axis carries the width or the tube, its Y axis
// the height, and the light faces its -Z axis; the light data carries the axes, the extents and
// the two-sided flag.
#test
{
    var world: RenderWorld
    let turn = Matrix4x4.createTRS({1, 2, 3}, Quaternion.fromAxisAngle({0, 1, 0}, Math.ConstF32.Pi / 2), {3, 3, 3})
    let rect = world.addLight(Light{kind: .Rect, width: 2, height: 1, twoSided: true, intensity: 5}, turn)
    let tube = world.addLight(Light{kind: .Tube, length: 4, radius: 0, intensity: 5}, Matrix4x4.createIdentity())
    let sun  = world.addLight(Light{kind: .Directional, angularDiameter: Angle.fromDegrees(2)}, Matrix4x4.createIdentity())

    // Turned a quarter around Y: X becomes -Z and -Z becomes -X; the scale changes no size.
    requireVector(world.lightPosition(rect), {1, 2, 3})
    requireVector(world.lightAxis(rect), {0, 0, -1})
    requireVector(world.lightDirection(rect), {-1, 0, 0})
    let record = world.lights.records[rect.slot]
    requireVector(record.axisY, {0, 1, 0})
    Swag.require(record.extentX == 1 and record.extentY == 0.5 and record.isOneSided() == false)

    // A tube is at least a millimeter thick.
    Swag.require(Math.abs(world.lights.records[tube.slot].extentY - 0.001) < 1e-7)

    var grid: LightGrid
    grid.build(ref world, gridView())
    let read = grid.gpuLights[grid.lightIndex(rect.slot)]
    Swag.require(read.shape() == .Rect and read.isTwoSided() and read.isFlat() and not read.isDirectional())
    Swag.require(read.axisX.w == 1 and read.axisY.w == 0.5 and read.axisX.z == record.axisX.z)

    // The sun keeps the sine and cosine of its angular radius.
    let round = grid.gpuLights[grid.lightIndex(sun.slot)]
    Swag.require(round.isDirectional() and round.isSized())
    Swag.require(Math.abs(round.axisX.w - Angle.fromDegrees(1).sin()) < 1e-6)
    Swag.require(Math.abs(round.axisY.w - Angle.fromDegrees(1).cos()) < 1e-6)
}

// The barn doors of a rectangle hide it from the points beside their opening: a point in front sees all of it, one on the side a part,
// and one behind a door nothing. Doors that are wide open hide nothing.
#test
{
    var world: RenderWorld
    let place = Matrix4x4.createIdentity()
    let shut  = world.addLight(Light{kind: .Rect, width: 2, height: 2, intensity: 5, barnDoorAngle: Angle.fromDegrees(45), barnDoorLength: 1}, place)
    let open  = world.addLight(Light{kind: .Rect, width: 2, height: 2, intensity: 5, barnDoorAngle: Angle.fromDegrees(90), barnDoorLength: 1}, place)
    var grid: LightGrid
    grid.build(ref world, gridView())
    let doors = grid.gpuLights[grid.lightIndex(shut.slot)]
    let none  = grid.gpuLights[grid.lightIndex(open.slot)]

    // The light faces -Z: `toLight` of a point in front of it has a positive z.
    Swag.require(Math.abs(doors.opening([0, 0, 4]).share - 1) < 1e-4)
    let side = doors.opening([-8, 0, 4]).share
    Swag.require(side > 0 and side < 0.9)
    Swag.require(Math.abs(doors.opening([8, 0, 4]).share - side) < 1e-4)
    Swag.require(doors.opening([-40, 0, 4]).share < 1e-4)
    Swag.require(none.opening([-40, 0, 4]).share == 1)
}

// Changing a light's parameters keeps where it stands; an area light reaches as far as a point
// of its peak intensity, from anywhere on its surface.
#test
{
    var world: RenderWorld
    let place  = Matrix4x4.createTranslation({0, 3, 0})
    let handle = world.addLight(Light{kind: .Point, intensity: 1}, place)
    world.setLight(handle, Light{kind: .Rect, width: 2, height: 2, intensity: 25})
    requireVector(world.lightPosition(handle), {0, 3, 0})

    let record = world.lights.records[handle.slot]
    Swag.require(record.kind == .Rect and record.isOneSided())
    Swag.require(Math.abs(record.peakIntensity() - 100) < 1e-4)
    Swag.require(Math.abs(record.reach(1) - (10 + Math.ConstF32.Sqrt2)) < 1e-4)

    let sphere = RenderLight.from(Light{kind: .Point, radius: 0.5, intensity: 100})
    Swag.require(Math.abs(sphere.reach(1) - 10.5) < 1e-4 and sphere.shadowRadius() == 0.5)
    let tube = RenderLight.from(Light{kind: .Tube, radius: 0.5, length: 3, intensity: 100})
    let halfLength = 1.5 + 0.125 * Math.ConstF32.Pi
    let tubeReach = Math.sqrt(400 / Math.ConstF32.Pi) + Math.sqrt(halfLength * halfLength + 0.25)
    Swag.require(Math.abs(tube.reach(1) - tubeReach) < 1e-4)
}
