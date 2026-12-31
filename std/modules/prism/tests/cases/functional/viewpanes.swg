#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

const PaneTolerance = 0.001_f32

func isNear(a, b: Vector3)->bool => (a - b).length() < PaneTolerance

// The camera pane draws the request unchanged; the others are orthographic, turn around its
// target and show there the height it shows.
#test
{
    let main = OrbitCamera{target: {1, 2, 3}, distance: 10, yaw: Angle.fromDegrees(30), pitch: Angle.fromDegrees(20), sceneRadius: 4}
    let same = viewPaneCamera(main, .Camera)
    Swag.require(same.distance == 10 and same.halfHeight == 0 and isNear(same.position(), main.position()))

    let shown = main.halfHeightAt(10)
    for projection in [ViewPaneProjection.Top, ViewPaneProjection.Front, ViewPaneProjection.Right, ViewPaneProjection.Isometric]
    {
        let pane = viewPaneCamera(main, projection)
        Swag.require(pane.isOrthographic() and Math.isEqualEpsilon(pane.halfHeight, shown, PaneTolerance))
        Swag.require(isNear(pane.target, main.target))
        // The eye stays out of the scene, or the near plane would cut it.
        Swag.require(pane.distance >= main.sceneRadius * 4 and pane.depthRange().nearPlane > 0)
    }

    Swag.require(viewPaneCamera(main, .Front).yaw.radians == 0 and viewPaneCamera(main, .Front).pitch.radians == 0)
    Swag.require(Math.isEqualEpsilon(viewPaneCamera(main, .Right).yaw.toDegrees(), 90, PaneTolerance))
    Swag.require(Math.isEqualEpsilon(viewPaneCamera(main, .Top).pitch.toDegrees(), 89, PaneTolerance))
}

// A host that brings the target near the eye names the point the derived panes turn around.
#test
{
    let orbit = OrbitCamera{target: {1, 2, 3}, distance: 100, yaw: Angle.fromDegrees(30), pitch: Angle.fromDegrees(20), sceneRadius: 20}

    // The same eye and the same axis, with the target five units away.
    var near = orbit
    near.distance = 5
    near.target  += orbit.position() - near.position()
    Swag.require(isNear(near.position(), orbit.position()))

    let pane = viewPaneCamera(near, .Front, orbit.distance)
    Swag.require(isNear(pane.target, orbit.target))
    Swag.require(Math.isEqualEpsilon(pane.halfHeight, orbit.halfHeightAt(orbit.distance), PaneTolerance))
}

// A pane covers its region, less the line that separates it from the one above or on its left.
#test
{
    let first = viewPaneRegion({region: {0, 0, 0.5, 0.5}}, 200, 100)
    Swag.require(first.x == 0 and first.y == 0 and first.width == 100 and first.height == 50)

    let last = viewPaneRegion({region: {0.5, 0.5, 0.5, 0.5}}, 200, 100)
    Swag.require(last.x == 101 and last.y == 51 and last.width == 99 and last.height == 49)

    // A frame too small for its panes still gives each a pixel inside it.
    let tiny = viewPaneRegion({region: {0.5, 0.5, 0.5, 0.5}}, 1, 1)
    Swag.require(tiny.x == 0 and tiny.y == 0 and tiny.width == 1 and tiny.height == 1)
}
