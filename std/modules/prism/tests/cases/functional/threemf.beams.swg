#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

const Vertices = """<vertices><vertex x="0" y="0" z="0"/><vertex x="10" y="0" z="0"/><vertex x="0" y="10" z="0"/><vertex x="0.001" y="0" z="0"/></vertices>"""

// Imports an object of group 9 whose mesh holds `Vertices` and a lattice. `attributes` are added to
// the lattice element, and `groups` are declared before the object.
func loadLattice(attributes, content: string, groups = "", options: ImportOptions = {})->Scene fail
{
    let root      = """xmlns:b="http://schemas.microsoft.com/3dmanufacturing/beamlattice/2017/02" xmlns:q="http://schemas.microsoft.com/3dmanufacturing/beamlattice/balls/2020/07" unit="meter" requiredextensions="b q\""""
    let owner     = groups.count ? "pid=\"9\" pindex=\"0\"" : ""
    let resources = Format.toString("""%<object id="1" %><mesh>%<triangles/><b:beamlattice minlength="0.01" radius="1" %>%</b:beamlattice></mesh></object>""",
                                    groups,
                                    owner,
                                    Vertices,
                                    attributes,
                                    content)
    return try load3mf(modelPart3mf(root, resources, "<item objectid=\"1\"/>"), options)
}

// Returns the volume that `primitive` encloses. Fails when a face looks away from the normals of its
// vertices, or a normal is not of unit length.
func enclosedVolume(primitive: *const Primitive)->f32
{
    var result: f32
    for face in primitive.triangleCount()
    {
        let a      = primitive.indices[face * 3]
        let b      = primitive.indices[face * 3 + 1]
        let c      = primitive.indices[face * 3 + 2]
        let origin = primitive.positions[a]
        let normal = (primitive.positions[b] - origin).cross(primitive.positions[c] - origin)
        for vertex in [a, b, c]
        {
            Swag.require(normal.dot(primitive.normals[vertex]) > 0)
            Swag.require(Math.abs(primitive.normals[vertex].length() - 1) < 1e-4)
        }

        result += origin.dot(primitive.positions[b].cross(primitive.positions[c])) / 6
    }

    return result
}

// Reports whether `volume` is a little under `exact`, as that of a shape with flat sides is.
func isUnder(volume, exact: f32)->bool => volume < exact and volume > exact * 0.92

// A beam is a closed cone whose ends are flat, half spheres, or spheres that bulge out of the wider
// end. Radii default to those of the lattice, then to the first one.
#test
{
    let pi   = Math.ConstF32.Pi
    let butt = expect loadLattice("cap=\"butt\"", "<b:beams><b:beam v1=\"0\" v2=\"1\"/></b:beams>")
    let one  = ref butt.meshes[0].primitives[0]
    Swag.require(isUnder(enclosedVolume(one), 10 * pi) and one.material == NoMaterial)
    Swag.require(Math.abs(one.bounds().min.x) < 1e-5 and
                 Math.abs(one.bounds().max.x - 10) < 1e-5 and
                 Math.abs(one.bounds().max.y - 1) < 1e-5)

    let tapered = expect loadLattice("", "<b:beams><b:beam v1=\"0\" v2=\"2\" r1=\"2\"/></b:beams>")
    let round   = ref tapered.meshes[0].primitives[0]
    Swag.require(isUnder(enclosedVolume(round), pi * 4 * 10 + pi * 32 / 3) and Math.abs(round.bounds().max.y - 12) < 1e-5)

    // The sphere at the wide end shows inside too, and the one at the thin end is half hidden.
    let ends       = "<b:beams><b:beam v1=\"0\" v2=\"1\" r1=\"3\" r2=\"1\" cap1=\"%\" cap2=\"%\"/></b:beams>"
    let halfCapped = expect loadLattice("", Format.toString(ends, "hemisphere", "hemisphere"))
    let halves     = ref halfCapped.meshes[0].primitives[0]
    let capped     = expect loadLattice("", Format.toString(ends, "sphere", "sphere"))
    let whole      = ref capped.meshes[0].primitives[0]
    let cone       = pi / 3 * 10 * (9 + 3 + 1)
    Swag.require(isUnder(enclosedVolume(halves), cone + pi * 2 / 3 * 28))
    Swag.require(isUnder(enclosedVolume(whole) - enclosedVolume(halves), pi * 18))
}

// Beams shorter than the minimum are ignored. Balls appear as the mode of the lattice says, one per
// vertex.
#test
{
    let beams = "<b:beams><b:beam v1=\"0\" v2=\"1\"/><b:beam v1=\"1\" v2=\"2\"/><b:beam v1=\"0\" v2=\"3\"/><b:beam v1=\"0\" v2=\"0\"/></b:beams>"
    let balls = Format.toString("%<q:balls><q:ball vindex=\"1\" r=\"2\"/></q:balls>", beams)
    let none  = expect loadLattice("cap=\"butt\"", balls)
    let mixed = expect loadLattice("cap=\"butt\" q:ballmode=\"mixed\" q:ballradius=\"1.5\"", balls)
    let all   = expect loadLattice("cap=\"butt\" ballmode=\"all\" ballradius=\"1.5\"", balls)
    let beam  = (expect loadLattice("cap=\"butt\"", "<b:beams><b:beam v1=\"0\" v2=\"1\"/></b:beams>")).triangleCount()
    let ball  = mixed.triangleCount() - none.triangleCount()
    Swag.require(none.triangleCount() == beam * 2 and ball > 0)
    Swag.require(all.triangleCount() == beam * 2 + ball * 4)
    Swag.require(all.ignoredExtensions.isEmpty())
}

