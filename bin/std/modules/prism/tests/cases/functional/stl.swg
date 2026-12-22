#global private

using Core, Core.Math

// Builds a binary STL one facet at a time.
struct BinaryStl
{
    bytes:  Array!{u8}
    facets: u32
}

impl BinaryStl
{
    // Returns a file without facets whose 80 header bytes start with `header`.
    func create(header: [..] const u8 = "")->BinaryStl
    {
        var result: #returntype
        result.bytes.add(header)
        result.bytes.resize(84)
        return result
    }

    mtd putFloats(vector: Vector3)
    {
        for value in [vector.x, vector.y, vector.z]
        {
            let bits = cast #bit(u32, value)
            for index in 4
            {
                .bytes.add(cast(u8, (bits >> (cast(u32, index) * 8)) & 0xFF))
            }
        }
    }

    // Adds a facet and counts it in the header.
    mtd addFacet(normal, a, b, c: Vector3, attribute = 0_u16)
    {
        .putFloats(normal)
        .putFloats(a)
        .putFloats(b)
        .putFloats(c)
        .bytes.add(cast(u8, attribute & 0xFF))
        .bytes.add(cast(u8, attribute >> 8))
        .facets += 1
        .setCount(.facets)
    }

    // Adds a right triangle in the XY plane, facing Z, at `x`.
    mtd addTriangle(attribute = 0_u16, x = 0_f32) => .addFacet({0, 0, 1}, {x, 0, 0}, {x + 1, 0, 0}, {x, 1, 0}, attribute)

    mtd setCount(count: u32)
    {
        for index in 4
        {
            .bytes[80 + index] = cast(u8, (count >> (cast(u32, index) * 8)) & 0xFF)
        }
    }

    mtd const load(options: ImportOptions = {})->Scene => expect Scene.decode(.bytes.toSlice(), "part.stl", null, options)
}

// Returns `text` with a whole facet in place of each `@`.
func withFacets(text: string)->String
{
    var result: String = text
    result.replace("@", FacetText)
    return result
}

func loadText(text: [..] const u8)->Scene => expect Scene.decode(text, "part.stl")

// Returns the error that decoding `bytes` reports.
func failure(bytes: [..] const u8, options: ImportOptions = {})->Swag.Error
{
    var error: Swag.Error
    discard catch Scene.decode(bytes, "part.stl", null, options) into error
    Swag.require(error.value() != null, "the file loads")
    return error
}

func requireInvalid(bytes: [..] const u8, message: string)
{
    let error = failure(bytes)
    Swag.require(error.value() is Errors.InvalidFormatError)
    let actual = Errors.message(error.value())
    Swag.require(actual == message, actual)
}

func near(a, b: Vector4)->bool
    => Math.abs(a.x - b.x) < 1e-4 and
       Math.abs(a.y - b.y) < 1e-4 and
       Math.abs(a.z - b.z) < 1e-4 and
       Math.abs(a.w - b.w) < 1e-4

func near(a, b: Vector3)->bool => near(Vector4{a.x, a.y, a.z, 0}, Vector4{b.x, b.y, b.z, 0})

const FacetText = "facet normal 0 0 1 outer loop vertex 0 0 0 vertex 1 0 0 vertex 0 1 0 endloop endfacet"

// VisCAM words flag a color with bit 15 and hold red in the high bits. Facets without one stay white.
#test
{
    var file = BinaryStl.create()
    file.addTriangle(0x8000 | (31 << 10))
    file.addTriangle(0x8000 | (16 << 5) | 31)
    file.addTriangle()
    let scene  = file.load()
    let colors = scene.meshes[0].primitives[0].colors
    Swag.require(colors.count == 9)
    Swag.require(near(colors[0], {1, 0, 0, 1}) and near(colors[2], {1, 0, 0, 1}))
    Swag.require(near(colors[3], {0, 0.22935, 1, 1}))
    Swag.require(near(colors[8], {1, 1, 1, 1}))
    Swag.require(scene.materials.count == 1 and scene.materials[0].metallic == 0)
    Swag.require(scene.materials[0].alphaMode == .Opaque and scene.meshes[0].primitives[0].material == 0)
}

