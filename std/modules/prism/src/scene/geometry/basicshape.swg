#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

impl Primitive
{
    // Makes an axis-aligned box with separate face normals and UVs.
    func box(halfExtent: Vector3, center: Vector3 = {})->Primitive
    {
        var result: Primitive
        result.texCoordSets.resize(1)
        let x = Vector3{halfExtent.x, 0, 0}
        let y = Vector3{0, halfExtent.y, 0}
        let z = Vector3{0, 0, halfExtent.z}
        appendRectangle(ref result, center + x, y, z)
        appendRectangle(ref result, center - x, -y, z)
        appendRectangle(ref result, center + y, -x, z)
        appendRectangle(ref result, center - y, x, z)
        appendRectangle(ref result, center + z, x, y)
        appendRectangle(ref result, center - z, -x, y)
        return #move result
    }

    // Makes a textured rectangle. `right` and `up` reach its sides from `center`; their
    // cross product points toward the front face.
    func rectangle(center, right, up: Vector3)->Primitive
    {
        var result: Primitive
        result.texCoordSets.resize(1)
        appendRectangle(ref result, center, right, up)
        return #move result
    }
}

private func appendRectangle(primitive: *Primitive, center, right, up: Vector3)
{
    let first  = cast(u32, primitive.positions.count)
    let normal = right.cross(up).normalizedOrZero()
    primitive.positions.add([center - right - up, center + right - up, center + right + up, center - right + up])
    primitive.normals.add([normal, normal, normal, normal])
    primitive.texCoordSets[0].add([Vector2{0, 1}, {1, 1}, {1, 0}, {0, 0}])
    primitive.indices.add([first, first + 1, first + 2, first, first + 2, first + 3])
}