// The color of a beam runs from one end to the other, and each cap keeps the color of its end.
#test
{
    const Colors = "<m:colorgroup id=\"9\"><m:color color=\"#ff0000\"/><m:color color=\"#00ff00\"/><m:color color=\"#0000ff\"/></m:colorgroup>"
    let scene = expect loadLattice("", "<b:beams><b:beam v1=\"0\" v2=\"1\" p1=\"1\" p2=\"2\"/><b:beam v1=\"0\" v2=\"2\"/></b:beams>", Colors)
    let part  = ref scene.meshes[0].primitives[0]
    Swag.require(scene.meshes[0].primitives.count == 1 and part.colors.count == part.positions.count)
    for position, index in part.positions[until part.positions.count / 2]
    {
        Swag.require(part.colors[index] == (position.x < 5 ? Vector4{0, 1, 0, 1} : Vector4{0, 0, 1, 1}))
    }

    Swag.require(part.colors[part.colors.count - 1] == Vector4{1, 0, 0, 1})
}

// A lattice shows its representation mesh when it has one.
#test
{
    let mesh    = Format.toString("<object id=\"5\">%</object>", TriangleMesh3mf)
    let content = "<b:beams><b:beam v1=\"0\" v2=\"1\"/></b:beams>"
    let shown   = expect loadLattice("representationmesh=\"5\"", content, Format.toString("<m:colorgroup id=\"9\"><m:color color=\"#ff0000\"/></m:colorgroup>%", mesh))
    Swag.require(shown.triangleCount() == 1 and shown.bounds().max.x == 10 and shown.meshes.count == 1)
}

const RedToBlue = "<m:colorgroup id=\"9\"><m:color color=\"#ff0000\"/><m:color color=\"#0000ff\"/></m:colorgroup>"

// A box from `min` to `max`, as the object 5, and the colors from red to blue as the group 9.
func boxObject(min, max: Vector3)->String
{
    var vertices: String
    for corner in 8
    {
        vertices += Format.toString("<vertex x=\"%\" y=\"%\" z=\"%\"/>", corner & 1 ? max.x : min.x, corner & 2 ? max.y : min.y, corner & 4 ? max.z : min.z)
    }

    var triangles: String
    for face in [[0_u32, 2, 3, 1], [4, 5, 7, 6], [0, 1, 5, 4], [2, 6, 7, 3], [0, 4, 6, 2], [1, 3, 7, 5]]
    {
        triangles += Format.toString("<triangle v1=\"%\" v2=\"%\" v3=\"%\"/><triangle v1=\"%\" v2=\"%\" v3=\"%\"/>", face[0], face[1], face[2], face[0], face[2], face[3])
    }

    return Format.toString("%<object id=\"5\"><mesh><vertices>%</vertices><triangles>%</triangles></mesh></object>", RedToBlue, vertices, triangles)
}

// The clipping mesh of a lattice cuts its beams and its balls, and closes what it cuts. Both sides
// have together the volume of the whole.
#test
{
    let box  = boxObject({-0.3, -5, -5}, {4.1, 0.35, 5})
    let clip = "clippingmesh=\"5\" clippingmode=\"%\" ballmode=\"%\" ballradius=\"2\" cap=\"%\""
    for balls in ["none", "all"]
    {
        for cap in ["butt", "sphere"]
        {
            let beams  = "<b:beams><b:beam v1=\"0\" v2=\"1\" r1=\"1.5\" r2=\"0.5\"/></b:beams>"
            let whole  = expect loadLattice(Format.toString(clip, "none", balls, cap), beams, box)
            let inside = expect loadLattice(Format.toString(clip, "inside", balls, cap), beams, box)
            let rest   = expect loadLattice(Format.toString(clip, "outside", balls, cap), beams, box)
            Swag.require(inside.ignoredExtensions.isEmpty() and rest.ignoredExtensions.isEmpty())
            let bounds = inside.meshes[0].primitives[0].bounds()
            Swag.require(Math.abs(bounds.min.x + (balls == "all" or cap == "sphere" ? 0.3 : 0)) < 1e-4)
            Swag.require(Math.abs(bounds.max.x - 4.1) < 1e-4 and Math.abs(bounds.max.y - 0.35) < 1e-4)

            let total = enclosedVolume(ref whole.meshes[0].primitives[0])
            let sum   = enclosedVolume(ref inside.meshes[0].primitives[0]) + enclosedVolume(ref rest.meshes[0].primitives[0])
            Swag.require(Math.abs(sum - total) < total * 1e-3, Format.toString("% % % %", balls, cap, sum, total))
        }
    }

    // Nothing is left of a lattice that is not in the box, and nothing is cut from one that is.
    let beam = "<b:beams><b:beam v1=\"0\" v2=\"1\"/></b:beams>"
    let far  = boxObject({20, 20, 20}, {30, 30, 30})
    let near = boxObject({-20, -20, -20}, {30, 30, 30})
    let all  = expect loadLattice("", beam)
    requireError(try loadLattice("clippingmesh=\"5\" clippingmode=\"inside\"", beam, far), Errors.InvalidFormatError)
    Swag.require((expect loadLattice("clippingmesh=\"5\" clippingmode=\"outside\"", beam, far)).triangleCount() == all.triangleCount())
    Swag.require((expect loadLattice("clippingmesh=\"5\" clippingmode=\"inside\"", beam, near)).triangleCount() == all.triangleCount())
}

