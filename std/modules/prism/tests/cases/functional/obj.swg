#global private

using Core, Core.Math

func load(text: string, options: ImportOptions = {})->Scene => expect Scene.decode(text, "model.obj", null, options)

func failureOf(text: string, options: ImportOptions = {})->Swag.Error
{
    var error: Swag.Error
    discard catch Scene.decode(text, "model.obj", null, options) into error
    return error
}

func isFailure!{T}(text: string, options: ImportOptions = {})->bool
{
    let error = failureOf(text, options)
    return error.value() is T
}

func near(a, b: Vector3)->bool => a.isEqualEpsilon(b, 1e-4)

// Returns the area of the triangles of a primitive, each counted along `normal`.
func areaAlong(primitive: Primitive, normal: Vector3)->f32
{
    var result = 0_f32
    for first in primitive.triangleCount()
    {
        let a = primitive.positions[primitive.indices[first * 3]]
        let b = primitive.positions[primitive.indices[first * 3 + 1]]
        let c = primitive.positions[primitive.indices[first * 3 + 2]]
        result += (b - a).cross(c - a).dot(normal) * 0.5
    }

    return result
}

const Triangle = "v 0 0 0\nv 1 0 0\nv 0 1 0\n"

// Concave and many-cornered faces are covered exactly, and faces without area are dropped.
#test
{
    const Outline = "v 0 0 0\nv 3 0 0\nv 3 1 0\nv 1 1 0\nv 1 3 0\nv 0 3 0\nv 2 0 0\nf 1 2 3 4 5 6\n"
    let scene     = load(#stringof(Outline, "f 1 2 7\nf 1 1 2\nf 1 2\nf 1\n"))
    let primitive = ref scene.meshes[0].primitives[0]
    Swag.require(scene.triangleCount() == 4 and primitive.positions.count == 6)
    Swag.require(Math.abs(areaAlong(deref primitive, {0, 0, 1}) - 5) < 1e-4)

    // A disk of more corners than one byte counts.
    var disk: String
    var face = String.from("f")
    for index in 600
    {
        let angle = cast(f32, index) * Math.ConstF32.TwoPi / 600
        disk += Format.toString("v % % 0\n", Math.cos(angle), Math.sin(angle))
        face += Format.toString(" %", index + 1)
    }

    disk += face
    let round = load(disk)
    Swag.require(round.triangleCount() == 598 and round.meshes[0].primitives[0].positions.count == 600)
    Swag.require(isFailure!{Errors.InvalidFormatError}(#stringof(Triangle, "f 1 1 1\n")))
}

// Objects become meshes and nodes, and a name read twice goes on with its mesh. Materials share one
// primitive per mesh however often they alternate.
#test
{
    const Quad = #stringof(Triangle, "v 1 1 0\n")
    let scene = load(#stringof(Quad, "g ignored\no Left part\nusemtl a\nf 1 2 3\nusemtl b\nf 2 4 3\nusemtl a\nf 1 2 4\no Right\ng inner\nf 1 2 3\no Left part\nf 1 4 3\no Empty\n"))
    Swag.require(scene.meshes.count == 2 and scene.nodes.count == 2 and scene.roots.count == 2)
    Swag.require(scene.nodes[0].name == "Left part" and scene.meshes[1].name == "Right")
    let left = ref scene.meshes[0]
    Swag.require(left.primitives.count == 2 and left.primitives[0].triangleCount() == 3)
    Swag.require(scene.materials[left.primitives[1].material].name == "b")
    Swag.require(scene.materials[scene.meshes[1].primitives[0].material].name == "a")

    // Groups name the meshes of a file without objects, unless there are too many.
    const Groups = #stringof(Quad, "g one\nf 1 2 3\ng two\nf 2 4 3\ng one\nf 1 2 4\n")
    let grouped = load(Groups)
    Swag.require(grouped.nodes.count == 2 and
                 grouped.meshes[0].name == "one" and
                 grouped.meshes[0].primitives[0].triangleCount() == 2)
    let merged = load(Groups, {maxNodes: 1})
    Swag.require(merged.nodes.count == 1 and
                 merged.meshes[0].primitives.count == 1 and
                 merged.triangleCount() == 3)
    Swag.require(isFailure!{Errors.OverflowError}(Groups, {maxNodes: 0}))

    // Faces before any `usemtl` keep the default material.
    Swag.require(load(#stringof(Triangle, "f 1 2 3\n")).meshes[0].primitives[0].material == NoMaterial)
}

// Two faces that meet at a right angle along the edge 1-2.
const Fold = "v 0 0 0\nv 1 0 0\nv 0 1 0\nv 0 0 1\n"

// Smoothing groups share a normal between their faces only.
#test
{
    let smooth = load(#stringof(Fold, "s 1\nf 1 2 3\nf 1 4 2\n"))
    let shared = ref smooth.meshes[0].primitives[0]
    let half   = Math.sqrt(0.5_f32)
    Swag.require(shared.positions.count == 4 and shared.normals.count == 4)
    Swag.require(near(shared.normals[0], {0, half, half}) and near(shared.normals[2], {0, 0, 1}))

    let split = load(#stringof(Fold, "s 1\nf 1 2 3\ns 2\nf 1 4 2\n"))
    let apart = ref split.meshes[0].primitives[0]
    Swag.require(apart.positions.count == 6)
    for index in 3
    {
        Swag.require(near(apart.normals[index], {0, 0, 1}) and near(apart.normals[index + 3], {0, 1, 0}))
    }

    // The angle of a face weighs its normal, not the number of triangles it is cut into.
    let weighted = load(#stringof(Fold, "v 1 1 0\ns 4\nf 1 2 5 3\nf 1 4 2\n"))
    Swag.require(near(weighted.meshes[0].primitives[0].normals[0], {0, half, half}))

    // Without any group the renderer shades flat; a flat face beside smooth ones gets its normal here.
    Swag.require(load(#stringof(Fold, "f 1 2 3\nf 1 4 2\n")).meshes[0].primitives[0].normals.isEmpty())
    Swag.require(load(#stringof(Fold, "s off\nf 1 2 3\n")).meshes[0].primitives[0].normals.isEmpty())
    let mixed = load(#stringof(Fold, "s 1\nf 1 2 3\ns off\nf 1 4 2\n"))
    Swag.require(near(mixed.meshes[0].primitives[0].normals[3], {0, 1, 0}))
}

// Source normals win, and corners without one, or with one of no length, take that of their face.
#test
{
    let scene  = load(#stringof(Fold, "vn 0 0 5\nvn 0 0 0\nvn nan nan nan\nf 1//1 2//1 3//1\nf 1//2 4//3 2\n"))
    let result = ref scene.meshes[0].primitives[0]
    Swag.require(result.normals.count == 6 and scene.meshes[0].primitives.count == 1)
    Swag.require(result.normals[0] == Vector3{0, 0, 1} and near(result.normals[4], {0, 1, 0}))
}

// Corners with the same position, coordinates and normal are one vertex.
#test
{
    const Source = #stringof(Triangle, "v 1 1 0\nvt 0 0\nvt 1 0\nvt 0 1\nvt 1 1\nvt 0.5 0.5\nvn 0 0 1\n")
    let shared = load(#stringof(Source, "f 1/1/1 2/2/1 3/3/1\nf 2/2/1 4/4/1 3/3/1\n"))
    Swag.require(shared.meshes[0].primitives[0].positions.count == 4)
    let seam = load(#stringof(Source, "f 1/1/1 2/2/1 3/3/1\nf 2/5/1 4/4/1 3/3/1\n"))
    let used = ref seam.meshes[0].primitives[0]
    Swag.require(used.positions.count == 5 and used.texCoords()[3] == Vector2{0.5, 0.5})

    // The limits apply to what the scene holds.
    const Fan = #stringof(Source, "f 1 2 3\nf 2 4 3\nf 1 4 3\n")
    Swag.require(load(Fan, {maxVertices: 5}).triangleCount() == 3)
    Swag.require(isFailure!{Errors.OverflowError}(#stringof(Source, "f 1//1 2//1 3//1\nf 1 2 3\n"), {maxVertices: 5}))
    Swag.require(isFailure!{Errors.OverflowError}(Fan, {maxIndices: 8}))
    Swag.require(isFailure!{Errors.OverflowError}(Fan, {maxVertices: 3}))
}

// Every way to write a line that published files use.
#test
{
    let texts: [?] string = [
        "v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 \\\n3\n",
        "v 0 0 0\r\nv 1 0 \\\r\n0\r\nv 0 1 0\r\nf 1 2 3",
        "v 0 0 0\rv 1 0 0\rv 0 1 0\rf 1 2 3\r",
        "\uFEFFv 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n",
        "# drawing \\\nv 0 0 0\nv 1 0 0 1.0\nv 0 1 0\t# comment\nf -3 -2 -1#end\n",
        "v 0 0 0\nv 1 0 0\nv 0 1 0\nvt 0\nfo 1/ 2// 3/1/\n",
        "v 0 0 0\nv 1 0 0\nv 0 1 0\nvt nan -1.#IND\nf 1/0 2/1/0 3\nl 1 2\np 1\ncurv 0 1 1 2\nend\n"]
    for text in texts
    {
        let scene = load(text)
        Swag.require(scene.triangleCount() == 1 and scene.meshes[0].primitives[0].positions[1] == Vector3{1, 0, 0}, text)
    }

    let broken: [?] string = [
        "f 1 2 3\nv 0 0 0\nv 1 0 0\nv 0 1 0\n",
        #stringof(Triangle, "f 1 2 4\n"),
        #stringof(Triangle, "f 1 2 -4\n"),
        #stringof(Triangle, "f 0 1 2\n"),
        #stringof(Triangle, "f 1/1 2/1 3/1\n"),
        #stringof(Triangle, "f 1 2 3x\n"),
        #stringof(Triangle, "f 1/1/1/1 2 3\n"),
        #stringof(Triangle, "f 1 2 -\n"),
        #stringof(Triangle, "v 1 2\nf 1 2 3\n"),
        #stringof(Triangle, "v 1 2 nan\nf 1 2 3\n"),
        #stringof(Triangle, "v 1 2 1e39\nf 1 2 3\n"),
        #stringof(Triangle, "vn 1 2\nf 1 2 3\n"),
        "# nothing\n",
        ""]
    for text in broken
    {
        Swag.require(isFailure!{Errors.InvalidFormatError}(text), text)
    }

    Swag.require(isFailure!{Errors.OverflowError}(#stringof(Triangle, "f 1 2 3\n"), {maxInputBytes: 10}))
}

// A name in Latin-1 becomes UTF-8, and one with a number sign is whole.
#test
{
    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, "# \u00A9\n"))
    bytes.add(cast([..] const u8, #stringof(Triangle, "o caf")))
    bytes.add(0xE9)
    bytes.add(cast([..] const u8, "\nusemtl Material #1\nf 1 2 3\nusemtl Material #2\nf 1 2 3\n"))
    let scene = expect Scene.decode(bytes.toSlice(), "model.obj")
    Swag.require(scene.nodes[0].name == "caf\u00E9" and scene.materials.count == 2)
    Swag.require(scene.materials[1].name == "Material #2")
}

// Vertex colors are sRGB, in either range, and a vertex without one is white.
#test
{
    for text in ["v 0 0 0 1 0 0.5\nv 1 0 0\nv 0 1 0 0 0 0\nf 1 2 3\n", "v 0 0 0 255 0 127.5\nv 1 0 0\nv 0 1 0 0 0 0\nf 1 2 3\n"]
    {
        let scene  = load(text)
        let colors = ref scene.meshes[0].primitives[0].colors
        Swag.require(colors.count == 3 and colors[1] == Vector4{1, 1, 1, 1} and colors[2] == Vector4{0, 0, 0, 1})
        Swag.require(colors[0].x == 1 and colors[0].y == 0 and Math.abs(colors[0].z - 0.21404) < 1e-3)
    }

    Swag.require(load(#stringof(Triangle, "f 1 2 3\n")).meshes[0].primitives[0].colors.isEmpty())
}

// Points and lines become marks of the current mesh and material, and curves are counted.
#test
{
    Swag.require(load(#stringof(Triangle, "f 1 2 3\n")).skippedPrimitives == 0)
    let mixed = load(#stringof(Triangle, "vt 0 0\nvn 0 0 1\nf 1 2 3\np 2\np 3 2 -3\nl 1 2\nl 1 2/1/1 3 1\ncurv 0 1 1 2\n"))
    Swag.require(mixed.skippedPrimitives == 1 and mixed.triangleCount() == 1 and mixed.meshes[0].marks.count == 2)
    let points = ref mixed.meshes[0].marks[0]
    let lines  = ref mixed.meshes[0].marks[1]
    Swag.require(points.kind == .Points and
                 points.indices.toSlice() == [0_u32, 1, 0, 2] and
                 points.positions[0] == Vector3{1, 0, 0})
    Swag.require(lines.kind == .Lines and
                 lines.indices.toSlice() == [0_u32, 1, 0, 1, 1, 2, 2, 0] and
                 lines.positions.count == 3)

    let groups = load(#stringof(Triangle, "o A\nf 1 2 3\nl 1 2\no B\nl 2 3\no A\nl 1 3\n"))
    Swag.require(groups.meshes.count == 2 and groups.meshes[0].marks[0].count() == 2)
    Swag.require(groups.meshes[1].name == "B" and
                 groups.meshes[1].primitives.isEmpty() and
                 groups.meshes[1].marks[0].positions.count == 2)
    Swag.require(isFailure!{Errors.OverflowError}(#stringof(Triangle, "l 1 2 3\n"), {maxIndices: 3}))
}

// Files that draw nothing show all their vertices: as points with their colors, or as shapes.
#test
{
    const Tetrahedron = 4_u64
    Swag.require(load(Triangle).triangleCount() == 3 * Tetrahedron)
    Swag.require(load(#stringof(Triangle, "curv 0 1 1 2\n")).triangleCount() == 3 * Tetrahedron)
    let colored = load(#stringof(Triangle, "v 5 5 5 1 0 0\n"))
    Swag.require(colored.meshes[0].primitives.isEmpty() and colored.nodes.count == 1)
    let marks = ref colored.meshes[0].marks[0]
    Swag.require(marks.kind == .Points and
                 marks.count() == 4 and
                 marks.colors[0].y == 1 and
                 marks.colors[3].y == 0)
    Swag.require(isFailure!{Errors.OverflowError}(Triangle, {maxVertices: 11}))
}

// Documents and libraries written in UTF-16 or UTF-32 are read as UTF-8 ones, with or without a mark.
#test
{
    const Body = "o Pi\u00E8ce\nv 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n"
    for encoding in [Text.Encoding.Utf16Le, .Utf16Be, .Utf32Le, .Utf32Be, .Utf8]
    {
        let marked = expect Scene.decode((expect Text.encode(#stringof("\uFEFF", Body), encoding)).toSlice(), "model.obj")
        Swag.require(marked.triangleCount() == 1 and marked.nodes[0].name == "Pi\u00E8ce", Format.toString("%", encoding))
    }

    for encoding in [Text.Encoding.Utf16Le, .Utf16Be]
    {
        let bare = expect Scene.decode((expect Text.encode(Body, encoding)).toSlice(), "model.obj")
        Swag.require(bare.triangleCount() == 1, Format.toString("%", encoding))
    }
}

// A comb's rectangular notches have an exact area. Filling any notch gives
// overlapping triangles or triangles with reversed winding.
#test
{
    const Teeth = 1024
    const Width = Teeth * 2 + 1
    var source = String.from(Format.toString("v 0 0 0\nv % 0 0\nv % 2 0\n", Width, Width))
    for tooth in Teeth
    {
        let right = Width - 1 - 2 * tooth
        let left  = right - 1
        source += Format.toString("v % 2 0\nv % 1 0\nv % 1 0\nv % 2 0\n", right, right, left, left)
    }

    source += "v 0 2 0\nf 1 2 3\nf"
    for corner in 4 * Teeth + 4
    {
        source += Format.toString(" %", corner + 1)
    }

    source += "\nf 1 2 3\n"
    var fallbacks: Array!{u32}
    let scene = load(source, {onPolygonFallback: func|ref fallbacks|(face: u32, reason: PolygonFallback) fail
    {
        Swag.require(reason == .EarTestLimit)
        fallbacks.add(face)
    }})
    Swag.require(fallbacks.toSlice() == [1_u32])
    let mesh  = ref scene.meshes[0].primitives[0]
    var reversed = 0_u64
    var coverage = 0_f32
    for triangle in mesh.triangleCount()
    {
        let a = mesh.positions[mesh.indices[triangle * 3]]
        let b = mesh.positions[mesh.indices[triangle * 3 + 1]]
        let c = mesh.positions[mesh.indices[triangle * 3 + 2]]
        let area = (b - a).cross(c - a).z * 0.5
        reversed += area < 0 ? 1 : 0
        coverage += Math.abs(area)
    }

    Swag.require(reversed > 0 and coverage > Width * 4 - Teeth)

    var files = documentFiles()
    let path  = files.write("comb.obj", source.toSlice())
    var rejected: Swag.Error
    var reported = false
    discard catch Scene.load(path, {onPolygonFallback: func|ref reported|(face: u32, reason: PolygonFallback) fail
    {
        Swag.require(face == 1 and reason == .EarTestLimit)
        reported = true
        fail Errors.InvalidFormatError{"the face needs an approximate triangulation"}
    }}) into rejected
    Swag.require(reported and rejected.value() is Errors.InvalidFormatError)
}