// Words that cannot be VisCAM colors leave the model untouched: identifiers without the flag, junk
// that mixes both, and white everywhere.
#test
{
    let cases: [3] [3] u16 = [[1, 2, 3], [0x8123, 0x0456, 0], [0xFFFF, 0, 0xFFFF]]
    for words in cases
    {
        var file = BinaryStl.create()
        for word in words
        {
            file.addTriangle(word)
        }

        let scene = file.load()
        Swag.require(scene.triangleCount() == 3)
        Swag.require(scene.meshes[0].primitives[0].colors.isEmpty() and scene.materials.isEmpty())
        Swag.require(scene.meshes[0].primitives[0].material == NoMaterial)
    }
}

// Magics gives the default color in the header; a clear bit 15 marks a color, red in the low bits.
#test
{
    let header: [?] u8 = ['s', 'o', 'l', 'i', 'd', ' ', 'C', 'O', 'L', 'O', 'R', '=', 0, 255, 0, 128]
    var file = BinaryStl.create(header)
    file.addTriangle(31)
    file.addTriangle(0xFFFF)
    file.addTriangle(31 << 10)
    let mixed  = file.load()
    let colors = mixed.meshes[0].primitives[0].colors
    Swag.require(near(colors[0], {1, 0, 0, 1}) and near(colors[3], {0, 1, 0, 1}) and near(colors[6], {0, 0, 1, 1}))
    Swag.require(near(mixed.materials[0].baseColor, {1, 1, 1, 128.0 / 255}))
    Swag.require(mixed.materials[0].alphaMode == .Blend)

    // Without a facet color, whether flagged or all zero, the material holds the default color.
    for word in [0xFFFF_u16, 0]
    {
        var plain = BinaryStl.create(header)
        plain.addTriangle(word)
        plain.addTriangle(word)
        let scene = plain.load()
        Swag.require(scene.meshes[0].primitives[0].colors.isEmpty())
        Swag.require(near(scene.materials[0].baseColor, {0, 1, 0, 128.0 / 255}))
    }
}

// A Magics material is preferred to the color; a zero opacity reads as opaque.
#test
{
    var header: Array!{u8}
    header.add(cast(string, "COLOR="))
    header.add([1, 2, 3, 255])
    header.add(cast(string, ",MATERIAL="))
    header.add([255, 0, 0, 0, 0, 0, 255, 255, 9, 9, 9, 255])
    var file = BinaryStl.create(header.toSlice())
    file.addTriangle()
    let scene    = file.load()
    let material = scene.materials[0]
    Swag.require(near(material.baseColor, {1, 0, 0, 1}) and material.alphaMode == .Opaque)
    Swag.require(near(material.specular.color, {0, 0, 1}))

    // A field cut by the end of the header is not read.
    var cut: Array!{u8}
    cut.resize(72)
    cut.add(cast(string, "COLOR=\t\t"))
    var short = BinaryStl.create(cut.toSlice())
    short.addTriangle()
    Swag.require(short.load().materials.isEmpty())
}

// The declared count decides: later bytes are ignored, missing ones fail, and a count of zero left
// by a streaming writer gives way to the size.
#test
{
    var file = BinaryStl.create("solid exported part")
    file.addTriangle()
    file.addTriangle()
    file.bytes.add(cast(string, "extra"))
    Swag.require(file.load().triangleCount() == 2)
    file.setCount(3)
    requireInvalid(file.bytes.toSlice(), "STL file is truncated: it declares 3 facets and holds 2")
    file.setCount(Swag.U32.Max)
    requireInvalid(file.bytes.toSlice(), "STL file is truncated: it declares 4294967295 facets and holds 2")
    file.setCount(0)
    requireInvalid(file.bytes.toSlice(), "STL file declares no facets but holds 105 bytes after its header")
    file.bytes.resize(184)
    Swag.require(file.load().triangleCount() == 2)

    requireInvalid(BinaryStl.create().bytes.toSlice(), "STL document contains no facets with an area")
    requireInvalid("\u0001abc", "STL file of 4 bytes is shorter than a binary STL header")
    requireInvalid("", "STL file is neither a binary STL of the declared size nor a text STL")
    requireInvalid("v 0 0 0\n", "STL file is neither a binary STL of the declared size nor a text STL")
}

