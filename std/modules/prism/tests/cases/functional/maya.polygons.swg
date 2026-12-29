#global private

using Core, Core.Math

// A square of side four, then two square holes of side one inside it: points, then edges that run
// around each contour. The holes run against the outer contour, as Maya winds them.
const HoledPoints = #raw """
    //Maya ASCII 2024 scene
    currentUnit -l m;
    createNode transform -n "model";
    createNode mesh -n "shape" -p "model";
        setAttr ".vt[0:11]" 0 0 0 4 0 0 4 4 0 0 4 0 0.5 0.5 0 0.5 1.5 0 1.5 1.5 0 1.5 0.5 0 2.5 2.5 0 2.5 3.5 0 3.5 3.5 0 3.5 2.5 0;
        setAttr ".ed[0:11]" 0 1 0 1 2 0 2 3 0 3 0 0 4 5 0 5 6 0 6 7 0 7 4 0 8 9 0 9 10 0 10 11 0 11 8 0;

    """

// The same holes wound like the outer contour.
const TurnedHoles = #raw """
        setAttr ".ed[4:11]" 4 7 0 7 6 0 6 5 0 5 4 0 8 11 0 11 10 0 10 9 0 9 8 0;

    """

func noted(scene: *const Scene, what: string)->bool
{
    for note in scene.ignoredExtensions
    {
        if deref note == what
        {
            return true
        }
    }

    return false
}

// Area of the triangles in the XY plane, all facing the same way, and no triangle over `hole`.
func requireHoled(part: *const Primitive, area: f32, holes: [..] const Vector2)
{
    var total: f32
    for triangle in part.indices.count / 3
    {
        let a     = part.positions[part.indices[triangle * 3]]
        let b     = part.positions[part.indices[triangle * 3 + 1]]
        let c     = part.positions[part.indices[triangle * 3 + 2]]
        let twice = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        Swag.require(twice > -1e-5)
        total += twice / 2
        for hole in holes
        {
            func side(p, q: Vector3, at: Vector2)->f32 => (q.x - p.x) * (at.y - p.y) - (q.y - p.y) * (at.x - p.x)
            Swag.require(side(a, b, hole) < 0 or side(b, c, hole) < 0 or side(c, a, hole) < 0, "A triangle covers a hole")
        }
    }

    Swag.require(Math.abs(total - area) < 1e-4, Format.toString("%", total))
}

#test
{
    for turned in [false, true]
    {
        var text: String = HoledPoints
        if turned
        {
            text += TurnedHoles
        }

        text += "    setAttr \".uvst[0].uvsp[0:11]\" -type \"float2\" 0 0 4 0 4 4 0 4 0.5 0.5 0.5 1.5 1.5 1.5 1.5 0.5 2.5 2.5 2.5 3.5 3.5 3.5 3.5 2.5;\n"
        text += "    setAttr \".fc[0]\" -type \"polyFaces\" f 4 0 1 2 3 mu 0 4 0 1 2 3"
        if turned
        {
            text += " h 4 4 5 6 7 mu 0 4 4 7 6 5 h 4 8 9 10 11 mu 0 4 8 11 10 9;\n"
        }
        else
        {
            text += " h 4 4 5 6 7 mu 0 4 4 5 6 7 h 4 8 9 10 11 mu 0 4 8 9 10 11;\n"
        }

        let scene = expect Scene.decode(text.toString(), "holes.ma")
        let part  = ref scene.meshes[0].primitives[0]
        Swag.require(part.positions.count == 12 and part.indices.count == 14 * 3)
        requireHoled(part, 14, [{1, 1}, {3, 3}])
        for position, index in part.positions
        {
            Swag.require(part.texCoords()[index] == Vector2{position.x, 1 - position.y})
        }

        Swag.require(scene.ignoredExtensions.isEmpty())
    }
}

// An edge of a hole is checked like any other, and a hole outside its face is left uncut.
#test
{
    var text: String = HoledPoints
    text += "    setAttr \".fc[0]\" -type \"polyFaces\" f 4 0 1 2 3 h 4 4 5 6 99;\n"
    requireError(try Scene.decode(text.toString(), "edge.ma"), Errors.InvalidFormatError)

    text  = HoledPoints
    text += "    setAttr \".vt[4:7]\" 8 8 0 8 9 0 9 9 0 9 8 0;\n"
    text += "    setAttr \".fc[0]\" -type \"polyFaces\" f 4 0 1 2 3 h 4 4 5 6 7;\n"
    let scene = expect Scene.decode(text.toString(), "outside.ma")
    Swag.require(scene.triangleCount() == 2 and noted(ref scene, "Maya polygon hole outside its face"))
}

// Holes set in rows and columns line their corners up, where bridges run along other edges.
#test
{
    const Side = 6
    var points, edges, outer: String
    var centers: Array!{Vector2}
    let extent = Side * 2 + 1
    points += Format.toString("0 0 0 % 0 0 % % 0 0 % 0", extent, extent, extent, extent)
    edges += "0 1 0 1 2 0 2 3 0 3 0 0"
    outer += "f 4 0 1 2 3"
    var next = 4
    for row in Side
    {
        for column in Side
        {
            let x = column * 2 + 1
            let y = row * 2 + 1
            points += Format.toString(" % % 0 % % 0 % % 0 % % 0", x, y, x, y + 1, x + 1, y + 1, x + 1, y)
            for corner in 4
            {
                edges += Format.toString(" % % 0", next + corner, next + (corner + 1) % 4)
            }

            outer += Format.toString(" h 4 % % % %", next, next + 1, next + 2, next + 3)
            centers.add({x + 0.5, y + 0.5})
            next += 4
        }
    }

    var text: String = "//Maya ASCII 2024 scene\ncurrentUnit -l m;\ncreateNode transform -n \"model\";\n"
    text += "createNode mesh -n \"shape\" -p \"model\";\n"
    text += Format.toString("    setAttr \".vt[0:%]\" %;\n", next - 1, points)
    text += Format.toString("    setAttr \".ed[0:%]\" %;\n", next - 1, edges)
    text += Format.toString("    setAttr \".fc[0]\" -type \"polyFaces\" %;\n", outer)
    let scene = expect Scene.decode(text.toString(), "grid.ma")
    Swag.require(scene.ignoredExtensions.isEmpty())
    requireHoled(ref scene.meshes[0].primitives[0], extent * extent - Side * Side, centers.toSlice())
}

const Quad = #raw """
    //Maya ASCII 2024 scene
    currentUnit -l m;
    createNode transform -n "model";
    createNode mesh -n "shape" -p "model";
        setAttr ".vt[0:3]" 0 0 0 1 0 0 1 1 0 0 1 0;
        setAttr ".ed[0:3]" 0 1 1 1 2 1 2 3 1 3 0 1;

    """

// Every UV set becomes a set of the primitive, in the order of its index in the file.
#test
{
    var text: String = Quad
    text += "    setAttr \".uvst[0].uvsn\" -type \"string\" \"map1\";\n"
    text += "    setAttr \".uvst[0].uvsp[0:3]\" -type \"float2\" 0 0 1 0 1 1 0 1;\n"
    text += "    setAttr \".uvst[2].uvsn\" -type \"string\" \"light\";\n"
    text += "    setAttr \".uvst[2].uvsp[0:3]\" -type \"float2\" 0 0 0.5 0 0.5 0.5 0 0.5;\n"
    text += "    setAttr \".fc[0]\" -type \"polyFaces\" f 4 0 1 2 3 mu 0 4 0 1 2 3 mu 2 4 0 1 2 3;\n"
    let scene = expect Scene.decode(text.toString(), "sets.ma")
    let part  = ref scene.meshes[0].primitives[0]
    Swag.require(part.texCoordSets.count == 2)
    Swag.require(part.texCoords()[2] == Vector2{1, 0} and part.texCoords(1)[2] == Vector2{0.5, 0.5})
    Swag.require(scene.ignoredExtensions.isEmpty())
}

// Only the first color set colors the mesh, and the others are named.
#test
{
    var text: String = Quad
    text += "    setAttr \".clst[0].clsp[0]\" 1 0 0 1;\n"
    text += "    setAttr \".clst[1].clsp[0]\" 0 1 0 1;\n"
    text += "    setAttr \".fc[0]\" -type \"polyFaces\" f 4 0 1 2 3 mc 0 4 0 0 0 0 mc 1 4 0 0 0 0;\n"
    let scene = expect Scene.decode(text.toString(), "colors.ma")
    Swag.require(scene.meshes[0].primitives[0].colors[0] == Vector4{1, 0, 0, 1})
    Swag.require(noted(ref scene, "Maya color sets after the first"))
}

// The normal table has one entry per face corner, and 1e+20 marks an unlocked one. A locked corner
// keeps its normal while the others follow the faces.
#test
{
    var text: String = Quad
    text += "    setAttr -s 4 \".n[0:3]\" -type \"float3\" 1e+20 1e+20 1e+20 0 3 4 1e+20 1e+20 1e+20 1e+20 1e+20 1e+20;\n"
    text += "    setAttr \".fc[0]\" -type \"polyFaces\" f 4 0 1 2 3;\n"
    let scene   = expect Scene.decode(text.toString(), "normals.ma")
    let normals = ref scene.meshes[0].primitives[0].normals
    Swag.require(normals[1].isEqualEpsilon({0, 0.6, 0.8}, 1e-5))
    Swag.require(normals[0] == Vector3.UnitZ and normals[2] == Vector3.UnitZ)
    Swag.require(scene.ignoredExtensions.isEmpty())

    text  = Quad
    text += "    setAttr \".n[4]\" -type \"float3\" 0 1 0;\n"
    text += "    setAttr \".fc[0]\" -type \"polyFaces\" f 4 0 1 2 3;\n"
    let beyond = expect Scene.decode(text.toString(), "beyond.ma")
    Swag.require(beyond.meshes[0].primitives[0].normals[0] == Vector3.UnitZ)
    Swag.require(noted(ref beyond, "Maya locked normals that do not match the face corners"))
}
