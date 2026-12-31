#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Checks the work that large documents share between threads. Small ones stay on the calling
// thread, so each part of a large document is compared with the same part imported alone, or with
// values computed here.

const Tick = 46186158000_s64     // Units of time in one second.

// The objects and connections of a text document, one entry after another.
struct Document
{
    objects: String
    links:   String
}

impl Document
{
    mtd connect(child, parent: s64, property = "")
    {
        .links.append(property.count ? Format.toString("C: \"OP\",%,%, \"%\"\n", child, parent, property) :
                      Format.toString("C: \"OO\",%,%\n", child, parent))
    }

    // Adds element `name` with an array of the `count` numbers `text` holds.
    mtd addArray(name: string, count: u64, text: string)
    {
        .objects.append(Format.toString("%: *% {\na: ", name, count))
        .objects.append(text)
        .objects.append("\n}\n")
    }

    // Adds model `id` with geometry `id + 1`, which `end` closes.
    mtd beginMesh(id: s64)
    {
        .objects.append(Format.toString("Model: %, \"Model::M%\", \"Mesh\" {\n}\n", id, id))
        .objects.append(Format.toString("Geometry: %, \"Geometry::G%\", \"Mesh\" {\n", id + 1, id))
        .connect(id, 0)
        .connect(id + 1, id)
    }

    mtd end()
    {
        .objects.append("}\n")
    }

    mtd addMaterial(id, model: s64)
    {
        .objects.append(Format.toString("Material: %, \"Material::S%\", \"\" {\n}\n", id, id))
        .connect(id, model)
    }

    mtd const text()->String
    {
        var result = String.from("; FBX 7.4.0 project file\nObjects: {\n")
        result.append(.objects.toString())
        result.append("}\nConnections: {\n")
        result.append(.links.toString())
        result.append("}\n")
        return result
    }

    mtd const load(options: ImportOptions = {})->Scene fail
    {
        let text = .text()
        return try Scene.decode(cast([..] const u8, text.toString()), "large.fbx", null, options)
    }
}

// Appends `value` to the array `text` lists.
func addNumber!{T}(text: *String, value: T)
{
    if text.count
    {
        text.append(",")
    }

    text.append(Format.toString("%", value))
}

// A grid of squares with a normal per corner, two materials, and coordinates that part the squares
// along every eighth column.
struct Grid
{
    size:   u64     // Squares per side.
    height: s64     // Height of the points, to tell grids apart.
}

impl Grid
{
    // Returns the control point of `corner` of the square at column `x` and row `y`.
    mtd const pointOf(x, y, corner: u64)->u64
    {
        let right: u64 = corner == 1 or corner == 2 ? 1 : 0
        return (y + corner / 2) * (.size + 1) + x + right
    }

    mtd const positionOf(point: u64)->Vector3
    {
        let side = .size + 1
        return {cast(f32, point % side), cast(f32, point / side), cast(f32, .height) + (point % 3 ? 0 : 0.25)}
    }

    func normalOf(x, y: u64)->Vector3 => (x + y) % 5 ? {0, 0, 1} : {0, 1, 0}

    // Returns the coordinates that a corner names: one per point, then one per point again for the
    // squares that start a strip.
    mtd const texCoordOf(x, point: u64)->u64 => x % 8 ? point : point + (.size + 1) * (.size + 1)

    mtd const slotOf(x, y: u64)->u64 => (x + y * 3) % 2

