#global private

using Core, Core.Math

private func putU32(bytes: *Array!{u8}, value: u32)
{
    bytes.add(cast(u8, value & 0xFF))
    bytes.add(cast(u8, (value >> 8) & 0xFF))
    bytes.add(cast(u8, (value >> 16) & 0xFF))
    bytes.add(cast(u8, value >> 24))
}

private func putFloat(bytes: *Array!{u8}, value: f32) => putU32(bytes, cast #bit(u32, value))

private func putFacet(bytes: *Array!{u8}, a, b, c: Vector3, normal: Vector3)
{
    for vector in [normal, a, b, c]
    {
        putFloat(bytes, vector.x)
        putFloat(bytes, vector.y)
        putFloat(bytes, vector.z)
    }

    bytes.add(0)
    bytes.add(0)
}

// A binary STL, recognized by its size even when its header starts with `solid`, gives unshared
// triangles with the facet normals, or the winding normal when the file wrote none.
#test
{
    var bytes: Array!{u8}
    let header = "solid binary header"
    for index in 80
    {
        bytes.add(index < header.count ? header[index] : 0)
    }

    putU32(ref bytes, 2)
    putFacet(ref bytes, {0, 0, 0}, {1, 0, 0}, {0, 1, 0}, {0, 0, 1})
    putFacet(ref bytes, {0, 0, 0}, {0, 1, 0}, {0, 0, 1}, {0, 0, 0})

    Swag.require(Scene.canLoad("part.STL"))
    let scene = expect Scene.decode(bytes.toSlice(), "part.stl")
    Swag.require(scene.triangleCount() == 2)
    let primitive = scene.meshes[0].primitives[0]
    Swag.require(primitive.positions.count == 6 and primitive.indices.count == 6)
    Swag.require(primitive.normals[0].z == 1)
    Swag.require(primitive.normals[3].x == 1 and primitive.normals[3].y == 0)

    // Whatever the extension, a binary STL is not claimed by content; a cut file is refused.
    var cut: Array!{u8}
    cut.add(bytes.toSlice()[0 until bytes.count - 10])
    var error: Swag.Error
    discard catch Scene.decode(cut.toSlice(), "part.stl") into error
    Swag.require(error.value() != null)
}

#test
{
    let text  = "solid part\n  facet normal 0 0 1\n    outer loop\n      vertex 0 0 0\n      vertex 2 0 0\n      vertex 0 2 0\n    endloop\n  endfacet\nendsolid part\n"
    let scene = expect Scene.decode(text, "part.stl")
    Swag.require(scene.triangleCount() == 1)
    let primitive = scene.meshes[0].primitives[0]
    Swag.require(primitive.positions[1].x == 2 and primitive.normals[2].z == 1)

    var error: Swag.Error
    discard catch Scene.decode("solid empty\nendsolid empty\n", "part.stl") into error
    Swag.require(error.value() != null)
    discard catch Scene.decode("solid bad\nfacet normal 0 0 1\nvertex 0 0 x\n", "part.stl") into error
    Swag.require(error.value() != null)
}

// ASCII PLY keeps shared vertices, reads normals and colors, and fans polygons into triangles.
#test
{
    let text = "ply\nformat ascii 1.0\ncomment square\nelement vertex 4\nproperty float x\nproperty float y\nproperty float z\nproperty float nx\nproperty float ny\nproperty float nz\nproperty uchar red\nproperty uchar green\nproperty uchar blue\nelement face 1\nproperty list uchar int vertex_indices\nend_header\n0 0 0 0 0 1 255 0 0\n1 0 0 0 0 1 0 255 0\n1 1 0 0 0 1 0 0 255\n0 1 0 0 0 1 255 255 255\n4 0 1 2 3\n"
    Swag.require(Scene.canLoad("scan.ply"))
    let scene = expect Scene.decode(text, "renamed.dat")
    Swag.require(scene.triangleCount() == 2)
    let primitive = scene.meshes[0].primitives[0]
    Swag.require(primitive.positions.count == 4 and primitive.normals.count == 4 and primitive.colors.count == 4)
    Swag.require(primitive.colors[0].x == 1 and primitive.colors[0].y == 0)
    Swag.require(primitive.indices[3] == 0 and primitive.indices[4] == 2 and primitive.indices[5] == 3)

    // A face that names a missing vertex, and a cloud without faces, fail.
    let broken = "ply\nformat ascii 1.0\nelement vertex 1\nproperty float x\nproperty float y\nproperty float z\nelement face 1\nproperty list uchar int vertex_index\nend_header\n0 0 0\n3 0 1 2\n"
    var error: Swag.Error
    discard catch Scene.decode(broken, "scan.ply") into error
    Swag.require(error.value() != null)

    // A cloud without faces is drawn as a small tetrahedron on each point, with the point's color.
    let cloud  = "ply\nformat ascii 1.0\nelement vertex 2\nproperty float x\nproperty float y\nproperty float z\nproperty uchar red\nproperty uchar green\nproperty uchar blue\nend_header\n0 0 0 255 0 0\n10 0 0 0 255 0\n"
    let marked = expect Scene.decode(cloud, "scan.ply")
    let points = marked.meshes[0].primitives[0]
    Swag.require(marked.triangleCount() == 8 and points.positions.count == 8 and points.colors.count == 8)
    Swag.require(points.colors[0].x == 1 and points.colors[7].y == 1)
    Swag.require(Math.abs(points.positions[0].x) < 1 and Math.abs(points.positions[4].x - 10) < 1)
    discard catch Scene.decode("ply\nformat ascii 1.0\nelement vertex 0\nproperty float x\nproperty float y\nproperty float z\nend_header\n", "scan.ply") into error
    Swag.require(error.value() != null)
}

// Binary PLY reads both byte orders and skips elements it does not use.
#test
{
    for big in [false, true]
    {
        var bytes: Array!{u8}
        let head = big ? "ply\nformat binary_big_endian 1.0\n" : "ply\nformat binary_little_endian 1.0\n"
        let rest = "element vertex 3\nproperty float x\nproperty float y\nproperty float z\nelement extra 1\nproperty double weight\nelement face 1\nproperty list uchar uint vertex_indices\nend_header\n"
        bytes.add(cast(string, head))
        bytes.add(cast(string, rest))
        let write32 = func(bytes: *Array!{u8}, value: u32, big: bool)
        {
            if big
            {
                bytes.add(cast(u8, value >> 24))
                bytes.add(cast(u8, (value >> 16) & 0xFF))
                bytes.add(cast(u8, (value >> 8) & 0xFF))
                bytes.add(cast(u8, value & 0xFF))
            }
            else
            {
                putU32(bytes, value)
            }
        }

        for value in [0_f32, 0, 0, 1, 0, 0, 0, 1, 0]
        {
            write32(ref bytes, cast #bit(u32, value), big)
        }

        for 8
        {
            bytes.add(0)
        }

        bytes.add(3)
        for value in [0_u32, 1, 2]
        {
            write32(ref bytes, value, big)
        }

        let scene = expect Scene.decode(bytes.toSlice(), "mesh.ply")
        Swag.require(scene.triangleCount() == 1)
        Swag.require(scene.meshes[0].primitives[0].positions[2].y == 1)
    }
}
