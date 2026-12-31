#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Returns a primitive whose positions span the box from `low` to `high`, with `triangles`
// triangles.
func boxPrimitive(low, high: Vector3, triangles: u32)->Primitive
{
    var result: #returntype
    result.positions.add(low)
    result.positions.add(high)
    result.positions.add({low.x, high.y, low.z})
    for _ in triangles
    {
        let triangle: [3] u32 = [0, 1, 2]
        result.indices.add(triangle)
    }

    return result
}

// Returns a mesh of the single primitive `boxPrimitive` builds.
func boxMesh(low, high: Vector3, triangles: u32)->Mesh
{
    var result: #returntype
    result.primitives.add(boxPrimitive(low, high, triangles))
    return result
}

// An empty box has no extent, ignores an empty box added to it, and stays empty when transformed.
#test
{
    var bounds: Bounds
    Swag.require(bounds.isEmpty())
    Swag.require(bounds.radius() == 0)
    Swag.require(bounds.transformed(Matrix4x4.createTranslation({1, 2, 3})).isEmpty())

    var other: Bounds
    bounds.add(other)
    Swag.require(bounds.isEmpty())

    // One point makes a box of zero size, which is no longer empty.
    bounds.add(Vector3{1, 2, 3})
    Swag.require(not bounds.isEmpty())
    Swag.require(bounds.radius() == 0)
    requireVector(bounds.center(), {1, 2, 3})
}

// Points and boxes grow the box on each axis independently.
#test
{
    var bounds: Bounds
    bounds.add(Vector3{1, -2, 3})
    bounds.add(Vector3{-1, 4, 0})
    requireVector(bounds.min, {-1, -2, 0})
    requireVector(bounds.max, {1, 4, 3})
    requireVector(bounds.center(), {0, 1, 1.5})
    requireVector(bounds.size(), {2, 6, 3})
    Swag.require(Math.isEqualEpsilon(bounds.radius(), 3.5, Tolerance))

    var other: Bounds
    other.add(Vector3{5, 0, -7})
    bounds.add(other)
    requireVector(bounds.min, {-1, -2, -7})
    requireVector(bounds.max, {5, 4, 3})
}

// A transformed box contains every transformed corner, also when a rotation swaps the axes.
#test
{
    var bounds: Bounds
    bounds.add(Vector3{0, 0, 0})
    bounds.add(Vector3{1, 2, 3})

    let moved = bounds.transformed(Matrix4x4.createTRS({10, 0, 0}, Quaternion.Identity, {2, 2, 2}))
    requireVector(moved.min, {10, 0, 0})
    requireVector(moved.max, {12, 4, 6})

    let quarterTurn = Quaternion.fromAxisAngle({0, 1, 0}, ConstF32.Pi * 0.5)
    let turned      = bounds.transformed(Matrix4x4.createTRS({}, quarterTurn, {1, 1, 1}))
    requireVector(turned.size(), {3, 2, 1})
}

// A node scales, rotates, then translates, unless its matrix replaces the three.
#test
{
    var node: Node
    requireVector(node.localTransform().transformPoint({1, 2, 3}), {1, 2, 3})

    node.translation = {1, 2, 3}
    node.scale       = {2, 2, 2}
    node.rotation    = Quaternion.fromAxisAngle({0, 0, 1}, ConstF32.Pi * 0.5)
    requireVector(node.localTransform().transformPoint({1, 0, 0}), {1, 4, 3})

    // The matrix is ignored until `hasMatrix` is set, then it replaces the TRS fields.
    node.matrix = Matrix4x4.createTranslation({5, 0, 0})
    requireVector(node.localTransform().transformPoint({0, 0, 0}), {1, 2, 3})
    node.hasMatrix = true
    requireVector(node.localTransform().transformPoint({0, 0, 0}), {5, 0, 0})
}