    mtd const add(document: *Document, id: s64)
    {
        let points = (.size + 1) * (.size + 1)
        var vertices, texCoords:      String
        var polygons, normals, slots: String
        var texCoordIndices:          String
        for point in points
        {
            let position = .positionOf(point)
            addNumber(ref vertices, position.x)
            addNumber(ref vertices, position.y)
            addNumber(ref vertices, position.z)
        }

        for index in points * 2
        {
            addNumber(ref texCoords, cast(f64, index) / 8)
            addNumber(ref texCoords, 0.25_f64)
        }

        for y in .size
        {
            for x in .size
            {
                addNumber(ref slots, .slotOf(x, y))
                let normal = normalOf(x, y)
                for corner in 4_u64
                {
                    let point = .pointOf(x, y, corner)
                    addNumber(ref polygons, corner == 3 ? -cast(s64, point) - 1 : cast(s64, point))
                    addNumber(ref texCoordIndices, .texCoordOf(x, point))
                    addNumber(ref normals, normal.x)
                    addNumber(ref normals, normal.y)
                    addNumber(ref normals, normal.z)
                }
            }
        }

        let squares = .size * .size
        document.beginMesh(id)
        document.addArray("Vertices", points * 3, vertices)
        document.addArray("PolygonVertexIndex", squares * 4, polygons)
        document.objects.append("LayerElementNormal: 0 {\nMappingInformationType: \"ByPolygonVertex\"\nReferenceInformationType: \"Direct\"\n")
        document.addArray("Normals", squares * 12, normals)
        document.end()
        document.objects.append("LayerElementUV: 0 {\nName: \"map\"\nMappingInformationType: \"ByPolygonVertex\"\nReferenceInformationType: \"IndexToDirect\"\n")
        document.addArray("UV", points * 4, texCoords)
        document.addArray("UVIndex", squares * 4, texCoordIndices)
        document.end()
        document.objects.append("LayerElementMaterial: 0 {\nMappingInformationType: \"ByPolygon\"\nReferenceInformationType: \"IndexToDirect\"\n")
        document.addArray("Materials", squares, slots)
        document.end()
        document.end()
        document.addMaterial(id + 2, id)
        document.addMaterial(id + 3, id)
    }
}

// Requires `mesh` to hold the vertices of `grid`, numbered in the order the squares meet them.
func requireGrid(grid: Grid, mesh: *const Mesh)
{
    Swag.require(mesh.primitives.count == 2)
    for ref primitive, slot in mesh.primitives
    {
        var known: HashTable!{u64, u32}
        var first: u64
        for square in grid.size * grid.size
        {
            let x = square % grid.size
            let y = square / grid.size
            if grid.slotOf(x, y) != slot
            {
                continue
            }

            var corners: [4] u32
            for ref vertex, corner in corners
            {
                let point    = grid.pointOf(x, y, corner)
                let normal   = Grid.normalOf(x, y)
                let texCoord = grid.texCoordOf(x, point)
                let key      = texCoord * 2 + (normal.z == 1 ? 1_u64 : 0)
                if not known.contains(key)
                {
                    let index = known.count
                    known.add(key, cast(u32, index))
                    Swag.require(primitive.positions[index] == grid.positionOf(point))
                    Swag.require(primitive.normals[index] == normal)
                    Swag.require(primitive.texCoords(0)[index] == Vector2{cast(f32, texCoord) / 8, 0.75})
                }

                deref vertex = known[key]
            }

            // Both triangles of a square show its corners, each of them once at least.
            var isShown: [4] bool
            for index in primitive.indices.toSlice()[first until first + 6]
            {
                var isFound: bool
                for vertex, corner in corners where vertex == index
                {
                    isShown[corner] = true
                    isFound         = true
                }

                Swag.require(isFound)
            }

            Swag.require(isShown[0] and isShown[1] and isShown[2] and isShown[3])
            first += 6
        }

        Swag.require(primitive.indices.count == first)
        Swag.require(primitive.positions.count == known.count and primitive.normals.count == known.count)
    }
}

func requireSame(a, b: *const Mesh)
{
    Swag.require(a.primitives.count == b.primitives.count)
    for ref primitive, index in a.primitives
    {
        let other = ref b.primitives[index]
        Swag.require(primitive.positions.toSlice() == other.positions.toSlice())
        Swag.require(primitive.normals.toSlice() == other.normals.toSlice())
        Swag.require(primitive.texCoords(0) == other.texCoords(0))
        Swag.require(primitive.indices.toSlice() == other.indices.toSlice())
    }
}

func messageOf(document: *const Document, options: ImportOptions = {})->String
{
    discard catch document.load(options) as error
    {
        return String.from(Errors.message(error))
    }

    Swag.require(false)
    return {}
}

