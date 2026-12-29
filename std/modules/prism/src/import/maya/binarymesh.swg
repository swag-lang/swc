#global #[Swag.StrictSafety]
#global namespace Maya

using Core, Core.Math, Core.Errors

private const EndpointMask     = 0x7FFF_FFFF_u32
private const HardEdge         = 0x8000_0000_u32
private const FaceEdgeMask     = 0x1FFF_FFFF_u32
private const FaceEndMask      = 0x6000_0000_u32
private const ReversedFaceEdge = 0x8000_0000_u32

func readBinaryMesh(bytes: [..] const u8, shape: *Shape) fail
    where ends shape
    where ends shape.edges
    where ends shape.faces
    where ends shape.positions
{
    var cursor   = BinaryCursor{bytes: bytes}
    let vertices = try readCount(ref cursor, wordsPerItem: 3)
    for index in vertices
    {
        if index % 16384 == 0
        {
            try checkImportCancellation("Maya Binary")
        }

        let point = Vector3{try readFloat(ref cursor), try readFloat(ref cursor), try readFloat(ref cursor)}
        discard shape.positions.add(index, point)
    }

    let edges = try readCount(ref cursor, wordsPerItem: 2)
    for index in edges
    {
        if index % 16384 == 0
        {
            try checkImportCancellation("Maya Binary")
        }

        let first = try cursor.read!{u32}()
        let last  = try cursor.read!{u32}()
        let start = first & EndpointMask
        let end   = last & EndpointMask
        if start >= vertices or end >= vertices
        {
            fail invalidError("Maya Binary edge % references a vertex beyond the % mesh vertices", index, vertices)
        }

        discard shape.edges.add(index, {start, end, (first & HardEdge) == 0})
    }

    let corners = try readCount(ref cursor, wordsPerItem: 1)
    var face: Face
    for corner in corners
    {
        if corner % 16384 == 0
        {
            try checkImportCancellation("Maya Binary")
        }

        let entry = try cursor.read!{u32}()
        let index = entry & FaceEdgeMask
        if index >= edges
        {
            fail invalidError("Maya Binary polygon references edge %, but the mesh has % edges", index, edges)
        }

        let edge = cast(s32, index)
        face.edges.add((entry & ReversedFaceEdge) != 0 ? -1 - edge : edge)
        let end = entry & FaceEndMask
        if end == FaceEndMask
        {
            if face.edges.count < 3
            {
                fail InvalidFormatError{"Maya Binary polygon needs at least three edges"}
            }

            discard shape.faces.add(shape.faceCount, #move face)
            shape.faceCount += 1
            face = {}
        }
        else if end != 0
        {
            fail UnsupportedFormatError{"Maya Binary polygon holes are outside the supported mesh subset"}
        }
    }

    if not face.edges.isEmpty()
    {
        fail InvalidFormatError{"Maya Binary polygon is missing its last edge marker"}
    }

    if cursor.remaining() != 0
    {
        try readTextureCoordinates(ref cursor, shape, corners)
    }
}

private func readTextureCoordinates(cursor: *BinaryCursor, shape: *Shape, corners: u32) fail
{
    // Files with authored normals place their counted vectors and a following index table before UVs.
    let normals = try readCount(cursor, wordsPerItem: 3)
    if normals != 0
    {
        // The table that follows them is not decoded: locked normals are only named.
        for index in normals
        {
            if index % 16384 == 0
            {
                try checkImportCancellation("Maya Binary")
            }

            var locked = true
            for _ in 3
            {
                locked = Math.abs(cast #bit(f32, try cursor.read!{u32}())) < 1e19 and locked
            }

            shape.lockedBinary = shape.lockedBinary or locked
        }

        let normalIndices = try readCount(cursor, wordsPerItem: 1)
        try cursor.skip(cast(u64, normalIndices) * 4)
    }

    let sets   = try cursor.read!{u32}()
    let suffix = try cursor.read!{u32}()
    if suffix != 0
    {
        fail UnsupportedFormatError{"Maya Binary mesh uses an unrecognized texture coordinate layout"}
    }

    for set in sets
    {
        try checkImportCancellation("Maya Binary")
        discard try cursor.cString()
        let coordinates = try readCount(cursor, wordsPerItem: 2)
        let points      = shape.uvPoints(set)
        for index in coordinates
        {
            if index % 16384 == 0
            {
                try checkImportCancellation("Maya Binary")
            }

            let u = try readFloat(cursor)
            let v = try readFloat(cursor)
            discard points.add(index, {u, 1 - v})
        }

        let indices = try readCount(cursor, wordsPerItem: 1)
        if indices == 0
        {
            continue
        }

        if indices != corners
        {
            fail invalidError("Maya Binary mesh has % corners but provides % UV indices", corners, indices)
        }

        for index in shape.faceCount
        {
            if index % 4096 == 0
            {
                try checkImportCancellation("Maya Binary")
            }

            let face = ref shape.faces[index]
            var ids: Array!{u32}
            for _ in face.edges.count
            {
                let uv = try cursor.read!{u32}()

                // The encoded missing-coordinate index can be equal to the coordinate count.
                ids.add(uv < coordinates ? uv : Missing)
            }

            if set == 0
            {
                face.uv = #move ids
            }
            else
            {
                face.more.add({set, #move ids})
            }
        }
    }
}

private func readCount(cursor: *BinaryCursor, wordsPerItem: u32)->u32 fail
{
    let words = try cursor.read!{u32}()
    if words % wordsPerItem != 0 or words > cursor.remaining() / 4
    {
        fail InvalidFormatError{"Maya Binary mesh array does not fit its declared data"}
    }

    return words / wordsPerItem
}

private func readFloat(cursor: *BinaryCursor)->f32 fail
{
    let value = cast #bit(f32, try cursor.read!{u32}())
    if not Math.isFinite(value)
    {
        fail InvalidFormatError{"Maya Binary mesh needs finite coordinates"}
    }

    return value
}
