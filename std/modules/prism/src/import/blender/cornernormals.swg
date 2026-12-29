#global #[Swag.StrictSafety]
#global namespace Blender

using Core, Core.Math

// Beyond this dot product a corner normal frame has no direction, as in Blender.
private const CornerSpaceLimit = 1 - 1e-4_f32

// The connectivity of a mesh, with what the file says about sharp faces, edges and normals.
struct CornerTopology
{
    faceStarts:     Array!{u32}       // First corner of every face, and the corner count.
    cornerVertices: Array!{u32}
    cornerEdges:    Array!{u32}       // Edge from each corner to the next one of its face.
    faceNormals:    Array!{Vector3}
    faceSharp:      Array!{bool}
    edgeSharp:      Array!{bool}      // Edges marked sharp, one per edge of the mesh.
    offsets:        Array!{s16}       // Two per corner when the file adjusts the computed normals.
    minSharpCos:    f32 = -2          // Edges whose face normals disagree more than this are sharp.
}

// Computes Blender's corner normals: the faces around a vertex that smooth edges connect form a
// fan, which shares one normal weighted by the corner angles, then adjusted by the file's offsets.
func cornerNormals(mesh: *const CornerTopology, positions: [..] const Vector3)->Array!{Vector3} fail
{
    let cornerCount = mesh.cornerVertices.count
    var faceOf: Array!{u32}
    faceOf.resize(cornerCount)
    for face in mesh.faceStarts.count - 1
    {
        for corner in mesh.faceStarts[face] until mesh.faceStarts[face + 1]
        {
            faceOf[corner] = cast(u32, face)
        }
    }

    var uses, firstCorner, secondCorner: Array!{u32}
    uses.resize(mesh.edgeSharp.count)
    firstCorner.resize(mesh.edgeSharp.count)
    secondCorner.resize(mesh.edgeSharp.count)
    for edge, corner in mesh.cornerEdges
    {
        if not uses[edge]
        {
            firstCorner[edge] = cast(u32, corner)
        }
        else
        {
            secondCorner[edge] = cast(u32, corner)
        }

        uses[edge] = Math.min(uses[edge] + 1, 3)
    }

    // An edge that does not join exactly two consistently wound smooth faces ends a fan.
    var sharp: Array!{bool}
    sharp.resize(mesh.edgeSharp.count)
    for edge in mesh.edgeSharp.count
    {
        if mesh.edgeSharp[edge] or uses[edge] != 2
        {
            sharp[edge] = true
            continue
        }

        let a     = firstCorner[edge]
        let b     = secondCorner[edge]
        let faceA = faceOf[a]
        let faceB = faceOf[b]
        sharp[edge] = faceA == faceB or
                      mesh.faceSharp[faceA] or
                      mesh.faceSharp[faceB] or
                      mesh.cornerVertices[a] == mesh.cornerVertices[b] or
                      mesh.faceNormals[faceA].dot(mesh.faceNormals[faceB]) < mesh.minSharpCos
    }

    func previous(mesh: *const CornerTopology, faceOf: [..] const u32, corner: u32)->u32
    {
        let face = faceOf[corner]
        return corner == mesh.faceStarts[face] ? mesh.faceStarts[face + 1] - 1 : corner - 1
    }

    func next(mesh: *const CornerTopology, faceOf: [..] const u32, corner: u32)->u32
    {
        let face = faceOf[corner]
        return corner + 1 == mesh.faceStarts[face + 1] ? mesh.faceStarts[face] : corner + 1
    }

    var result: #returntype
    result.resize(cornerCount)
    var done: Array!{bool}
    done.resize(cornerCount)
    var fan:     Array!{u32}
    var vectors: Array!{Vector3}

    // Open fans start at a sharp edge. A fan that closes on itself starts at its first corner.
    for pass in 2
    {
        for start in cast(u32, cornerCount)
        {
            if done[start] or (pass == 0 and not sharp[mesh.cornerEdges[start]])
            {
                continue
            }

            let vertex    = mesh.cornerVertices[start]
            let firstEdge = mesh.cornerEdges[start]
            fan.clear()
            fan.add(start)
            done[start] = true
            var corner = start
            for
            {
                let before = previous(mesh, faceOf.toSlice(), corner)
                let edge   = mesh.cornerEdges[before]
                if sharp[edge] or edge == firstEdge
                {
                    break
                }

                let other = firstCorner[edge] == before ? secondCorner[edge] : firstCorner[edge]
                corner    = mesh.cornerVertices[other] == vertex ? other : next(mesh, faceOf.toSlice(), other)
                if done[corner] or mesh.cornerVertices[corner] != vertex
                {
                    break
                }

                fan.add(corner)
                done[corner] = true
            }

            let origin = positions[vertex]
            var edgeTo = (positions[mesh.cornerVertices[next(mesh, faceOf.toSlice(), start)]] - origin).normalizedOrZero()
            let first  = edgeTo
            vectors.clear()
            vectors.add(first)
            var sum: Vector3
            var offsetX, offsetY: s64
            for member in fan
            {
                let before    = previous(mesh, faceOf.toSlice(), member)
                let following = (positions[mesh.cornerVertices[before]] - origin).normalizedOrZero()
                sum += mesh.faceNormals[faceOf[member]] * Math.acos(Math.clamp(edgeTo.dot(following), -1, 1))
                if mesh.cornerEdges[before] != firstEdge
                {
                    vectors.add(following)
                }

                edgeTo = following
                if mesh.offsets.count
                {
                    offsetX += mesh.offsets[cast(u64, member) * 2]
                    offsetY += mesh.offsets[cast(u64, member) * 2 + 1]
                }
            }

            var normal = sum.normalizedOrZero()
            if normal.isZero()
            {
                normal = mesh.faceNormals[faceOf[fan.back()]]
            }

            if mesh.offsets.count
            {
                // Blender averages the stored shorts of a fan, truncating toward zero.
                let x = offsetX / cast(s64, fan.count)
                let y = offsetY / cast(s64, fan.count)
                normal = adjustNormal(normal, first, edgeTo, vectors.toSlice(), x, y)
            }

            for member in fan
            {
                result[member] = normal
            }

            if start % 4096 == 0
            {
                try checkImportCancellation("Blender")
            }
        }
    }

    return result
}