#test
{
    // One mesh whose arrays, corners and vertices are all cut in pieces.
    let grid = Grid{size: 150, height: 3}
    var document: Document
    grid.add(ref document, 10)
    let scene = expect document.load()
    Swag.require(scene.meshes.count == 1)
    requireGrid(grid, ref scene.meshes[0])
}

#test
{
    // Meshes built ahead are the same as alone, and come in the order of the models.
    const Count = 90_u64
    var document: Document
    for index in Count
    {
        (Grid{size: 8 + index % 7, height: cast(s64, index)}).add(ref document, cast(s64, index + 1) * 10)
    }

    let scene = expect document.load()
    Swag.require(scene.meshes.count == Count)
    var vertices: u64
    for ref mesh, index in scene.meshes
    {
        let grid = Grid{size: 8 + index % 7, height: cast(s64, index)}
        requireGrid(grid, mesh)
        for ref primitive in mesh.primitives
        {
            vertices += primitive.positions.count
        }

        var single: Document
        grid.add(ref single, 10)
        let alone = expect single.load()
        requireSame(mesh, ref alone.meshes[0])
    }

    // The meshes share one count of vertices, which is exact.
    let exact = expect document.load({maxVertices: vertices})
    Swag.require(exact.meshes.count == Count)
    let message = messageOf(ref document, {maxVertices: vertices - 1})
    Swag.require(Utf8.contains(message.toString(), "vertices"))
}

#test
{
    // Among several meshes to refuse, the first model names the error.
    var document: Document
    for index in 60_u64
    {
        let id = cast(s64, index + 1) * 10
        if index != 31 and index != 33
        {
            (Grid{size: 12, height: 1}).add(ref document, id)
            continue
        }

        document.beginMesh(id)
        document.addArray("Vertices", 9, index == 31 ? "0,0,0,1,0,0,0,first,0" : "0,0,0,1,0,0,0,second,0")
        document.addArray("PolygonVertexIndex", 3, "0,1,-3")
        document.end()
    }

    for _ in 5
    {
        let message = messageOf(ref document)
        Swag.require(Utf8.contains(message.toString(), "first"))
    }
}

// Returns a mesh with `count` triangles apart from each other, whose coordinate `at` is `token`.
func triangles(count: u64, tokens: [..] const string, places: [..] const u64)->Document
{
    var result: #returntype
    var vertices, polygons: String
    var next:   u64
    for index in count * 9
    {
        if next < places.count and places[next] == index
        {
            vertices.append(index ? "," : "")
            vertices.append(tokens[next])
            next += 1
            continue
        }

        let triangle = index / 9
        let place    = index % 9
        addNumber(ref vertices, place == 3 or place == 7 ? 1_u64 : place % 3 == 2 ? triangle : 0_u64)
    }

    for index in count * 3
    {
        addNumber(ref polygons, index % 3 == 2 ? -cast(s64, index) - 1 : cast(s64, index))
    }

    result.beginMesh(10)
    result.addArray("Vertices", count * 9, vertices)
    result.addArray("PolygonVertexIndex", count * 3, polygons)
    result.end()
    return result
}

#test
{
    // Whichever thread meets a bad number, the first one of the text is named.
    let bad = triangles(40_000, ["1.5.5", "2x"], [200_000, 350_000])
    for _ in 5
    {
        let message = messageOf(ref bad)
        Swag.require(Utf8.contains(message.toString(), "\"1.5.5\""))
    }

    // A count that the text does not hold is refused, one number away on either side.
    for declared in [359_999, 360_001]
    {
        var wrong = triangles(40_000, [], [])
        wrong.objects.replace("Vertices: *360000", Format.toString("Vertices: *%", declared).toString())
        let message = messageOf(ref wrong)
        Swag.require(Utf8.contains(message.toString(), "Vertices"))
    }
}

