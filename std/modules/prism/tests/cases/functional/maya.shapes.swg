#global private

using Core, Core.Math

func hasNote(scene: *const Scene, note: string)->bool
{
    for known in scene.ignoredExtensions where deref known == note
    {
        return true
    }

    return false
}

// Every side of every triangle belongs to one other triangle, at the same places.
func requireClosed(part: *const Primitive)
{
    var sides: HashTable!{u64, s32}
    func id(position: Vector3)->u64
    {
        let x = cast(u64, cast(s64, Math.round(position.x * 1000)) + 100000)
        let y = cast(u64, cast(s64, Math.round(position.y * 1000)) + 100000)
        let z = cast(u64, cast(s64, Math.round(position.z * 1000)) + 100000)
        return (x << 40) | (y << 20) | z
    }

    for triangle in part.triangleCount()
    {
        for side in 3_u64
        {
            let a   = id(part.positions[part.indices[triangle * 3 + side]])
            let b   = id(part.positions[part.indices[triangle * 3 + (side + 1) % 3]])
            var ends = [Math.min(a, b), Math.max(a, b)]
            let key  = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, ref ends), #sizeof(ends)))
            sides.findOrAdd(key).value += a < b ? 1 : -1
        }
    }

    for _, balance in sides
    {
        Swag.require(balance == 0)
    }
}

// The area vectors of a closed solid point away from its center.
func requireOutward(part: *const Primitive)
{
    for triangle in part.triangleCount()
    {
        let a      = part.positions[part.indices[triangle * 3]]
        let b      = part.positions[part.indices[triangle * 3 + 1]]
        let c      = part.positions[part.indices[triangle * 3 + 2]]
        let normal = (b - a).cross(c - a)
        Swag.require(normal.dot(a + b + c) > 0)
    }
}

func generated(kind, attributes: string)->Scene
{
    var text: String
    text += "//Maya ASCII 2024 scene\ncurrentUnit -l m;\n"
    text += "createNode transform -n \"model\";\ncreateNode mesh -n \"shape\" -p \"model\";\n"
    text += Format.toString("createNode % -n \"source\";\n%", kind, attributes)
    text += "connectAttr \"source.out\" \"shape.i\";\n"
    return expect Scene.decode(text.toString(), "generated.ma")
}

#test
{
    let sphere = generated("polySphere", "setAttr \".r\" 2;\nsetAttr \".sa\" 8;\nsetAttr \".sh\" 4;\nsetAttr \".cuv\" 0;\n")
    let part   = ref sphere.meshes[0].primitives[0]

    // Six rows of quads between three rings, and a fan around each pole.
    Swag.require(sphere.triangleCount() == 2 * 8 * 2 + 2 * 8 and sphere.ignoredExtensions.isEmpty())
    requireClosed(part)
    requireOutward(part)
    let bounds = part.bounds()
    Swag.require(bounds.min.isEqualEpsilon({-2, -2, -2}, 1e-5) and bounds.max.isEqualEpsilon({2, 2, 2}, 1e-5))
    var textured = generated("polySphere", "")
    Swag.require(hasNote(ref textured, "Maya polygon sphere UVs"))
}

#test
{
    // Three concentric segments: a row of sides, and on each cap two rings of quads and a fan.
    let capped = generated("polyCylinder", "setAttr \".sa\" 6;\nsetAttr \".sc\" 3;\nsetAttr \".r\" 1;\nsetAttr \".h\" 2;\nsetAttr \".cuv\" 3;\n")
    Swag.require(capped.triangleCount() == 12 + 2 * (6 * 2 * 2 + 6) and capped.ignoredExtensions.isEmpty())
    let part = ref capped.meshes[0].primitives[0]
    requireClosed(part)
    requireOutward(part)
    Swag.require(part.texCoords().count == part.positions.count)
    var inner = false
    for position in part.positions
    {
        inner = inner or position.isEqualEpsilon({2.0 / 3, -1, 0}, 1e-5)
    }

    Swag.require(inner)

    // Without cap segments, each cap is one polygon.
    let disks = generated("polyCylinder", "setAttr \".sa\" 6;\nsetAttr \".sc\" 0;\nsetAttr \".cuv\" 3;\n")
    Swag.require(disks.triangleCount() == 12 + 2 * 4 and disks.ignoredExtensions.isEmpty())
    requireClosed(ref disks.meshes[0].primitives[0])
    requireOutward(ref disks.meshes[0].primitives[0])
}