// The winding gives the side of a facet. A normal that agrees with it is kept, made unit; one that
// is reversed, sideways, missing or not finite is replaced.
#test
{
    var file = BinaryStl.create()
    file.addTriangle()
    let a: Vector3 = {0, 0, 0}
    let b: Vector3 = {1, 0, 0}
    let c: Vector3 = {0, 1, 0}
    file.addFacet({0, 6, 8}, a, b, c)
    let wrong: [?] Vector3 = [{0, 0, -1}, {1, 0, 0}, {}, {Swag.F32.NaN, 0, 1}, {Swag.F32.Inf, 0, 0}]
    for normal in wrong
    {
        file.addFacet(normal, a, b, c)
    }

    // A facet too small for single precision products keeps its direction.
    file.addFacet({}, a, {1e-25, 0, 0}, {0, 0, 1e-25})
    let scene   = file.load()
    let normals = scene.meshes[0].primitives[0].normals
    Swag.require(near(normals[3], {0, 0.6, 0.8}))
    for facet in 2 until 7
    {
        Swag.require(normals[facet * 3] == Vector3{0, 0, 1})
    }

    Swag.require(near(normals[21], {0, -1, 0}))
}

// Facets without area are dropped with their colors. Alone, they fail; a vertex that is not finite
// always fails.
#test
{
    var file = BinaryStl.create()
    file.addFacet({0, 0, 1}, {1, 1, 1}, {1, 1, 1}, {2, 2, 2}, 0x801F)
    file.addFacet({0, 0, 1}, {0, 0, 0}, {1, 1, 1}, {2, 2, 2}, 0x801F)
    requireInvalid(file.bytes.toSlice(), "STL document contains no facets with an area")
    file.addTriangle(0xFC00)
    let scene     = file.load()
    let primitive = scene.meshes[0].primitives[0]
    Swag.require(primitive.positions.count == 3 and primitive.normals.count == 3)
    Swag.require(primitive.indices.count == 3 and primitive.indices[2] == 2)
    Swag.require(primitive.colors.count == 3 and near(primitive.colors[0], {1, 0, 0, 1}))

    file.addFacet({0, 0, 1}, {0, 0, 0}, {Swag.F32.NaN, 0, 0}, {0, 1, 0})
    requireInvalid(file.bytes.toSlice(), "STL facet 3 has a vertex that is not finite")
}

// Statements can be laid out anyhow, in any case, with any line end.
#test
{
    let layouts: [?] string = [
        "solid part @ endsolid part",
        "\uFEFF\r\n  SOLID part\rFacet\rNORMAL 0 0\r1 Outer\rLOOP VERTEX 0 0 0 Vertex 1 0 0\rvertex 0\r1 0 EndLoop ENDFACET\rEndSolid\r",
        "solid part\r\n; exported\r\n@\r\ncolor 1 0 0\r\n",
        "solid part\n@\nendsolid part\n\0\0\0\u001A"]
    for layout in layouts
    {
        let text  = withFacets(layout)
        let scene = loadText(text.toSlice())
        Swag.require(scene.triangleCount() == 1 and scene.meshes.count == 1, text)
        Swag.require(scene.meshes[0].name == "part" and scene.nodes[0].name == "part", text)
        Swag.require(scene.meshes[0].primitives[0].positions[1].x == 1, text)
        Swag.require(scene.meshes[0].primitives[0].normals[0] == Vector3{0, 0, 1}, text)
    }

    // The first word can be missing altogether.
    Swag.require(loadText(FacetText).meshes[0].name.isEmpty())
}

