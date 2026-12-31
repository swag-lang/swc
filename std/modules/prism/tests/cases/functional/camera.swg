#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Returns the distance at which `camera` frames a sphere of `radius`, as `fit` places it.
func framingDistance(camera: OrbitCamera, radius: f32)->f32 => radius / Math.sin(camera.verticalFov.radians * 0.5) * 1.1

// Fitting frames the box from its center and keeps the direction of the camera.
#test
{
    var camera: OrbitCamera
    camera.yaw   = Angle.fromDegrees(30)
    camera.pitch = Angle.fromDegrees(-10)

    var bounds: Bounds
    bounds.add(Vector3{-1, -1, -1})
    bounds.add(Vector3{1, 3, 1})
    camera.fit(bounds)
    requireVector(camera.target, {0, 1, 0})
    Swag.require(Math.isEqualEpsilon(camera.sceneRadius, bounds.radius(), Tolerance))
    Swag.require(Math.isEqualEpsilon(camera.distance, framingDistance(camera, bounds.radius()), Tolerance))
    Swag.require(Math.isEqualEpsilon(camera.yaw.toDegrees(), 30, Tolerance))
    Swag.require(Math.isEqualEpsilon(camera.pitch.toDegrees(), -10, Tolerance))

    // An empty box frames a unit sphere at the origin, and a single point a tiny one around it.
    var empty: Bounds
    camera.fit(empty)
    requireVector(camera.target, {0, 0, 0})
    Swag.require(camera.sceneRadius == 1)
    Swag.require(Math.isEqualEpsilon(camera.distance, framingDistance(camera, 1), Tolerance))

    var point: Bounds
    point.add(Vector3{4, 5, 6})
    camera.fit(point)
    requireVector(camera.target, {4, 5, 6})
    Swag.require(camera.sceneRadius > 0 and camera.distance > 0)
}

// Orbiting wraps the yaw around the target and stops the pitch short of the poles.
#test
{
    var camera: OrbitCamera
    camera.orbit(Angle.fromDegrees(170), Angle.fromDegrees(100))
    Swag.require(Math.isEqualEpsilon(camera.pitch.toDegrees(), 89, Tolerance))
    camera.orbit(Angle.fromDegrees(20), Angle.fromDegrees(-300))
    Swag.require(Math.isEqualEpsilon(camera.pitch.toDegrees(), -89, Tolerance))
    Swag.require(Math.isEqualEpsilon(camera.yaw.toDegrees(), -170, 0.01))

    // Even at the pole limit the camera stays off the vertical axis, so the view is defined.
    let view = camera.viewMatrix()
    requireVector(view.transformPoint(camera.target), {0, 0, -camera.distance})
}

// Dollying scales the distance within a range set by the scene radius.
#test
{
    var camera: OrbitCamera
    camera.sceneRadius = 2
    camera.distance    = 10
    camera.dolly(0.5)
    Swag.require(Math.isEqualEpsilon(camera.distance, 5, Tolerance))
    camera.dolly(0.0001)
    Swag.require(Math.isEqualEpsilon(camera.distance, 0.02, Tolerance))
    camera.dolly(1e9)
    Swag.require(Math.isEqualEpsilon(camera.distance, 200, Tolerance))
}

// The camera sits on its orbit: in front of the target along +Z at zero angles, on +X at a
// quarter turn of yaw, above it when pitched up.
#test
{
    var camera: OrbitCamera
    camera.target   = {1, 2, 3}
    camera.distance = 4
    requireVector(camera.position(), {1, 2, 7})

    camera.yaw = Angle.fromDegrees(90)
    requireVector(camera.position(), {5, 2, 3})

    camera.yaw   = Angle.fromDegrees(0)
    camera.pitch = Angle.fromDegrees(30)
    requireVector(camera.position(), {1, 2 + 4 * Math.sin(ConstF32.Pi / 6), 3 + 4 * Math.cos(ConstF32.Pi / 6)})
}

// Returns where `point` lands in normalized device coordinates for `camera` and `aspect`.
func project(camera: OrbitCamera, aspect: f32, point: Vector3)->Vector3
{
    let viewProjection = camera.viewMatrix().multiplied(camera.projectionMatrix(aspect))
    return viewProjection.transformPoint(point)
}

// Distant catalog cells cannot raise the automatic near plane past the camera target.
#test
{
    for halfHeight in [0_f32, 3]
    {
        var camera = OrbitCamera{distance: 10, sceneRadius: 10000, halfHeight: halfHeight}
        let first = camera.depthRange()
        Swag.require(first.nearPlane == 5 and first.farPlane == 20010)
        camera.sceneRadius = 100000
        let extended = camera.depthRange()
        Swag.require(extended.nearPlane == first.nearPlane and extended.farPlane == 200010)
        for point in [Vector3{0, 0, 4}, Vector3{}, Vector3{0, 0, -30}]
        {
            let clip = project(camera, 1, point)
            Swag.require(clip.z > -1 and clip.z < 1)
        }

        camera.distance = 4
        Swag.require(camera.depthRange().nearPlane == 2)
        camera.nearClip = 0.25
        let explicit = camera.depthRange()
        Swag.require(explicit.nearPlane == 0.25 and explicit.farPlane == 200004)
        Swag.require(project(camera, 1, {0, 0, 3}).z > -1)
        camera.nearClip = explicit.farPlane
        Swag.require(camera.depthRange().nearPlane == 2)
    }
}