// Data by component cannot bind to a numbering that is not established: it is named, not guessed.
#test
{
    var text: String
    text += "//Maya ASCII 2024 scene\ncurrentUnit -l m;\n"
    text += "createNode transform -n \"model\";\ncreateNode mesh -n \"shape\" -p \"model\";\n"
    text += "    setAttr \".iog[0].og[0].gcl\" -type \"componentList\" 1 \"f[0]\";\n"
    text += "createNode polySphere -n \"source\";\n    setAttr \".cuv\" 0;\n"
    text += "createNode transform -n \"other\";\ncreateNode mesh -n \"tweaked\" -p \"other\";\n"
    text += "    setAttr \".pt[0]\" 1 0 0;\n"
    text += "createNode polySphere -n \"tweakedSource\";\n    setAttr \".cuv\" 0;\n"
    text += "connectAttr \"source.out\" \"shape.i\";\n"
    text += "connectAttr \"tweakedSource.out\" \"tweaked.i\";\n"
    let scene = expect Scene.decode(text.toString(), "bound.ma")
    Swag.require(hasNote(ref scene, "Maya face materials of a generated mesh with unverified face numbering"))
    Swag.require(hasNote(ref scene, "Maya vertex tweaks of a generated mesh that needs baking"))
    Swag.require(hasNote(ref scene, "Maya history tweakedSource of tweaked needs baking"))
}

// A quadratic curve and a flat bilinear patch, as `setAttr -type` stores their control data.
const NurbsScene = #raw """
//Maya ASCII 2024 scene
currentUnit -l m;
createNode transform -n "path";
createNode nurbsCurve -n "pathShape" -p "path";
    setAttr ".cc" -type "nurbsCurve" 2 1 0 no 3
        4 0 0 1 1
        3
        0 0 0  1 2 0  2 0 0;
createNode transform -n "sheet";
createNode nurbsSurface -n "sheetShape" -p "sheet";
    setAttr ".cc" -type "nurbsSurface" 2 1 0 0 no
        4 0 0 1 1
        2 0 1
        6
        0 0 0  0 3 0  2 0 0  2 3 0  4 0 0  4 3 0;
createNode lambert -n "red";
    setAttr ".c" -type "float3" 1 0 0;
createNode shadingEngine -n "redGroup";
connectAttr "red.outColor" "redGroup.surfaceShader";
connectAttr "sheetShape.iog" "redGroup.dagSetMembers[0]";
"""

#test
{
    let scene = expect Scene.decode(NurbsScene, "nurbs.ma")
    Swag.require(scene.meshes.count == 2 and scene.ignoredExtensions.isEmpty())
    let lines = ref scene.meshes[0].marks[0]
    Swag.require(lines.kind == .Lines and lines.count() == 8)
    Swag.require(lines.positions[0].isEqualEpsilon({}, 1e-5) and lines.positions[4].isEqualEpsilon({1, 1, 0}, 1e-5))
    Swag.require(lines.positions[8].isEqualEpsilon({2, 0, 0}, 1e-5))

    // Four steps along the quadratic U across four units, one along the linear V across three.
    let patch = ref scene.meshes[1].primitives[0]
    Swag.require(patch.triangleCount() == 8 and patch.material == 0)
    let bounds = patch.bounds()
    Swag.require(bounds.min == Vector3{} and bounds.max == Vector3{4, 3, 0})
    Swag.require(patch.normals[0].isEqualEpsilon(Vector3.UnitZ, 1e-5))
    for position, index in patch.positions
    {
        let uv = patch.texCoords()[index]
        Swag.require(Math.abs(position.x - 4 * uv.x) < 1e-4 and Math.abs(position.y - 3 * (1 - uv.y)) < 1e-4)
    }
}

// Rational weights and histories that build a shape are named.
#test
{
    var text = String.from(NurbsScene)
    text.replace("2 1 0 no 3", "2 1 0 yes 3")
    text.replace("0 0 0  1 2 0  2 0 0;", "0 0 0 1  1 2 0 2  2 0 0 1;")
    text += "createNode transform -n \"circle\";\ncreateNode nurbsCurve -n \"circleShape\" -p \"circle\";\n"
    text += "createNode transform -n \"cached\";\ncreateNode mesh -n \"cachedShape\" -p \"cached\";\n"
    text += "    setAttr \".dsm\" 2;\n"
    text += "connectAttr \"makeNurbCircle1.outputCurve\" \"circleShape.create\";\n"
    text += "connectAttr \"cacheSwitch.outputGeometry[0]\" \"cachedShape.inMesh\";\n"
    let scene = expect Scene.decode(text.toString(), "history.ma")
    Swag.require(scene.meshes.count == 1)
    Swag.require(hasNote(ref scene, "Maya rational NURBS weights"))
    Swag.require(hasNote(ref scene, "Maya history makeNurbCircle1 of circleShape needs baking"))
    Swag.require(hasNote(ref scene, "Maya history cacheSwitch of cachedShape needs baking"))

    var smooth = String.from(NurbsScene)
    smooth += "createNode transform -n \"cage\";\ncreateNode mesh -n \"cageShape\" -p \"cage\";\n"
    smooth += "    setAttr \".dsm\" 2;\n"
    smooth += "    setAttr \".vt[0:2]\" 0 0 0 1 0 0 0 1 0;\n"
    smooth += "    setAttr \".ed[0:2]\" 0 1 0 1 2 0 2 0 0;\n"
    smooth += "    setAttr \".fc[0]\" -type \"polyFaces\" f 3 0 1 2;\n"
    let smoothed = expect Scene.decode(smooth.toString(), "smooth.ma")
    Swag.require(hasNote(ref smoothed, "Maya smooth mesh preview on mesh cageShape drawn as its cage"))
}
