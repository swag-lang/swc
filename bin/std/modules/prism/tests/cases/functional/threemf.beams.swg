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
    let pi  = Math.ConstF32.Pi
    let one = ref (expect loadLattice("cap=\"butt\"", "<b:beams><b:beam v1=\"0\" v2=\"1\"/></b:beams>")).meshes[0].primitives[0]
    Swag.require(isUnder(enclosedVolume(one), 10 * pi) and one.material == NoMaterial)
    Swag.require(Math.abs(one.bounds().min.x) < 1e-5 and
                 Math.abs(one.bounds().max.x - 10) < 1e-5 and
                 Math.abs(one.bounds().max.y - 1) < 1e-5)

    let round = ref (expect loadLattice("", "<b:beams><b:beam v1=\"0\" v2=\"2\" r1=\"2\"/></b:beams>")).meshes[0].primitives[0]
    Swag.require(isUnder(enclosedVolume(round), pi * 4 * 10 + pi * 32 / 3) and Math.abs(round.bounds().max.y - 12) < 1e-5)

    // The sphere at the wide end shows inside too, and the one at the thin end is half hidden.
    let ends   = "<b:beams><b:beam v1=\"0\" v2=\"1\" r1=\"3\" r2=\"1\" cap1=\"%\" cap2=\"%\"/></b:beams>"
    let halves = ref (expect loadLattice("", Format.toString(ends, "hemisphere", "hemisphere"))).meshes[0].primitives[0]
    let whole  = ref (expect loadLattice("", Format.toString(ends, "sphere", "sphere"))).meshes[0].primitives[0]
    let cone   = pi / 3 * 10 * (9 + 3 + 1)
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

// A lattice shows its representation mesh when it has one. Its clipping mesh is not applied.
#test
{
    let mesh    = Format.toString("<object id=\"5\">%</object>", TriangleMesh3mf)
    let content = "<b:beams><b:beam v1=\"0\" v2=\"1\"/></b:beams>"
    let shown   = expect loadLattice("representationmesh=\"5\"", content, Format.toString("<m:colorgroup id=\"9\"><m:color color=\"#ff0000\"/></m:colorgroup>%", mesh))
    Swag.require(shown.triangleCount() == 1 and shown.bounds().max.x == 10 and shown.meshes.count == 1)

    let clipped = expect loadLattice("clippingmode=\"inside\" clippingmesh=\"5\"", content)
    Swag.require(clipped.triangleCount() > 1 and clipped.ignoredExtensions.count == 1)
    Swag.require(Utf8.indexOf(clipped.ignoredExtensions[0], "clippingmesh") != Swag.U64.Max)
}

// A lattice is refused before it is built when it exceeds the limits, and when it is malformed.
#test
{
    let beams = "<b:beams><b:beam v1=\"0\" v2=\"1\"/></b:beams>"
    let whole = expect loadLattice("", beams)
    let count = whole.meshes[0].primitives[0].positions.count
    Swag.require((expect loadLattice("", beams, options: {maxVertices: count, maxIndices: whole.triangleCount() * 3})).triangleCount() == whole.triangleCount())
    var error: Swag.Error
    discard catch loadLattice("", beams, options: {maxVertices: count - 1}) into error
    Swag.require(error.value() is Errors.OverflowError)
    discard catch loadLattice("", beams, options: {maxIndices: whole.triangleCount() * 3 - 1}) into error
    Swag.require(error.value() is Errors.OverflowError)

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
        discard catch loadLattice(item.attributes, item.content) into error
        Swag.require(error.value() is Errors.InvalidFormatError)
    }
}