// Each solid gives one mesh and one node named after it; an empty one gives none.
#test
{
    let text               = withFacets("""solid Upper solid case (v2)
                               @
                               @
                               endsolid Upper solid case (v2)
                               solid empty
                               endsolid empty
                               solid
                               @
                               endsolid
                               solid last facet
                               @""")
    let scene              = loadText(text.toSlice())
    let names:  [?] string = ["Upper solid case (v2)", "", "last facet"]
    let counts: [?] u64    = [2, 1, 1]
    Swag.require(scene.meshes.count == 3 and scene.nodes.count == 3 and scene.roots.count == 3)
    for name, index in names
    {
        Swag.require(scene.meshes[index].name == name and scene.nodes[index].name == name)
        Swag.require(scene.meshes[index].primitives[0].triangleCount() == counts[index])
        Swag.require(scene.meshes[index].primitives[0].indices[0] == 0)
        Swag.require(scene.nodes[index].mesh == index and scene.roots[index] == index)
    }

    // Several solids on one line, the last ones without `endsolid`.
    let line = loadText(withFacets("solid a @ endsolid a solid b @ solid c @").toSlice())
    Swag.require(line.meshes.count == 3 and line.meshes[1].name == "b" and line.meshes[2].name == "c")

    Swag.require(failure(text.toSlice(), {maxNodes: 2}).value() is Errors.OverflowError)
    Swag.require((expect Scene.decode(text.toSlice(), "part.stl", null, {maxNodes: 3})).nodes.count == 3)
}

// A name that is not UTF-8 reads as Latin-1.
#test
{
    var text: Array!{u8}
    text.add(cast(string, "solid pi"))
    text.add(0xE8)
    text.add(cast(string, "ce 1\n"))
    text.add(cast(string, FacetText))
    Swag.require(loadText(text.toSlice()).meshes[0].name == "pi\u00E8ce 1")
    Swag.require(loadText(withFacets("solid pi\u00E8ce\n@").toSlice()).meshes[0].name == "pi\u00E8ce")
}

// A facet normal that is absent, cut short or not a number gives way to the winding.
#test
{
    let normals: [?] string = ["", "normal", "normal 0 0", "normal nan nan nan", "normal -nan(ind) -nan(ind) -nan(ind)", "normal 1.#QNAN 0 inf", "normal 0 0 0", "normal 0 0 -1"]
    for normal in normals
    {
        let text  = Format.toString("solid s\nfacet %\nouter loop\nvertex 0 0 0\nvertex 1 0 0\nvertex 0 1e0 0\nendloop\nendfacet\nendsolid", normal)
        let scene = loadText(text.toSlice())
        Swag.require(scene.meshes[0].primitives[0].normals[2] == Vector3{0, 0, 1}, normal)
    }
}

// A facet with more than three vertices is cut inside its outline, and keeps its normal.
#test
{
    let scene     = loadText("solid arrow\nfacet normal 0 0.1 1\nouter loop\nvertex 0 0 0\nvertex 2 -2 0\nvertex 0 3 0\nvertex -2 -2 0\nendloop\nendfacet\nendsolid")
    let primitive = scene.meshes[0].primitives[0]
    Swag.require(primitive.positions.count == 6 and primitive.indices.count == 6)
    var area = 0_f32
    for first in 2
    {
        let a = primitive.positions[first * 3]
        let b = primitive.positions[first * 3 + 1]
        let c = primitive.positions[first * 3 + 2]
        area += (b - a).cross(c - a).z / 2
        Swag.require(primitive.normals[first * 3].y > 0.09)
    }

    Swag.require(Math.abs(area - 6) < 1e-4)
}