// Models a normalized depth sample using the CPU projection and one f32 storage rounding.
func sampleCameraDepth(camera: OrbitCamera, distance: f32)->struct {stored: f32, distance: f64, clipped: bool}
{
    let point = camera.position() - Vector3{0, 0, distance}
    let depth = project(camera, 16_f32 / 9, point).z
    if depth < -1 or depth > 1
    {
        return {0, 0, true}
    }

    let stored = cast(f32, (cast(f64, depth) + 1) * 0.5)
    let planes = camera.depthRange()
    let near   = cast(f64, planes.nearPlane)
    let far    = cast(f64, planes.farPlane)
    let range  = cast(f64, stored)
    if camera.isOrthographic()
    {
        return {stored, near + range * (far - near), false}
    }

    return {stored, near * far / (far * (1 - range) + near * range), false}
}

// Report how the same ground-level camera samples near and far planes as catalog extent changes.
#test
{
    var maxNearError, maxFarError: [2] f64
    var collapsedFarPairs:         [2] u32
    for halfHeight, kind in [0_f32, 3]
    {
        for distance in [2_f32, 4, 8]
        {
            for radius in [4_f32, 50, 500, 5_000, 50_000]
            {
                var camera    = OrbitCamera{target: {0, 1.6, 0}, distance: distance, sceneRadius: radius, halfHeight: halfHeight}
                let automatic = sampleCameraDepth(camera, 0.25)
                if radius == 4 or radius == 50_000
                {
                    Swag.require(automatic.clipped == (radius == 50_000))
                }

                camera.nearClip = 0.125
                let cockpit = sampleCameraDepth(camera, 0.25)
                let nearby  = sampleCameraDepth(camera, 0.26)
                Swag.require(not cockpit.clipped and not nearby.clipped and nearby.stored > cockpit.stored)
                maxNearError[kind] = Math.max(maxNearError[kind], Math.abs(cockpit.distance - 0.25))
                if radius == 50_000
                {
                    let far     = sampleCameraDepth(camera, 10_000)
                    let farther = sampleCameraDepth(camera, 10_000.01)
                    Swag.require(not far.clipped and not farther.clipped and farther.stored >= far.stored)
                    maxFarError[kind] = Math.max(maxFarError[kind], Math.abs(far.distance - 10_000))
                    if far.stored == farther.stored
                    {
                        collapsedFarPairs[kind] += 1
                    }
                }
            }
        }
    }

    Swag.require(maxNearError[0] < 0.00001 and maxNearError[1] < 0.004)
    Swag.require(not collapsedFarPairs[1])
    Console.printf("Prism CPU depth reconstruction error in meters, perspective near % far %, orthographic near % far %\n",
                   maxNearError[0],
                   maxFarError[0],
                   maxNearError[1],
                   maxFarError[1])
    Console.printf("Prism coincident 10 km depth samples, perspective % orthographic %\n",
                   collapsedFarPairs[0],
                   collapsedFarPairs[1])
}

// Tight framing fits all eight corners, including the near face, in portrait and landscape.
#test
{
    let bounds = Bounds{min: {10, -3, 5}, max: {26, 1, 14}}
    var camera = OrbitCamera{yaw: Angle.fromDegrees(30), pitch: Angle.fromDegrees(20)}
    for aspect in [0.5_f32, 1, 2]
    {
        const Fill = 0.9_f32
        let fitted = camera.tryFit(bounds, aspect, Fill)
        Swag.require(fitted)
        requireVector(camera.target, bounds.center())
        Swag.require(camera.yaw.toDegrees() > 29.99 and camera.pitch.toDegrees() > 19.99)

        var reach: f32
        for index in 8
        {
            let point = project(camera, aspect, bounds.corner(index))
            Swag.require(point.z > -1 and point.z < 1)
            reach = Math.max(reach, Math.max(Math.abs(point.x), Math.abs(point.y)))
        }

        Swag.require(Math.isEqualEpsilon(reach, Fill, Tolerance))
    }

    let distance = camera.distance
    let fitted   = camera.tryFit(bounds, 0)
    Swag.require(not fitted and camera.distance == distance)
    requireVector(camera.target, bounds.center())
}

// A line along the viewing direction still leaves its front point past the near clip plane.
#test
{
    let bounds = Bounds{min: {0, 0, -2}, max: {0, 0, 2}}
    var camera: OrbitCamera
    let fitted = camera.tryFit(bounds, 1)
    Swag.require(fitted)
    Swag.require(project(camera, 1, bounds.max).z > -1)
    Swag.require(project(camera, 1, bounds.min).z < 1)
}

