#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors


// Returns the region that the brush of a volume actor covers, in the space of its brush component.
// A volume without a saved shape gives an invalid region.
func readBrushBounds(package: *const Package, component: ObjectExport)->Prism.Bounds fail
{
    let reference = try package.objectReference(component, "BrushBodySetup")
    if reference <= 0 or cast(u64, reference) > package.exports.count
    {
        return {}
    }

    var reader = try package.objectData(package.exports[cast(u64, reference - 1)])
    try package.beginObjectProperties(ref reader)
    var property: Property
    while try package.readProperty(ref reader, ref property)
    {
        if package.name(property.nameIndex) == "AggGeom"
        {
            var shapes    = Archive{bytes: property.data}
            let primitive = try readCollisionShapes(package, ref shapes)
            var result: Prism.Bounds
            for position in primitive.positions
            {
                result.add(position)
            }

            return result
        }
    }

    return {}
}

// Reads boxes, spheres and indexed convex shapes from the editor properties of a mesh's BodySetup.
// The result is a preview of the saved collision, with no dependency on cooked physics data.
func readMeshCollision(package: *const Package, objectIndex: u64)->ImportedMesh fail
{
    let mesh = package.exports[objectIndex]
    var body: ObjectExport
    for object in package.exports where object.outer == cast(s32, objectIndex + 1) and package.className(object) == "BodySetup"
    {
        if body.size
        {
            fail UnsupportedFormatError{"The Unreal static mesh has multiple local collision bodies."}
        }

        body = object
    }

    if not body.size
    {
        fail UnsupportedFormatError{"The Unreal static mesh has no local collision body."}
    }

    var reader = try package.objectData(body)
    try package.beginObjectProperties(ref reader)
    var property: Property
    while try package.readProperty(ref reader, ref property)
    {
        if package.name(property.nameIndex) != "AggGeom"
        {
            continue
        }

        var shapes = Archive{bytes: property.data}
        var primitive = try readCollisionShapes(package, ref shapes)
        if not primitive.indices.isEmpty()
        {
            var imported = ImportedMesh{geometry: .Collision}
            imported.mesh.name = String.from(package.name(mesh.nameIndex))
            imported.mesh.primitives.add(#move primitive)
            // The collision surface carries no UVs or Unreal material slots.
            imported.slots.add(Swag.U32.Max)
            return #move imported
        }

        break
    }

    fail UnsupportedFormatError{"The Unreal static mesh has no supported collision shapes."}
}

private func readCollisionShapes(package: *const Package, reader: *Archive)->Prism.Primitive fail
{
    var primitive: Prism.Primitive
    var property:  Property
    while try package.readProperty(reader, ref property)
    {
        if package.name(property.typeIndex) != "ArrayProperty"
        {
            continue
        }

        var array = Archive{bytes: property.data}
        let shape = package.name(property.nameIndex)
        if shape != "ConvexElems" and shape != "BoxElems" and shape != "SphereElems"
        {
            if try array.elements()
            {
                fail UnsupportedFormatError{"The Unreal collision body contains an unsupported shape."}
            }

            continue
        }

        let count = try package.beginStructArray(ref array)
        for _ in count
        {
            try checkCancellation()
            switch shape
            {
            case "BoxElems":    try appendCollisionBox(package, ref array, ref primitive)
            case "SphereElems": try appendCollisionSphere(package, ref array, ref primitive)
            default:            try appendCollisionHull(package, ref array, ref primitive)
            }
        }
    }

    return #move primitive
}

private func appendCollisionBox(package: *const Package, reader: *Archive, primitive: *Prism.Primitive) fail
{
    var center, angles, dimensions: Vector3
    var property: Property
    while try package.readProperty(reader, ref property)
    {
        var field = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "Center":   center       = prismMeshVector(try readVector(ref field), 0.01)
        case "Rotation": angles       = try readVector(ref field)
        case "X":        dimensions.x = try field.float32()
        case "Y":        dimensions.z = try field.float32()
        case "Z":        dimensions.y = try field.float32()
        default: break
        }
    }

    if not dimensions.isFinite() or dimensions.x <= 0 or dimensions.y <= 0 or dimensions.z <= 0
    {
        fail InvalidFormatError{"An Unreal collision box needs finite positive dimensions."}
    }

    let rotation = unrealRotation(angles)
    let box      = Prism.Primitive.box(dimensions * 0.005)
    let start    = cast(u32, primitive.positions.count)
    for position in box.positions
    {
        let point = rotation.rotate(position) + center
        if not point.isFinite()
        {
            fail InvalidFormatError{"The Unreal collision box transform puts a vertex outside the finite range."}
        }

        primitive.positions.add(point)
    }

    for normal in box.normals
    {
        primitive.normals.add(rotation.rotate(normal))
    }

    for index in box.indices
    {
        primitive.indices.add(start + index)
    }
}