#test
{
    // Every spelling of a number reads as the closest one. The other coordinates keep the
    // points apart.
    const Tokens: [?] string = ["0.1", "-0.30000000000000004", "1e-3", "1E5", "1.25e+2", "-0", "-0.0", "00012.50",
                                "12345678901234567890", "0.12345678901234567890123", "9007199254740993", "99999999999999999999",
                                "3.4028234e38", "1e-45", "123456789.125e-20", "16777217", "8.5e0"]
    const Values: [?] f32 = [0.1, -0.3, 1.0e-3, 1.0e5, 125, 0, 0, 12.5,
                             1.2345679e19, 0.12345679, 9007199254740992, 1.0e20,
                             3.4028234e38, 1.0e-45, 1.2345679e-12, 16777216, 8.5]
    for token, index in Tokens
    {
        var document: Document
        document.beginMesh(10)
        document.addArray("Vertices", 9, Format.toString("%,0,0,%,1,0,%,0,1", token, token, token))
        document.addArray("PolygonVertexIndex", 3, "0,1,-3")
        document.end()
        let scene = expect document.load()
        for position in scene.meshes[0].primitives[0].positions
        {
            Swag.require(position.x == Values[index])
        }
    }
}

#test
{
    // Texts of any length are read whole, however they end in the blocks the reader takes.
    for padding in 70_u64
    {
        var spaces, lines: String
        for index in padding
        {
            spaces.append(" ")
            lines.append(index % 3 ? " " : "\n")
        }

        for layout in 6
        {
            var blanks: [3] String
            blanks[layout % 3] = layout < 3 ? spaces : lines
            var document: Document
            document.beginMesh(10)
            document.addArray("Vertices", 9, Format.toString("%0,0,0,2,%0,0,0,3,0%", blanks[0], blanks[1], blanks[2]))
            document.addArray("PolygonVertexIndex", 3, "0,1,-3")
            document.end()
            let scene     = expect document.load()
            let positions = ref scene.meshes[0].primitives[0].positions
            Swag.require(positions.count == 3 and
                         positions[1] == Vector3{2, 0, 0} and
                         positions[2] == Vector3{0, 3, 0})
        }

        // The lines of an array and of a quoted value count in later errors.
        var text = String.from("; FBX 7.4.0 project file\nObjects: {\n")
        text.append(Format.toString("Vertices: *1 {\na: 1%\n}\nComment: \"%\"\n+\n}\n", lines, lines))
        discard catch Scene.decode(cast([..] const u8, text.toString()), "bad.fbx") as error
        {
            let line = 7 + (padding + 2) / 3 * 2
            Swag.require(Utf8.contains(Errors.message(error), Format.toString("line % ", line).toString()))
            continue
        }

        Swag.require(false)
    }
}

#test
{
    // An index far outside a layer is refused like one just past its end.
    for index in ["3", "4611686018427387904", "9223372036854775807"]
    {
        var document: Document
        document.beginMesh(10)
        document.addArray("Vertices", 9, "0,0,0,1,0,0,0,1,0")
        document.addArray("PolygonVertexIndex", 3, "0,1,-3")
        document.objects.append("LayerElementUV: 0 {\nName: \"map\"\nMappingInformationType: \"ByPolygonVertex\"\nReferenceInformationType: \"IndexToDirect\"\n")
        document.addArray("UV", 6, "0,0,1,0,0,1")
        document.addArray("UVIndex", 3, Format.toString("0,1,%", index))
        document.end()
        document.end()
        let message = messageOf(ref document)
        Swag.require(Utf8.contains(message.toString(), Format.toString("refers to value % of 3", index).toString()))
    }
}

// Adds model `id`, which three curves of `keys` keys turn and three others move.
func addMovingModel(document: *Document, id: s64, keys: u64)
{
    document.objects.append(Format.toString("Model: %, \"Model::M%\", \"Mesh\" {\n}\n", id, id))
    document.connect(id, 0)
    for property, part in ["Lcl Rotation", "Lcl Translation"]
    {
        let node = id + 1 + cast(s64, part) * 4
        document.objects.append(Format.toString("AnimationCurveNode: %, \"AnimCurveNode::N\", \"\" {\n}\n", node))
        document.connect(node, 3)
        document.connect(node, id, property)
        for component, axis in ["d|X", "d|Y", "d|Z"]
        {
            var times, values: String
            for key in keys
            {
                // The curves of a rotation do not share their times.
                addNumber(ref times, cast(s64, key * 3 + (part ? 0 : axis)) * Tick / 90)
                addNumber(ref values, Math.sin(cast(f64, key * (axis + 1)) / 9 + cast(f64, id)) * 40)
            }

            let curve = node + 1 + cast(s64, axis)
            document.objects.append(Format.toString("AnimationCurve: %, \"AnimCurve::\", \"\" {\n", curve))
            document.addArray("KeyTime", keys, times)
            document.addArray("KeyValueFloat", keys, values)
            document.addArray("KeyAttrFlags", 1, id % 20 ? "4" : "264")
            document.addArray("KeyAttrDataFloat", 4, "0,0,0,0")
            document.addArray("KeyAttrRefCount", 1, Format.toString("%", keys))
            document.end()
            document.connect(curve, node, component)
        }
    }
}