// The target projects to the center, the near and far sides of the scene stay in the depth
// range, and the aspect only narrows the horizontal axis.
#test
{
    var bounds: Bounds
    bounds.add(Vector3{-1, -1, -1})
    bounds.add(Vector3{1, 1, 1})

    var camera: OrbitCamera
    camera.yaw   = Angle.fromDegrees(40)
    camera.pitch = Angle.fromDegrees(25)
    camera.fit(bounds)

    // Returns whether the whole bounding sphere of the scene lies between the clip planes.
    func inDepthRange(camera: OrbitCamera)->bool
    {
        let toward = (camera.position() - camera.target).normalized() * camera.sceneRadius
        let front  = project(camera, 1, camera.target + toward)
        let back   = project(camera, 1, camera.target - toward)
        return front.z > -1 and front.z < back.z and back.z < 1
    }

    let center = project(camera, 1, camera.target)
    Swag.require(Math.isEqualEpsilon(center.x, 0, Tolerance) and Math.isEqualEpsilon(center.y, 0, Tolerance))
    Swag.require(inDepthRange(camera))

    // A camera dollied inside the scene keeps a positive near plane.
    camera.dolly(0)
    Swag.require(camera.distance < camera.sceneRadius)
    Swag.require(project(camera, 1, camera.target).z < 1)

    // A wide viewport shows more of the scene sideways, at the same height.
    camera.fit(bounds)
    let side   = camera.target + camera.viewMatrix().inverted().transformDirection({1, 1, 0})
    let square = project(camera, 1, side)
    let wide   = project(camera, 2, side)
    Swag.require(Math.isEqualEpsilon(wide.x, square.x * 0.5, Tolerance))
    Swag.require(Math.isEqualEpsilon(wide.y, square.y, Tolerance))
}

// An orthographic view keeps sizes at every depth, frames a box by its height and zooms in place.
#test
{
    let bounds = Bounds{min: {-3, -1, -2}, max: {3, 1, 2}}
    var camera = OrbitCamera{yaw: Angle.fromDegrees(25), pitch: Angle.fromDegrees(15), halfHeight: 1}
    for aspect in [0.5_f32, 1, 2]
    {
        Swag.require(camera.tryFit(bounds, aspect, 0.9) and camera.isOrthographic())
        var widest = 0_f32
        for index in 8
        {
            let seen = project(camera, aspect, bounds.corner(index))
            Swag.require(Math.abs(seen.z) < 1, "a corner lies outside the depth range")
            widest = Math.max(widest, Math.max(Math.abs(seen.x), Math.abs(seen.y)))
        }

        Swag.require(Math.isEqualEpsilon(widest, 0.9, 1e-3))
    }

    // One unit up the screen covers as much near the eye as far from it.
    let axes = camera.axes()
    let near = camera.target + axes.back * camera.sceneRadius
    let far  = camera.target - axes.back * camera.sceneRadius
    let unit = 1 / camera.halfHeight
    requireVector(project(camera, 1, near + axes.up) - project(camera, 1, near), {0, unit, 0})
    requireVector(project(camera, 1, far + axes.up) - project(camera, 1, far), {0, unit, 0})
    Swag.require(camera.halfHeightAt(1) == camera.halfHeight and camera.halfHeightAt(50) == camera.halfHeight)

    let eye    = camera.position()
    let height = camera.halfHeight
    camera.dolly(0.5)
    requireVector(camera.position(), eye)
    Swag.require(Math.isEqualEpsilon(camera.halfHeight, height * 0.5, Tolerance))

    camera.fit(bounds)
    Swag.require(camera.depthRange().nearPlane > 0 and camera.halfHeight > bounds.radius())
}



// A backend can negotiate an attachment-specific sample count through IDevice.
// Preparing depth readers and their scene target must agree on the result.
#test
{
    var device: RecordingDevice
    device.featureSet.sampledDepthSamples = 4
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.samples = 4
    renderer.settings.depthOfField.enabled = true
    var scene = screenCube()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 64, height: 48})
    defer gpu.destroyTarget(target)
    let view = renderer.createView()
    defer renderer.destroyView(view)

    for samples in [4_u32, 1]
    {
        device.sampledDepthSampleLimit = samples
        let requests = [RenderView{view: view, target: target, camera: camera, settings: renderer.settings}]
        expect renderer.renderViews(ref world, requests)
        Swag.require(renderer.cameraFrames[0].samples == samples)

        var found = false
        for resource in renderer.graph.resources where resource.name == "scene color"
        {
            found = true
            Swag.require(resource.desc.sampledDepth and resource.desc.samples == samples)
            Swag.require(resource.desc.resolve.isValid() == (samples > 1))
        }
        Swag.require(found)
    }
}