// Half a millimetre of lattice in metre units keeps its normals, and its clipping mesh cuts it as it
// cuts a large one.
#test
{
    const Small = """<vertices><vertex x="0" y="0" z="0"/><vertex x="0.0005" y="0" z="0"/></vertices>"""
    var box  = boxObject({-0.000015, -0.00025, -0.00025}, {0.000205, 0.0000175, 0.00025})
    var root = """xmlns:b="http://schemas.microsoft.com/3dmanufacturing/beamlattice/2017/02" unit="meter" requiredextensions="b\""""
    let load = func|ref box, ref root|(mode: string)->Scene fail
    {
        let resources = Format.toString("""%<object id="1"><mesh>%<triangles/><b:beamlattice minlength="0.000001" radius="0.000075" clippingmesh="5" clippingmode="%" cap="butt"><b:beams><b:beam v1="0" v2="1" r1="0.000075" r2="0.000025"/></b:beams></b:beamlattice></mesh></object>""",
                                        box,
                                        Small,
                                        mode)
        return try load3mf(modelPart3mf(root, resources, "<item objectid=\"1\"/>"))
    }

    let whole  = expect load("none")
    let inside = expect load("inside")
    let rest   = expect load("outside")
    let total  = enclosedVolume(ref whole.meshes[0].primitives[0])
    let sum    = enclosedVolume(ref inside.meshes[0].primitives[0]) + enclosedVolume(ref rest.meshes[0].primitives[0])
    let bounds = inside.meshes[0].primitives[0].bounds()
    Swag.require(Math.abs(bounds.max.x - 0.000205) < 1e-8 and Math.abs(bounds.max.y - 0.0000175) < 1e-8)
    Swag.require(Math.abs(sum - total) < total * 1e-3, Format.toString("% %", sum, total))
}

// The color of a cut is the one of the beam there.
#test
{
    let box   = boxObject({-5, -5, -5}, {4, 5, 5})
    let scene = expect loadLattice("clippingmesh=\"5\" clippingmode=\"inside\"", "<b:beams><b:beam v1=\"0\" v2=\"1\" p1=\"0\" p2=\"1\"/></b:beams>", box)
    let part  = ref scene.meshes[0].primitives[0]
    var cuts  = 0_u32
    for position, index in part.positions where Math.abs(position.x - 4) < 1e-4
    {
        cuts += 1
        Swag.require(Math.abs(part.colors[index].x - 0.6) < 1e-3 and Math.abs(part.colors[index].z - 0.4) < 1e-3)
    }

    Swag.require(cuts > 16)
}

// A lattice is refused before it is built when it exceeds the limits, and when it is malformed.
#test
{
    let beams = "<b:beams><b:beam v1=\"0\" v2=\"1\"/></b:beams>"
    let whole = expect loadLattice("", beams)
    let count = whole.meshes[0].primitives[0].positions.count
    Swag.require((expect loadLattice("", beams, options: {maxVertices: count, maxIndices: whole.triangleCount() * 3})).triangleCount() == whole.triangleCount())
    requireError(try loadLattice("", beams, options: {maxVertices: count - 1}), Errors.OverflowError)
    requireError(try loadLattice("", beams, options: {maxIndices: whole.triangleCount() * 3 - 1}), Errors.OverflowError)

    struct Malformed
    {
        attributes: string
        content:    string
    }

    let cases: [9] Malformed = [{"", "<b:beams><b:beam v1=\"0\" v2=\"4\"/></b:beams>"}, {"", "<b:beams><b:beam v1=\"0\"/></b:beams>"},
                                {"cap=\"pointed\"", beams}, {"ballmode=\"some\"", beams}, {"representationmesh=\"1\"", beams}, {"representationmesh=\"77\"", beams},
                                {"", "<b:beams><b:beam v1=\"0\" v2=\"1\" r1=\"-1\"/></b:beams>"}, {"pid=\"77\"", beams},
                                {"ballmode=\"mixed\"", "<b:beams><b:beam v1=\"0\" v2=\"1\"/></b:beams><b:balls><b:ball vindex=\"9\" r=\"1\"/></b:balls>"}]
    for item in cases
    {
        requireError(try loadLattice(item.attributes, item.content), Errors.InvalidFormatError)
    }
}
