#global internal

using Core, Core.Math

// Points drawn between two checks for cancellation.
private const CancellationPoints = 65536_u64

// Replaces the points of a cloud, which a scene cannot draw, with one small tetrahedron each,
// centred on the point and sized from the spacing the cloud has, so it reads as a cloud at any
// distance. A point keeps its color; the normal of a corner points away from the centre.
//
// `cloud` holds at least one position, and one color per position or none. `format` names the file
// format in a failure.
func markPoints(cloud: *const Primitive, format: string, options: ImportOptions)->Primitive fail
{
    let count = cloud.positions.count
    if count * 4 > options.maxVertices or count * 12 > options.maxIndices or count * 4 > Swag.U32.Max
    {
        fail Errors.OverflowError{Errors.mkString(Format.toString("% point cloud exceeds the limit of % vertices once drawn", format, options.maxVertices))}
    }

    let bounds   = cloud.bounds()
    let diagonal = bounds.size().length()
    var radius   = 0.01_f32
    if diagonal > 0
    {
        let spacing = diagonal / Math.pow(cast(f32, count), 1.0 / 3.0)
        radius = Math.clamp(spacing * 0.35, diagonal * 0.0005, diagonal * 0.02)
    }

    let corners: [4] Vector3 = [{1, 1, 1}, {1, -1, -1}, {-1, 1, -1}, {-1, -1, 1}]
    let faces:   [12] u32    = [0, 1, 2, 0, 3, 1, 0, 2, 3, 1, 3, 2]
    var result:  Primitive
    result.material = cloud.material
    result.positions.reserve(count * 4)
    result.normals.reserve(count * 4)
    result.colors.reserve(cloud.colors.count * 4)
    result.indices.reserve(count * 12)
    for point, index in cloud.positions
    {
        let first = cast(u32, index * 4)
        for corner in corners
        {
            let direction = corner.normalized()
            result.positions.add(point + direction * radius)
            result.normals.add(direction)
            if not cloud.colors.isEmpty()
            {
                result.colors.add(cloud.colors[index])
            }
        }

        for face in faces
        {
            result.indices.add(first + face)
        }

        if index % CancellationPoints == CancellationPoints - 1
        {
            try checkImportCancellation(format)
        }
    }

    return #move result
}

// Converts one sRGB color channel in 0..1 to linear light, as the vertex colors of a scene are.
func linearFromSrgb(value: f32)->f32
{
    if value <= 0.04045
    {
        return value / 12.92
    }

    return Math.pow((value + 0.055) / 1.055, 2.4)
}
