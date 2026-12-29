#global private

using Core, Core.Math

const Xyz = "property float x\nproperty float y\nproperty float z\n"

func decodeText(body: string, options: ImportOptions = {})->Scene fail
    => try Scene.decode(Format.toString("ply\nformat ascii 1.0\n%", body), "scan.ply", options: options)

func join(parts: string...)->String
{
    var result: #returntype
    for part in parts
    {
        result += part
    }

    return result
}

// Requires an error of type `T` whose message holds `reason`.
func requireFailure!{T}(body, reason: string, options: ImportOptions = {}, location = #callerlocation)
{
    var error: Swag.Error
    discard catch decodeText(body, options) into error
    Swag.require(error.value() is T, body, location)
    let message = Errors.message(error.value())
    Swag.require(Utf8.contains(message, reason), message, location)
}

func requireNear(a, b: f32, location = #callerlocation)
    => Swag.require(Math.abs(a - b) < 0.0001, "the values differ", location)

// Writes scalars of a binary body in either byte order.
struct Writer
{
    bytes: Array!{u8}
    big:   bool
}

impl Writer
{
    mtd put!{T}(value: T)
    {
        let bits = .big ? Math.nativeToBigEndian(value) : Math.nativeToLittleEndian(value)
        .bytes.add(Swag.makeSlice(cast(*const u8, ref bits), #sizeof(T)))
    }

    mtd header(rest: string)
    {
        .bytes.clear()
        .bytes.add(cast(string, .big ? "ply\nformat binary_big_endian 1.0\n" : "ply\nformat binary_little_endian 1.0\n"))
        .bytes.add(rest)
    }

    mtd putFloats(values: [..] const f32)
    {
        for value in values
        {
            .put(cast #bit(u32, value))
        }
    }

    mtd const decode()->Scene fail => try Scene.decode(.bytes.toSlice(), "scan.ply")
}

func isInvalid(bytes: [..] const u8)->bool
{
    var error: Swag.Error
    discard catch Scene.decode(bytes, "scan.ply") into error
    return error.value() is Errors.InvalidFormatError
}

// Every scalar type is read in both byte orders, faces can come before the vertices they name, and
// unused scalars and lists are skipped.
#test
{
    for big in [false, true]
    {
        var writer = Writer{big: big}
        writer.header("element face 2\nproperty short id\nproperty list ushort short vertex_index\nproperty list int double weights\nproperty float quality\nelement vertex 4\nproperty uchar tag\nproperty double x\nproperty int y\nproperty list uchar short near\nproperty short z\nelement edge 1\nproperty int vertex1\nproperty int vertex2\nend_header\n")
        for face in 2
        {
            writer.put(7_u16)
            writer.put(3_u16)
            writer.put(0_u16)
            writer.put(cast(u16, face + 1))
            writer.put(cast(u16, face + 2))

            writer.put(1_u32)
            writer.put(cast #bit(u64, 0.5_f64))
            writer.putFloats([Swag.F32.Inf])
        }

        for corner in [(0_f64, 0_s32), (1_f64, 0_s32), (1_f64, -70000_s32), (0_f64, -70000_s32)]
        {
            writer.put(9_u8)
            writer.put(cast #bit(u64, corner.item0))
            writer.put(cast #bit(u32, corner.item1))
            writer.put(1_u8)
            writer.put(500_u16)
            writer.put(cast #bit(u16, -2_s16))
        }

        writer.put(0_u32)
        writer.put(1_u32)
        let scene     = expect writer.decode()
        let primitive = ref scene.meshes[0].primitives[0]
        Swag.require(primitive.indices.toSlice() == [0_u32, 1, 2, 0, 2, 3])
        Swag.require(primitive.positions[2] == Vector3{1, -70000, -2})
        Swag.require(primitive.normals.isEmpty() and primitive.material == NoMaterial)

        // A cut body and an index outside the file fail.
        writer.bytes.resize(writer.bytes.count - 1)
        Swag.require(isInvalid(writer.bytes.toSlice()))
    }
}

// Lines end with LF, CRLF or CR alone, and a binary body starts right after the one of
// `end_header`, even with a byte that looks like a line feed.
#test
{
    for ending in ["\n", "\r\n", "\r"]
    {
        var header = String.from("ply  \nformat binary_little_endian 1.0\nobj_info num_cols 512\ncomment # made by hand\nelement  vertex\t3 \nproperty uchar x\nproperty uchar y\nproperty uchar z\nelement face 1\nproperty list uchar uchar vertex_indices\nend_header\n")
        header.replace("\n", ending)
        var bytes: Array!{u8}
        bytes.add(header.toSlice())
        let body: [13] u8 = [10, 0, 0, 11, 0, 0, 10, 1, 0, 3, 0, 1, 2]
        bytes.add(body)

        // The content selects the importer whatever the name.
        let scene = expect Scene.decode(bytes.toSlice(), "renamed.dat")
        Swag.require(scene.triangleCount() == 1 and scene.meshes[0].primitives[0].positions[0].x == 10)
    }

    let shouted = expect Scene.decode("PLY\r\nformat ascii 1.0\r\nelement vertex 1\r\nproperty float x\r\nproperty float y\r\nproperty float z\r\nend_header\r\n1 2 3", "a.dat")
    Swag.require(shouted.triangleCount() == 4)
}

#test
{
    let vertices = "element vertex 3\nproperty float x\nproperty float y\nproperty float z\n"
    requireFailure!{Errors.InvalidFormatError}("element vertex 1\nproperty list uchar float x\nproperty float y\nproperty float z\nend_header\n1 0 0 0\n", "need x, y and z")
    requireFailure!{Errors.InvalidFormatError}(join(vertices, vertices, "end_header\n"), "twice")
    requireFailure!{Errors.InvalidFormatError}("property float x\nend_header\n", "before any element")
    requireFailure!{Errors.InvalidFormatError}("element vertex\nend_header\n", "without a name and a count")
    requireFailure!{Errors.InvalidFormatError}("element vertex -1\nend_header\n", "needs a count, found \"-1\"")
    requireFailure!{Errors.InvalidFormatError}("element vertex 1\nproperty quad x\nend_header\n", "scalar type, found \"quad\"")
    requireFailure!{Errors.InvalidFormatError}("element vertex 1\nproperty float\nend_header\n", "without a name")
    requireFailure!{Errors.InvalidFormatError}("element face 1\nproperty list float int vertex_indices\nend_header\n", "integer count type, found \"float\"")
    requireFailure!{Errors.InvalidFormatError}(vertices, "before end_header")
    requireFailure!{Errors.InvalidFormatError}("element face 0\nproperty list uchar int vertex_indices\nend_header\n", "no vertices")
    requireFailure!{Errors.UnsupportedFormatError}("format ascii 2.0\nend_header\n", "version \"2.0\"")
    requireFailure!{Errors.UnsupportedFormatError}("format text 1.0\nend_header\n", "format \"text\"")
    Swag.require(isInvalid("ply\nelement vertex 0\nend_header\n"))

    var elements: String
    var properties = String.from("element vertex 1\n")
    var comments: String
    for index in 300
    {
        elements   += Format.toString("element extra% 1\n", index)
        properties += Format.toString("property float p%\n", index)
    }

    for _ in 1100
    {
        comments += "comment TextureFile a.png\n"
    }

    requireFailure!{Errors.OverflowError}(elements, "64 elements")
    requireFailure!{Errors.OverflowError}(properties, "256 properties")
    requireFailure!{Errors.OverflowError}(comments, "1024 texture files")

    var line: Array!{u8}
    line.resize(1100 * 1024)
    line.fill(' ')
    requireFailure!{Errors.OverflowError}(cast(string, line.toSlice()), "1048576 bytes")
}

// Counts and indices of a hostile file fail before they size anything.
#test
{
    let one  = Format.toString("element vertex 3\n%element face 1\nproperty list int float vertex_indices\nend_header\n0 0 0\n1 0 0\n0 1 0\n", Xyz)
    let rows = [
        ("-1", "negative count"),
        ("1.5", "needs integers"),
        ("4000000000", "body ends"),
        ("3 0 1 -1", "found index -1"),
        ("3 0 1 1.5", "needs integers"),
        ("3 0 1 3", "found index 3"),
        ("3 0 1 nan", "needs integers"),
        ("3 0 1 x", "found \"x\""),
        ("3 0 1", "body ends")]
    for row in rows
    {
        requireFailure!{Errors.InvalidFormatError}(join(one, row.item0), row.item1)
    }

    // An element without properties takes no byte, whatever its count.
    let free = expect decodeText(Format.toString("element ghost 18446744073709551615\nelement vertex 1\n%end_header\n0 0 0\n", Xyz))
    Swag.require(free.triangleCount() == 4)
    requireFailure!{Errors.InvalidFormatError}(Format.toString("element ghost 18446744073709551615\nproperty double a\nproperty double b\nelement vertex 1\n%end_header\n0 0 0\n", Xyz), "body ends")
    requireFailure!{Errors.InvalidFormatError}(Format.toString("element vertex 60000000\n%end_header\n0 0 0\n", Xyz), "body ends")
    requireFailure!{Errors.InvalidFormatError}(Format.toString("element vertex 1\n%end_header\n0 nan 0\n", Xyz), "no vertex with a finite position")
    requireFailure!{Errors.InvalidFormatError}(Format.toString("element vertex 1\n%end_header\n0 1e300 0\n", Xyz), "no vertex with a finite position")

    let quad = Format.toString("element vertex 4\n%element face 1\nproperty list uchar int vertex_indices\nend_header\n0 0 0\n1 0 0\n1 1 0\n0 1 0\n4 0 1 2 3\n", Xyz)
    Swag.require((expect decodeText(quad, {maxVertices: 4, maxIndices: 6})).triangleCount() == 2)
    requireFailure!{Errors.OverflowError}(quad, "3 vertices", {maxVertices: 3})
    requireFailure!{Errors.OverflowError}(quad, "5 triangle indices", {maxIndices: 5})
    requireFailure!{Errors.OverflowError}(quad, "0 nodes", {maxNodes: 0})
    requireFailure!{Errors.OverflowError}(quad, "64 bytes", {maxInputBytes: 64})

    for big in [false, true]
    {
        var writer = Writer{big: big}
        for hostile in [Swag.F32.Inf, Swag.F32.NaN]
        {
            writer.header("element vertex 1\nproperty float x\nproperty float y\nproperty float z\nend_header\n")
            writer.putFloats([0, hostile, 0])
            Swag.require(isInvalid(writer.bytes.toSlice()))
        }

        // The size of the list would wrap around.
        writer.header("element vertex 1\nproperty float x\nproperty float y\nproperty float z\nproperty list uint double near\nend_header\n")
        writer.putFloats([0, 0, 0])
        writer.put(Swag.U32.Max)
        Swag.require(isInvalid(writer.bytes.toSlice()))
    }
}

// Points without a finite position are left out of a cloud with their color, whose alpha does not
// count either.
#test
{
    let head  = Format.toString("%property uchar red\nproperty uchar green\nproperty uchar blue\nproperty uchar alpha\nend_header\n", Xyz)
    let rows  = "nan nan nan 0 0 0 0\n0 0 0 255 0 0 255\n0 -nan 0 0 0 0 0\n0 0 nan(ind) 0 0 0 0\n-1.#IND 0 0 0 0 0 0\n10 0 0 0 255 0 255\ninf 0 0 0 0 0 0\n"
    let scene = expect decodeText(join("element vertex 7\n", head, rows))
    let cloud = ref scene.meshes[0].marks[0]
    Swag.require(cloud.kind == .Points and cloud.count() == 2 and cloud.colors.count == 2)
    Swag.require(cloud.colors[0] == Vector4{1, 0, 0, 1} and cloud.colors[1] == Vector4{0, 1, 0, 1})
    Swag.require(scene.materials[cloud.material].alphaMode == .Opaque)
    let bounds = cloud.bounds()
    Swag.require(bounds.min.x > -1 and bounds.max.x > 9 and bounds.max.x < 11)
}

// Faces and strip triangles that use such a vertex are dropped, whether they come before or after
// the vertices, and the attributes left keep their vertex.
#test
{
    const Vertices = "element vertex 6\nproperty float x\nproperty float y\nproperty float z\nproperty float nx\nproperty float ny\nproperty float nz\nproperty float s\nproperty float t\n"
    const Faces    = "element face 3\nproperty list uchar uchar vertex_indices\nproperty uchar red\nproperty uchar green\nproperty uchar blue\nelement tristrips 1\nproperty list uchar uchar vertex_indices\n"

    // The quad uses vertex 0, and the first two triangles of the strip use vertex 3.
    const FaceBytes: [28] u8 = [3, 1, 2, 4, 255, 0, 0, 4, 0, 1, 2, 4, 9, 9, 9, 3, 4, 2, 5, 0, 0, 255, 5, 1, 3, 2, 4, 5]
    let positions: [6] Vector3 = [{Swag.F32.NaN, 0, 0}, {1, 0, 0}, {2, 0, 0}, {0, 0, Swag.F32.Inf}, {2, 1, 0}, {3, 5, 0}]
    for mode in 4
    {
        let facesFirst = mode >= 2
        var writer     = Writer{big: mode % 2 == 1}
        writer.header(facesFirst ? join(Faces, Vertices, "end_header\n") : join(Vertices, Faces, "end_header\n"))
        if facesFirst
        {
            writer.bytes.add(FaceBytes)
        }

        for position in positions
        {
            writer.putFloats([position.x, position.y, position.z, 0, 0, 1, position.x, 0])
        }

        if not facesFirst
        {
            writer.bytes.add(FaceBytes)
        }

        let scene = expect writer.decode()
        let part  = ref scene.meshes[0].primitives[0]
        let count = part.positions.count
        Swag.require(scene.triangleCount() == 3)
        Swag.require(part.normals.count == count and
                     part.colors.count == count and
                     part.texCoords().count == count)
        for position, index in part.positions
        {
            Swag.require(part.texCoords()[index].x == position.x and part.normals[index] == Vector3{0, 0, 1})
        }

        for expected, index in [1_f32, 2, 2, 2, 2, 3]
        {
            let vertex = part.indices[index]
            Swag.require(part.positions[vertex].x == expected)
            Swag.require(part.colors[vertex] == (index < 3 ? Vector4{1, 0, 0, 1} : Vector4{0, 0, 1, 1}))
        }

        let bounds = part.bounds()
        Swag.require(bounds.min == Vector3{1, 0, 0} and bounds.max == Vector3{3, 5, 0})
    }
}

// Strips alternate their winding, start again at -1, and drop triangles without area.
#test
{
    for big in [false, true]
    {
        var writer = Writer{big: big}
        writer.header("element vertex 5\nproperty float x\nproperty float y\nproperty float z\nelement tristrips 1\nproperty list int int vertex_indices\nend_header\n")
        writer.putFloats([0, 0, 0, 1, 0, 0, 0, 1, 0, 1, 1, 0, 0, 2, 0])
        let strip = [0_s32, 1, 2, 3, -1, 1, 3, 2, -1, 0, 1, 1, 2]
        writer.put(cast(u32, strip.count))
        for index in strip
        {
            writer.put(cast #bit(u32, index))
        }

        let scene = expect writer.decode()
        Swag.require(scene.meshes[0].primitives[0].indices.toSlice() == [0_u32, 1, 2, 2, 1, 3, 1, 3, 2])
    }

    requireFailure!{Errors.InvalidFormatError}(Format.toString("element vertex 3\n%element tristrips 1\nproperty list int int vertex_indices\nend_header\n0 0 0 1 0 0 0 1 0\n4 0 1 2 -2\n", Xyz), "found index -2")
}

// Faces without area are dropped, and a file left without any is a point cloud.
#test
{
    let head  = Format.toString("element vertex 4\n%element face 4\nproperty list uchar int vertex_indices\nend_header\n0 0 0\n1 0 0\n2 0 0\n0 1 0\n", Xyz)
    let scene = expect decodeText(Format.toString("%3 0 1 2\n3 0 1 1\n2 0 1\n3 0 1 3\n", head))
    Swag.require(scene.meshes[0].primitives[0].indices.toSlice() == [0_u32, 1, 3])

    let cloud = expect decodeText(Format.toString("%3 0 1 2\n3 0 1 1\n0\n4 0 1 2 0\n", head))
    Swag.require(cloud.triangleCount() == 16 and cloud.meshes[0].marks.isEmpty())
}

// Colors are scaled by their type, under each name writers give them.
#test
{
    const Names: [3] string = ["red green blue alpha", "r g b a", "diffuse_red diffuse_green diffuse_blue diffuse_alpha"]
    const Types: [6] string = ["uchar 255 0 51 102", "ushort 65535 0 13107 26214", "float 1 0 0.2 0.4", "double 1 0 0.2 0.4", "int 255 0 51 102", "char -1 0 51 102"]
    for names in Names
    {
        for row in Types
        {
            let name = Tokenize.split(names, ' '_u8)
            let part = Tokenize.split(row, ' '_u8)
            var body = String.from("element vertex 1\n")
            body += Xyz
            for channel in name
            {
                body += Format.toString("property % %\n", part[0], channel)
            }

            body += Format.toString("end_header\n0 0 0 % % % %\n", part[1], part[2], part[3], part[4])
            let scene = expect decodeText(body)
            let color = scene.meshes[0].marks[0].colors[0]
            requireNear(color.x, 1)
            requireNear(color.y, 0)
            requireNear(color.z, 0.0331048)
            requireNear(color.w, 0.4)
            let material = ref scene.materials[scene.meshes[0].marks[0].material]
            Swag.require(material.alphaMode == .Blend and material.metallic == 0)
        }
    }

    // A file whose alpha is zero everywhere has no transparency.
    let opaque = expect decodeText(Format.toString("element vertex 1\n%property uchar red\nproperty uchar green\nproperty uchar blue\nproperty uchar alpha\nend_header\n0 0 0 1 2 3 0\n", Xyz))
    Swag.require(opaque.meshes[0].marks[0].colors[0].w == 1 and opaque.meshes[0].marks[0].material == 0)
    Swag.require(opaque.materials[0].alphaMode == .Opaque and opaque.materials[0].metallic == 0)
}

// A Gaussian splat shows its centres with the color of its zeroth harmonic.
#test
{
    let scene = expect decodeText(Format.toString("element vertex 2\n%property float nx\nproperty float ny\nproperty float nz\nproperty float f_dc_0\nproperty float f_dc_1\nproperty float f_dc_2\nproperty float f_rest_0\nproperty float opacity\nend_header\n0 0 0 0 0 0 0 9 -9 1 5\n1 0 0 0 0 0 0 0 0 1 5\n", Xyz))
    let cloud = ref scene.meshes[0].marks[0]
    Swag.require(cloud.count() == 2 and cloud.colors.count == 2)
    Swag.require(cloud.colors[0].y == 1 and cloud.colors[0].z == 0)
    requireNear(cloud.colors[0].x, 0.2140411)
}

// Normals are normalized; one that is missing comes from the faces around it, and none stays when
// all are missing. Texture coordinates go from the bottom to the top.
#test
{
    let head  = Format.toString("element vertex 4\n%property float normal_x\nproperty float normal_y\nproperty float normal_z\nproperty float texture_u\nproperty float texture_v\nelement face 1\nproperty list uchar int vertex_indices\nend_header\n", Xyz)
    let scene = expect decodeText(Format.toString("%0 0 0 0 0 5 0 0\n1 0 0 0 0 0 1 0.25\n0 0 1 0 3 0 0 1\n9 9 9 0 0 0 0 nan\n3 0 1 2\n", head))
    let part  = ref scene.meshes[0].primitives[0]
    Swag.require(part.normals[0] == Vector3{0, 0, 1} and part.normals[1] == Vector3{0, -1, 0})
    Swag.require(part.normals[2] == Vector3{0, 1, 0} and part.normals[3] == Vector3{0, 0, 1})
    Swag.require(part.texCoords()[1] == Vector2{1, 0.75} and part.texCoords()[3] == Vector2{})

    let flat = expect decodeText(Format.toString("%0 0 0 0 0 0 0 0\n1 0 0 0 0 0 1 0\n0 0 1 0 0 0 0 1\n9 9 9 0 0 0 0 0\n3 0 1 2\n", head))
    Swag.require(flat.meshes[0].primitives[0].normals.isEmpty())
}

const Square = """

    element vertex 4
    property float x
    property float y
    property float z
    element face 2
    property list uchar int vertex_indices


    """

const SquareCorners = "end_header\n0 0 0\n1 0 0\n1 1 0\n0 1 0\n"

// Faces of different colors split the vertices they share, and faces of one color share them.
#test
{
    let head  = Format.toString("%property uchar red\nproperty uchar green\nproperty uchar blue\n%", Square, SquareCorners)
    let split = expect decodeText(Format.toString("%3 0 1 2 255 0 0\n3 0 2 3 0 0 255\n", head))
    let part  = ref split.meshes[0].primitives[0]
    Swag.require(part.positions.count == 6 and part.colors.count == 6)
    for index in 6
    {
        let color = part.colors[part.indices[index]]
        Swag.require(color == (index < 3 ? Vector4{1, 0, 0, 1} : Vector4{0, 0, 1, 1}))
    }

    Swag.require(part.positions[part.indices[4]] == Vector3{1, 1, 0})
    let shared = expect decodeText(Format.toString("%3 0 1 2 255 0 0\n3 0 2 3 255 0 0\n", head))
    Swag.require(shared.meshes[0].primitives[0].positions.count == 4)

    requireError(try decodeText(Format.toString("%3 0 1 2 255 0 0\n3 0 2 3 0 0 255\n", head), {maxVertices: 5}), Errors.OverflowError)
}

// Coordinates given per corner split only the corners that differ. A list of another length gives
// none, and polygons keep theirs once cut.
#test
{
    let head  = Format.toString("%property list uchar float texcoord\n%", Square, SquareCorners)
    let scene = expect decodeText(Format.toString("%3 0 1 2 6 0 0 1 0 1 1\n3 0 2 3 6 0 0 0.5 1 0 1\n", head))
    let part  = ref scene.meshes[0].primitives[0]
    Swag.require(part.positions.count == 5 and part.texCoords().count == 5)
    Swag.require(part.texCoords()[part.indices[2]] == Vector2{1, 0} and part.texCoords()[part.indices[4]] == Vector2{0.5, 0})

    let mixed = expect decodeText(Format.toString("%4 0 1 2 3 8 0 0 1 0 1 1 0 1\n3 0 1 2 1 0\n", head))
    let whole = ref mixed.meshes[0].primitives[0]
    Swag.require(mixed.triangleCount() == 3)
    for index in 6
    {
        let position = whole.positions[whole.indices[index]]
        Swag.require(whole.texCoords()[whole.indices[index]] == Vector2{position.x, 1 - position.y})
    }
}

// `TextureFile` comments name the images, which `texnumber` selects per face.
#test
{
    let folder = makeTestPath("ply")
    expect Directory.create(Path.combine(folder, "maps"), recurse: true)
    defer discard catch Directory.delete(folder, recurse: true)
    let red  = Pixel.Image.create(1, 1, .RGBA8, [255_u8, 0_u8, 0_u8, 255_u8])
    let blue = Pixel.Image.create(1, 1, .RGBA8, [0_u8, 0_u8, 255_u8, 255_u8])
    expect red.save(Path.combine(folder, "red #1.png"))
    expect blue.save(Path.combine(folder, "maps", "blue.png"))
    discard expect File.writeAllText(Path.combine(folder, "broken.png"), "not an image")

    let numbered = Format.toString("%property list uchar float texcoord\nproperty int texnumber\n%", Square, SquareCorners)
    let faces    = "3 0 1 2 6 0 0 1 0 1 1 1\n3 0 2 3 6 0 0 1 1 0 1 0\n"
    let text     = join("ply\nformat ascii 1.0\ncomment TextureFile red #1.png\ncomment TextureFile maps\\blue.png\n", numbered, faces)
    let scene    = expect Scene.decode(text, "scan.ply", folder)
    let parts    = ref scene.meshes[0].primitives
    Swag.require(parts.count == 2 and scene.images.count == 2 and scene.triangleCount() == 2)
    for ref part, index in deref parts
    {
        let texture = scene.materials[part.material].texture(.BaseColor)
        let color   = scene.images[scene.imageOf(texture)].pixelColor(0, 0)
        Swag.require(color.r == (index == 0 ? 255 : 0) and color.b == (index == 0 ? 0 : 255))
        Swag.require(part.positions.count == 3 and part.texCoords().count == 3)
    }

    Swag.require(scene.meshes[0].primitives[0].positions[1] == Vector3{1, 1, 0})

    // Deferred files are recorded, and read by nobody.
    let deferred = expect Scene.decode(text, "scan.ply", folder, {deferImageFiles: true})
    Swag.require(deferred.imageFiles.count == 2 and not deferred.images[1].isValid())
    Swag.require(Path.equals(deferred.imageFiles[1].path, Path.combine(folder, "maps", "blue.png")))

    // Without a directory, or bytes left to read, the geometry still loads.
    Swag.require((expect Scene.decode(text, "scan.ply")).materials.isEmpty())
    Swag.require((expect Scene.decode(text, "scan.ply", folder, {maxInputBytes: text.count})).images.isEmpty())
    for name in ["broken.png", "missing.png", "../red #1.png", "/red.png", ""]
    {
        let damaged = join("ply\nformat ascii 1.0\ncomment TextureFile ", name, "\n", numbered, faces)
        let plain   = expect Scene.decode(damaged, "scan.ply", folder)
        Swag.require(plain.images.isEmpty() and plain.materials.isEmpty() and plain.triangleCount() == 2)
    }

    // One file covers every face without a number, and replaces the colors of the vertices.
    let simple = "ply\nformat ascii 1.0\ncomment TextureFile red #1.png\nelement vertex 3\nproperty float x\nproperty float y\nproperty float z\nproperty uchar red\nproperty uchar green\nproperty uchar blue\nproperty float s\nproperty float t\nelement face 1\nproperty list uchar int vertex_indices\nend_header\n0 0 0 9 9 9 0 0\n1 0 0 9 9 9 1 0\n0 1 0 9 9 9 0 1\n3 0 1 2\n"
    let single = expect Scene.decode(simple, "scan.ply", folder)
    let part   = ref single.meshes[0].primitives[0]
    Swag.require(part.material == 0 and
                 part.colors.isEmpty() and
                 single.materials.count == 1 and
                 single.materials[0].metallic == 0 and
                 single.materials[0].texture(.BaseColor).isPresent())
}

// A name that differs from its file in case finds it, unless two files do.
#test
{
    let folder = makeTestPath("plycase")
    expect Directory.create(Path.combine(folder, "maps"), recurse: true)
    defer discard catch Directory.delete(folder, recurse: true)
    let red = Pixel.Image.create(1, 1, .RGBA8, [255_u8, 0_u8, 0_u8, 255_u8])
    expect red.save(Path.combine(folder, "maps", "scan.png"))
    let head = "ply\nformat ascii 1.0\ncomment TextureFile "
    let body = Format.toString("\n%property list uchar float texcoord\n%3 0 1 2 6 0 0 1 0 1 1\n3 0 2 3 6 0 0 1 1 0 1\n", Square, SquareCorners)
    let text = join(head, "Maps\\Scan.PNG", body)
    Swag.require((expect Scene.decode(text, "scan.ply", folder)).images.count == 1)

    #static if #os != Swag.TargetOs.Windows
    {
        expect red.save(Path.combine(folder, "maps", "SCAN.png"))
        Swag.require((expect Scene.decode(text, "scan.ply", folder)).images.isEmpty())
        Swag.require((expect Scene.decode(join(head, "maps/SCAN.png", body), "scan.ply", folder)).images.count == 1)
    }
}

// The samples of a range scan make a surface: cells of three samples give one triangle, and none
// joins two depths. The grid can come before the vertices.
#test
{
    const Vertices = "element vertex 11\nproperty float x\nproperty float y\nproperty float z\n"
    const Grid     = "element range_grid 12\nproperty list uchar int vertex_indices\n"
    const Points   = "0 0 0\n1 0 0\n2 0 0\n3 0 50\n0 1 0\n1 1 0\n2 1 0\n3 1 50\n0 2 0\n1 2 0\n3 2 50\n"

    // The third sample of the last row measured nothing.
    const Samples = "1 0\n1 1\n1 2\n1 3\n1 4\n1 5\n1 6\n1 7\n1 8\n1 9\n0\n1 10\n"
    const Size    = "obj_info is_mesh 0\nobj_info num_cols 4\nobj_info num_rows 3\n"
    for text in [join(Size, Vertices, Grid, "end_header\n", Points, Samples), join(Size, Grid, Vertices, "end_header\n", Samples, Points)]
    {
        let scene = expect decodeText(text.toString())
        let part  = ref scene.meshes[0].primitives[0]
        Swag.require(scene.triangleCount() == 7 and part.positions.count == 11)
        for triangle in 7
        {
            let a = part.positions[part.indices[triangle * 3]]
            let b = part.positions[part.indices[triangle * 3 + 1]]
            let c = part.positions[part.indices[triangle * 3 + 2]]
            Swag.require(a.z == b.z and b.z == c.z and (b - a).cross(c - a).z > 0)
        }
    }

    // A grid of an unknown or another size, or without a cell, leaves a cloud.
    for size in ["", "obj_info num_cols 4\n", "obj_info num_cols 0\nobj_info num_rows 0\n", "obj_info num_cols 5\nobj_info num_rows 3\n", "obj_info num_cols 12\nobj_info num_rows 1\n", "obj_info num_cols 4x\nobj_info num_rows 3\n"]
    {
        let cloud = expect decodeText(join(size, Vertices, Grid, "end_header\n", Points, Samples))
        Swag.require(cloud.triangleCount() == 44, size)
    }

    requireFailure!{Errors.InvalidFormatError}(join(Size, Vertices, Grid, "end_header\n", Points, "1 11\n1 1\n1 2\n1 3\n1 4\n1 5\n1 6\n1 7\n1 8\n1 9\n0\n1 10\n"), "found index 11")
}

// Faces select one of the materials of the file, wherever it stores them. Colors of their own
// replace the one of the material, and a number without a material gives none.
#test
{
    const Materials = "element material 2\nproperty uchar ambient_red\nproperty uchar diffuse_red\nproperty uchar diffuse_green\nproperty uchar diffuse_blue\nproperty float opacity\nproperty float specular_power\n"
    const Rows      = "9 255 0 0 1 0\n9 0 0 255 0.5 30\n"
    let faces    = Format.toString("%property int material_index\n", Square)
    let corners  = "0 0 0\n1 0 0\n1 1 0\n0 1 0\n"
    let selected = "3 0 1 2 1\n3 0 2 3 0\n"
    for text in [join(faces, Materials, "end_header\n", corners, selected, Rows), join(Materials, faces, "end_header\n", Rows, corners, selected)]
    {
        let scene = expect decodeText(text.toString())
        let parts = ref scene.meshes[0].primitives
        Swag.require(parts.count == 2 and scene.materials.count == 2)
        let red  = ref scene.materials[parts[0].material]
        let blue = ref scene.materials[parts[1].material]
        Swag.require(parts[0].positions[1] == Vector3{1, 1, 0} and parts[1].positions[1] == Vector3{1, 0, 0})
        Swag.require(red.baseColor == Vector4{1, 0, 0, 1} and red.alphaMode == .Opaque and red.metallic == 0)
        Swag.require(blue.baseColor == Vector4{0, 0, 1, 0.5} and blue.alphaMode == .Blend)
        requireNear(red.roughness, 1)
        requireNear(blue.roughness, 0.5)
    }

    let stray = expect decodeText(join(faces, Materials, "end_header\n", corners, "3 0 1 2 1\n3 0 2 3 -1\n", Rows))
    Swag.require(stray.meshes[0].primitives.count == 2 and stray.materials.count == 1)
    Swag.require(stray.meshes[0].primitives[1].material == NoMaterial)

    let painted = Format.toString("%property int material_index\nproperty uchar red\nproperty uchar green\nproperty uchar blue\n", Square)
    let scene   = expect decodeText(join(painted, Materials, "end_header\n", corners, "3 0 1 2 1 0 255 0\n3 0 2 3 1 0 255 0\n", Rows))
    let part    = ref scene.meshes[0].primitives[0]
    Swag.require(part.colors[0] == Vector4{0, 1, 0, 1} and scene.materials[part.material].baseColor == Vector4{1, 1, 1, 1})
    requireFailure!{Errors.OverflowError}("element material 5000\nproperty uchar red\nend_header\n", "4096 materials")
}

// An import run by a cancelled task stops, even in elements the scene does not use.
#test
{
    if not Swag.workerCount()
    {
        reportSkippedCase()
        return
    }

    var text = String.from("element vertex 1\nproperty float x\nproperty float y\nproperty float z\nelement extra 300000\nproperty list uchar uchar a\nend_header\n0 0 0\n")
    for _ in 300000
    {
        text += "0\n"
    }

    Swag.require((expect decodeText(text)).triangleCount() == 4)
    var started: Swag.AtomicFlag
    var task:    Swag.Task!{bool}
    task.submit(func|ref started, ref text|()->bool
    {
        discard started.raise()
        while not Swag.isCancelled()
        {
            Threading.Thread.sleep(1_ms)
        }

        var error: Swag.Error
        discard catch decodeText(text) into error
        return error.value() is ImportCancelledError
    })

    Threading.waitUntil("the cancellation worker starts", func|ref started|()->bool => started.isRaised())
    task.cancel()
    Swag.require(expect task.take())
}

// A text row can end before an unused last list, which a tool declared and never wrote.
#test
{
    const Listed = #stringof("element vertex 3\n", Xyz, "property list uchar uint vertex_indices\n")
    let missing = expect decodeText(join(Listed, "end_header\n0.5 0 0\n1.5 0 0 \r\n0 1.5 0"))
    Swag.require(missing.meshes[0].primitives[0].positions.count == 12)

    // Rows that do hold the list, and a list that is used, are read as before.
    const Faces = "element face 1\nproperty list uchar int vertex_indices\nend_header\n"
    let mixed = expect decodeText(join(Listed, Faces, "0 0 0 2 7 8\n1 0 0\n0 1 0 0\n3 0 1 2\n"))
    Swag.require(mixed.triangleCount() == 1 and mixed.meshes[0].primitives[0].positions[1].x == 1)
    requireFailure!{Errors.InvalidFormatError}(join("element vertex 3\n", Xyz, Faces, "0 0 0\n1 0 0\n0 1 0\n\n"), "ends before every value")
    requireFailure!{Errors.InvalidFormatError}("element vertex 99999999999\nproperty list uchar uint near\nend_header\n\n", "need x, y and z")
}