private func appendCollisionSphere(package: *const Package, reader: *Archive, primitive: *Prism.Primitive) fail
{
    var center: Vector3
    var radius: f32
    var property: Property
    while try package.readProperty(reader, ref property)
    {
        var field = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "Center": center = prismMeshVector(try readVector(ref field), 0.01)
        case "Radius": radius = (try field.float32()) * 0.01
        default: break
        }
    }

    if not Math.isFinite(radius) or radius <= 0 or not center.isFinite()
    {
        fail InvalidFormatError{"An Unreal collision sphere needs a finite center and positive radius."}
    }

    let sphere = spherePrimitive(radius, center)
    let start  = cast(u32, primitive.positions.count)
    primitive.positions.add(sphere.positions.toSlice())
    primitive.normals.add(sphere.normals.toSlice())
    for index in sphere.indices
    {
        primitive.indices.add(start + index)
    }
}

private func appendCollisionHull(package: *const Package, reader: *Archive, primitive: *Prism.Primitive) fail
{
    var vertices:  Array!{Vector3}
    var indices:   Array!{u32}
    var transform = Transform3.Identity
    var property:  Property
    while try package.readProperty(reader, ref property)
    {
        var field = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "VertexData":
            let count = try package.beginStructArray(ref field)
            if count < 4
            {
                fail InvalidFormatError{"An Unreal convex collision hull needs at least four vertices."}
            }

            let stride = (field.bytes.count - field.offset) / count
            if (stride != 12 and stride != 24) or field.offset + stride * count != field.bytes.count
            {
                fail UnsupportedFormatError{"Unsupported Unreal convex collision vertex layout."}
            }

            for _ in count
            {
                var vertex = Archive{bytes: try field.read(stride)}
                let point  = try readVector(ref vertex)
                vertices.add({point.x * 0.01, point.z * 0.01, point.y * 0.01})
            }

        case "IndexData":
            let count = try field.elements()
            for _ in count
            {
                indices.add(try field.number!{u32}())
            }

        case "Transform":
            transform = try readTaggedTransform(package, ref field)

        default: break
        }
    }

    if indices.count < 12 or indices.count % 3 or vertices.count < 4
    {
        fail UnsupportedFormatError{"The Unreal convex collision hull has no complete triangle list."}
    }

    var center: Vector3
    for ref vertex in vertices
    {
        let point = transform.transformPoint(deref vertex)
        if not point.isFinite()
        {
            fail InvalidFormatError{"The Unreal collision transform puts a vertex outside the finite range."}
        }

        deref vertex = point
        center += point / cast(f32, vertices.count)
    }

    for triangle in indices.count / 3
    {
        let face = indices.toSlice()[triangle * 3 until (triangle + 1) * 3]
        for index in face where index >= vertices.count
        {
            fail InvalidFormatError{"An Unreal collision triangle references a missing vertex."}
        }

        let a = vertices[face[0]]
        var b = vertices[face[1]]
        var c = vertices[face[2]]
        var n = (b - a).cross(c - a).normalizedOrZero()
        if n == Vector3.Zero
        {
            continue
        }

        if n.dot(a - center) < 0
        {
            swap(ref b, ref c)
            n = -n
        }

        let start = cast(u32, primitive.positions.count)
        primitive.positions.add([a, b, c])
        primitive.normals.add([n, n, n])
        primitive.indices.add([start, start + 1, start + 2])
    }
}