// Turns a fan normal by the two angles Blender stores, in the frame made of that normal and the
// first edge of the fan.
private func adjustNormal(normal, first, last: Vector3, vectors: [..] const Vector3, x, y: s64)->Vector3
{
    if (not x and not y) or
       Math.abs(first.dot(normal)) >= CornerSpaceLimit or
       Math.abs(last.dot(normal)) >= CornerSpaceLimit
    {
        return normal
    }

    var alphaSum = 0_f32
    for vector in vectors
    {
        alphaSum += Math.acos(Math.clamp(vector.dot(normal), -1, 1))
    }

    let referenceAlpha = alphaSum / cast(f32, vectors.count)
    let reference      = (first - normal * first.dot(normal)).normalizedOrZero()
    let ortho          = normal.cross(reference).normalizedOrZero()
    let other          = (last - normal * last.dot(normal)).normalizedOrZero()
    let cosine         = reference.dot(other)
    var referenceBeta  = 2 * Math.ConstF32.Pi
    if cosine < CornerSpaceLimit
    {
        referenceBeta = Math.acos(Math.clamp(cosine, -1, 1))
        if ortho.dot(other) < 0
        {
            referenceBeta = 2 * Math.ConstF32.Pi - referenceBeta
        }
    }

    let alphaFactor = cast(f32, x) / 32767
    let betaFactor  = cast(f32, y) / 32767
    let alpha       = (alphaFactor > 0 ? referenceAlpha : 2 * Math.ConstF32.Pi - referenceAlpha) * alphaFactor
    var result      = normal * Math.cos(alpha)
    if not y
    {
        return result + reference * Math.sin(alpha)
    }

    let beta = (betaFactor > 0 ? referenceBeta : 2 * Math.ConstF32.Pi - referenceBeta) * betaFactor
    result += reference * (Math.sin(alpha) * Math.cos(beta))
    result += ortho * (Math.sin(alpha) * Math.sin(beta))
    return result
}