// Malformed text fails with the line of the fault, whatever ends the lines.
#test
{
    let cases: [?] { text, message: string } = [
        {"solid s\nfacet normal 0 0 1\nouter loop\nvertex 0 0 x\n",                                   "STL line 4 has an invalid coordinate \"x\""},
        {"solid s\rfacet normal 0 0 1\router loop\r\rvertex 0 0 nan\r",                               "STL line 5 has an invalid coordinate \"nan\""},
        {"solid s\r\nfacet normal 0 0 1\r\nouter loop\r\nvertex 0 1e39 0\r\n",                        "STL line 4 has an invalid coordinate \"1e39\""},
        {"solid s\nfacet\nouter loop\nvertex 0 0\nvertex 1 0 0\n",                                    "STL line 4 has a vertex with a missing coordinate"},
        {"solid s\nfacet\nouter loop\nvertex 0 0 0\nvertex 1 0 0\nendloop\nendfacet\n",               "STL line 7 ends a facet that has fewer than three vertices"},
        {"solid s\nfacet\nouter loop\nvertex 0 0 0\nendloop\nouter loop\n",                           "STL line 6 starts a second loop in a facet"},
        {"solid s\nfacet normal 0 0 1\nfacet normal 0 0 1\n",                                         "STL line 3 has \"facet\" before the end of a facet"},
        {"solid s\nvertex 0 0 0\n",                                                                   "STL line 2 has \"vertex\" outside a facet"},
        {"solid s\nfacet normal 0 0 1\nouter loop\nvertex 0 0 0\n",                                   "STL document ends inside a facet"},
        {"solid s\nfacet\nouter loop\nvertex 0 0 0\nvertex 1 0 0\nvertex 2 0 0\nendloop\nendfacet\n", "STL document contains no facets with an area"}]
    for sample in cases
    {
        requireInvalid(sample.text, sample.message)
    }
}

// The limits of the import hold for both encodings, over all the solids.
#test
{
    var file = BinaryStl.create()
    file.addTriangle()
    file.addTriangle()
    let text = withFacets("solid a @ endsolid solid b @")
    let limits: [?] ImportOptions = [{maxVertices: 5}, {maxIndices: 5}, {maxNodes: 0}, {maxInputBytes: 100}]
    for options in limits
    {
        Swag.require(failure(file.bytes.toSlice(), options).value() is Errors.OverflowError)
        Swag.require(failure(text.toSlice(), options).value() is Errors.OverflowError)
    }

    Swag.require(file.load({maxVertices: 6, maxIndices: 6, maxNodes: 1}).triangleCount() == 2)
}

// The content of a text STL selects the importer whatever its name; nothing else is claimed.
#test
{
    Swag.require((expect Scene.decode("Solid my part\r\n  facet normal 0 0 1 outer loop vertex 0 0 0 vertex 1 0 0 vertex 0 1 0 endloop endfacet", "part.obj")).triangleCount() == 1)

    var binary = BinaryStl.create("solid s\nfacet normal 0 0 1\n")
    binary.addTriangle()
    var error:    Swag.Error
    let contents: [4] [..] const u8 = ["solid ground\nfaces 1\n", "solids facet normal", "solid", binary.bytes.toSlice()]
    for content in contents
    {
        discard catch Scene.decode(content, "part.dat") into error
        Swag.require(error.value() is Errors.UnsupportedFormatError)
    }

    Swag.require(binary.load().triangleCount() == 1)
}

// Imports a triangle in each encoding, and returns how many fail with [[Prism.ImportCancelledError]].
func cancelledImports()->u32
{
    var file = BinaryStl.create()
    file.addTriangle()
    let contents: [2] [..] const u8 = [file.bytes.toSlice(), FacetText]
    var result = 0_u32
    for content in contents
    {
        var error: Swag.Error
        discard catch Scene.decode(content, "part.stl") into error
        if error.value() is ImportCancelledError
        {
            result += 1
        }
    }

    return result
}

// An import run by a cancelled task fails with `ImportCancelledError` in both encodings.
#test
{
    if not Swag.workerCount()
    {
        return
    }

    var started: Swag.AtomicFlag
    var task:    Swag.Task!{u32}
    task.submit(func|ref started|()->u32
    {
        discard started.raise()
        while not Swag.isCancelled()
        {
            Threading.Thread.sleep(1_ms)
        }

        return cancelledImports()
    })

    // A task cancelled before it starts would not run.
    var timer: Time.Stopwatch
    timer.start()
    while not started.isRaised() and timer.elapsedMilliseconds() < 60_000
    {
        Threading.Thread.sleep(1_ms)
    }

    let didStart = started.isRaised()
    task.cancel()
    Swag.require(didStart, "the importer cancellation worker did not start")
    Swag.require((expect task.take()) == 2)
}