// Builds two roots, the first with a child, and one node that no root reaches. Every node places
// a two-triangle mesh spanning the unit box.
func hierarchy()->Scene
{
    var result: #returntype
    result.meshes.add(boxMesh({0, 0, 0}, {1, 1, 1}, 2))

    var parent = Node{mesh: 0, translation: {10, 0, 0}, scale: {2, 2, 2}}
    parent.children.add(1)
    result.nodes.add(#move parent)
    result.nodes.add(Node{mesh: 0, translation: {0, 5, 0}})
    result.nodes.add(Node{mesh: 0, translation: {100, 100, 100}})
    result.nodes.add(Node{mesh: 0, translation: {-3, 0, 0}})
    result.roots.add(0)
    result.roots.add(3)
    return result
}

// A child composes its transform with its parent's, and a node no root reaches keeps the identity.
#test
{
    let scene      = hierarchy()
    let transforms = scene.worldTransforms()
    Swag.require(transforms.count == 4)
    requireVector(transforms[0].transformPoint({1, 0, 0}), {12, 0, 0})
    requireVector(transforms[1].transformPoint({0, 0, 0}), {10, 10, 0})
    requireVector(transforms[1].transformPoint({1, 0, 0}), {12, 10, 0})
    requireVector(transforms[2].transformPoint({1, 2, 3}), {1, 2, 3})
    requireVector(transforms[3].transformPoint({0, 0, 0}), {-3, 0, 0})
}

// Only the nodes the roots reach are drawn, so only they count in the bounds and the triangles.
#test
{
    let scene = hierarchy()
    Swag.require(scene.triangleCount() == 6)

    let bounds = scene.bounds()
    requireVector(bounds.min, {-3, 0, 0})
    requireVector(bounds.max, {12, 12, 2})

    var empty: Scene
    Swag.require(empty.bounds().isEmpty() and empty.triangleCount() == 0)
}

// A mesh placed by two nodes counts once per node, and its box covers all its primitives.
#test
{
    var mesh = boxMesh({0, 0, 0}, {1, 1, 1}, 1)
    mesh.primitives.add(boxPrimitive({-2, 0, 0}, {0, 3, 0}, 3))
    Swag.require(mesh.primitives[1].triangleCount() == 3)

    let box = mesh.bounds()
    requireVector(box.min, {-2, 0, 0})
    requireVector(box.max, {1, 3, 1})

    var scene: Scene
    scene.meshes.add(#move mesh)
    scene.nodes.add(Node{mesh: 0})
    scene.nodes.add(Node{mesh: 0, translation: {0, 0, 5}})
    scene.nodes.add(Node{})
    scene.roots.add(0)
    scene.roots.add(1)
    scene.roots.add(2)
    Swag.require(scene.triangleCount() == 8)
    requireVector(scene.bounds().max, {1, 3, 6})
}

#test
{
    // A shift moves what a camera shows without turning it: the center of the image is then the
    // point that was that many halves of the image to the right and above.
    for kind in [CameraKind.Perspective, .Orthographic]
    {
        for farPlane in [0_f32, 100]
        {
            if kind == .Orthographic and farPlane == 0
            {
                continue
            }

            let camera = Camera{kind: kind, aspect: 2, xMagnify: 4, yMagnify: 2, farPlane: farPlane}
            var moved  = camera
            moved.xShift = 0.5
            moved.yShift = -1
            for point in [Vector4{0, 0, -5, 1}, Vector4{3, 1, -5, 1}]
            {
                let still = camera.projectionMatrix(1).transformVector(point)
                let clip  = moved.projectionMatrix(1).transformVector(point)
                Swag.require(Math.isEqualEpsilon(clip.x / clip.w, still.x / still.w - 0.5, 1e-5))
                Swag.require(Math.isEqualEpsilon(clip.y / clip.w, still.y / still.w + 1, 1e-5))
                Swag.require(Math.isEqualEpsilon(clip.z / clip.w, still.z / still.w, 1e-5))
            }
        }
    }
}