// Returns `count` moving models from `first` on, in a clip that spans all their keys.
func movingModels(first, count, keys: u64)->Document
{
    var result: #returntype
    result.objects.append("Geometry: 1, \"Geometry::G\", \"Mesh\" {\nVertices: *9 {\na: 0,0,0,1,0,0,0,1,0\n}\nPolygonVertexIndex: *3 {\na: 0,1,-3\n}\n}\n")
    result.objects.append("AnimationStack: 2, \"AnimStack::Take\", \"\" {\n}\nAnimationLayer: 3, \"AnimLayer::L\", \"\" {\n}\n")
    result.connect(3, 2)
    for index in count
    {
        let id = cast(s64, first + index + 1) * 10
        addMovingModel(ref result, id, keys)
        result.connect(1, id)
    }

    return result
}

#test
{
    // Tracks baked together are the same as alone, and come in the order of the models.
    const Count = 40_u64
    const Keys  = 60_u64
    let together = expect (movingModels(0, Count, Keys)).load()
    let clip     = ref together.animations[0]
    Swag.require(clip.channels.count == Count * 2 and clip.samplers.count == Count * 2)
    for index in Count
    {
        let single = expect (movingModels(index, 1, Keys)).load()
        let alone  = ref single.animations[0]
        Swag.require(alone.channels.count == 2)
        for ref channel, part in alone.channels
        {
            let other = ref clip.channels[index * 2 + part]
            Swag.require(other.path == channel.path)
            Swag.require(together.nodes[other.target].name == single.nodes[channel.target].name)
            let a = ref alone.samplers[channel.sampler]
            let b = ref clip.samplers[other.sampler]
            Swag.require(a.times.count >= Keys)
            Swag.require(a.times.toSlice() == b.times.toSlice() and a.values.toSlice() == b.values.toSlice())
        }
    }
}

// Cancels the import of `document`, once it runs when `isRunning`, and requires it to stop as such.
func requireCancelled(document: *const Document, isRunning: bool)
{
    if not Swag.workerCount()
    {
        reportSkippedCase()
        return
    }

    var text = document.text()
    var started: Swag.AtomicFlag
    var task:    Swag.Task!{bool}
    task.submit(func|ref text, ref started, isRunning|()->bool
    {
        discard started.raise()
        while not isRunning and not Swag.isCancelled()
        {
            Threading.Thread.sleep(1_ms)
        }

        var error: Swag.Error
        discard catch Scene.decode(cast([..] const u8, text.toString()), "large.fbx") into error

        // The import may end before it is cancelled.
        return error.value() is ImportCancelledError or (isRunning and error.value() == null)
    })

    // The cancellation may reach the import at any of its steps, or after it: each is accepted.
    Threading.waitUntil("the import task starts", func|ref started|()->bool => started.isRaised())
    task.cancel()
    Swag.require(expect task.take())
}

#test
{
    let large = triangles(40_000, [], [])
    let clip  = movingModels(0, 40, 60)
    var meshes: Document
    for index in 70_s64
    {
        (Grid{size: 12, height: index}).add(ref meshes, (index + 1) * 10)
    }

    for isRunning in [false, true]
    {
        requireCancelled(ref large, isRunning)
        requireCancelled(ref meshes, isRunning)
        requireCancelled(ref clip, isRunning)
    }
}
