#global private

using Core, Core.Math

const NarrowVersion = 7400_u32
const WideVersion   = 7500_u32
const HeaderBytes   = 27_u64

// Writes the records of a binary document.
struct BinaryWriter
{
    bytes:    Array!{u8}
    version:  u32
    compress: bool
    big:      bool     // Whether numbers start with their high byte.
}

impl BinaryWriter
{
    func create(version = NarrowVersion, compress = false, big = false)->BinaryWriter
    {
        var result = BinaryWriter{version: version, compress: compress, big: big}
        result.addText("Kaydara FBX Binary  ")
        result.bytes.add([0_u8, 0x1A, cast(u8, big)])
        result.add32(version)
        return result
    }

    mtd addText(text: string)
    {
        .bytes.add(cast([..] const u8, text))
    }

    mtd addInteger(value: u64, size: u64)
    {
        for index in size
        {
            let place = .big ? size - 1 - index : index
            .bytes.add(cast(u8, (value >> cast(u32, place * 8)) & 0xFF))
        }
    }

    mtd add32(value: u32)
    {
        .addInteger(value, 4)
    }

    mtd const offsetSize()->u64 => .version >= WideVersion ? 8 : 4

    // Starts a record and returns where it is, for `endValues` and `end`.
    mtd begin(name: string)->u64
    {
        let start = .bytes.count
        .addInteger(1, .offsetSize())
        .addInteger(0, .offsetSize())
        .addInteger(0, .offsetSize())
        .bytes.add(cast(u8, name.count))
        .addText(name)
        return start
    }

    mtd patch(at, value: u64)
    {
        for index in .offsetSize()
        {
            let place = .big ? .offsetSize() - 1 - index : index
            .bytes[at + index] = cast(u8, (value >> cast(u32, place * 8)) & 0xFF)
        }
    }

    mtd endValues(start, count: u64)
    {
        let size = .offsetSize()
        let used = size * 3 + 1 + .bytes[start + size * 3]
        .patch(start + size, count)
        .patch(start + size * 2, .bytes.count - start - used)
    }

    // Ends a record, after the empty one that closes its children.
    mtd end(start: u64, hasChildren = true)
    {
        if hasChildren
        {
            .addEmpty()
        }

        .patch(start, .bytes.count)
    }

    mtd addEmpty()
    {
        for .offsetSize() * 3 + 1
        {
            .bytes.add(0)
        }
    }

    mtd addLong(value: s64)
    {
        .bytes.add('L')
        .addInteger(cast #bit(u64, value), 8)
    }

    mtd addReal(value: f64)
    {
        .bytes.add('D')
        .addInteger(cast #bit(u64, value), 8)
    }

    // Adds a letter as binary files store it, in one byte.
    mtd addLetter(value: u8)
    {
        .bytes.add('C')
        .bytes.add(value)
    }

    mtd addString(value: string)
    {
        .bytes.add('S')
        .add32(cast(u32, value.count))
        .addText(value)
    }

    // Adds an array of `count` numbers of type `letter`, compressed when the writer compresses.
    mtd addArray(letter: u8, count: u32, content: [..] const u8) fail
    {
        var codec:  Compress.ZLib
        var packed: Array!{u8}
        packed.add(content)
        if .big
        {
            let size = content.count / count
            for ref byte, index in packed
            {
                deref byte = content[index / size * size + size - 1 - index % size]
            }
        }

        if .compress
        {
            packed = try codec.compress(packed.toSlice())
        }

        .bytes.add(letter)
        .add32(count)
        .add32(.compress ? 1 : 0)
        .add32(cast(u32, packed.count))
        .bytes.add(packed.toSlice())
    }

    mtd addObject(name: string, id: s64, class: string)->u64
    {
        let start = .begin(name)
        .addLong(id)
        .addString("Part\0\x01Kind")
        .addString(class)
        .endValues(start, 3)
        return start
    }

    mtd addConnection(child, parent: s64)
    {
        let start = .begin("C")
        .addString("OO")
        .addLong(child)
        .addLong(parent)
        .endValues(start, 3)
        .end(start, hasChildren: false)
    }
}

// Writes one triangle placed by one model.
func triangle(version: u32, compress: bool, big = false)->Array!{u8} fail
{
    var writer  = BinaryWriter.create(version, compress, big)
    let objects = writer.begin("Objects")
    writer.endValues(objects, 0)

    let geometry        = writer.addObject("Geometry", 10, "Mesh")
    let points: [9] f64 = [0, 0, 0, 2, 0, 0, 0, 3, 0]
    let vertices        = writer.begin("Vertices")
    try writer.addArray('d', 9, Swag.makeSlice(cast(*const u8, ref points[0]), #sizeof(points)))
    writer.endValues(vertices, 1)
    writer.end(vertices, hasChildren: false)

    let corners: [3] s32 = [0, 1, -3]
    let polygons         = writer.begin("PolygonVertexIndex")
    try writer.addArray('i', 3, Swag.makeSlice(cast(*const u8, ref corners[0]), #sizeof(corners)))
    writer.endValues(polygons, 1)
    writer.end(polygons, hasChildren: false)
    writer.end(geometry)

    let model = writer.addObject("Model", 20, "Mesh")
    writer.end(model)
    writer.end(objects)

    let connections = writer.begin("Connections")
    writer.endValues(connections, 0)
    writer.addConnection(20, 0)
    writer.addConnection(10, 20)
    writer.end(connections)
    writer.addEmpty()
    return writer.bytes
}

func requireTriangle(scene: *const Scene)
{
    Swag.require(scene.meshes.count == 1 and scene.triangleCount() == 1)
    let positions = scene.meshes[0].primitives[0].positions
    Swag.require(positions.count == 3 and positions[1] == Vector3{2, 0, 0} and positions[2] == Vector3{0, 3, 0})
}

const Ascii = """
              ; FBX 7.4.0 project file
              FBXHeaderExtension:  {
                  FBXVersion: 7400
                  Flags: T, W
              }
              Objects:  {
                  Geometry: 10, "Geometry::Part", "Mesh" {
                      Vertices: *9 {
                          a: 0,0,0,2,0,0,
              0,3,0
                      }
                      PolygonVertexIndex: *3 {
                          a: 0,1,-3
                      }
                  }
                  Model: 20, "Model::Quoted &quot;name&quot;", "Mesh" {
                  }
              }
              Connections:  {
                  ;Geometry::Part, Model::Part
                  C: "OO",10,20
                  C: "OO",20,0
              }
              """

#test
{
    Swag.require(Scene.canLoad("model.FBX"))

    // Both record sizes, both array encodings and both byte orders read the same.
    for version in [NarrowVersion, WideVersion]
    {
        for layout in 4
        {
            let bytes = expect triangle(version, compress: layout % 2 == 1, big: layout >= 2)
            let scene = expect Scene.decode(bytes.toSlice(), "part.fbx")
            requireTriangle(ref scene)
            Swag.require(scene.nodes[scene.nodes.count - 1].name == "Part")
        }
    }
}

// Writes the triangle as version 6.1 does: known by name, inside its model, one value at a time,
// and moved by a take.
func namedTriangle(big: bool)->Array!{u8}
{
    const Name = "Part\0\x01Model"
    var writer  = BinaryWriter.create(6100, big: big)
    let objects = writer.begin("Objects")
    writer.endValues(objects, 0)
    let model = writer.begin("Model")
    writer.addString(Name)
    writer.addString("Mesh")
    writer.endValues(model, 2)
    let vertices = writer.begin("Vertices")
    for value in [0_f64, 0, 0, 2, 0, 0, 0, 3, 0]
    {
        writer.addReal(value)
    }

    writer.endValues(vertices, 9)
    writer.end(vertices, hasChildren: false)
    let polygons = writer.begin("PolygonVertexIndex")
    for value in [0_s64, 1, -3]
    {
        writer.addLong(value)
    }

    writer.endValues(polygons, 3)
    writer.end(polygons, hasChildren: false)
    writer.end(model)
    writer.end(objects)

    let connections = writer.begin("Connections")
    writer.endValues(connections, 0)
    let connection = writer.begin("Connect")
    writer.addString("OO")
    writer.addString(Name)
    writer.addString("Scene\0\x01Model")
    writer.endValues(connection, 3)
    writer.end(connection, hasChildren: false)
    writer.end(connections)

    let takes = writer.begin("Takes")
    writer.endValues(takes, 0)
    var starts: Array!{u64}
    for level in [["Take", "Walk"], ["Model", Name], ["Channel", "Transform"], ["Channel", "T"], ["Channel", "X"]]
    {
        starts.add(writer.begin(level[0]))
        writer.addString(level[1])
        writer.endValues(starts.back(), 1)
    }

    // Two keys: a straight segment from 1 to 5.
    let keys = writer.begin("Key")
    writer.addLong(0)
    writer.addReal(1)
    writer.addLetter('L')
    writer.addLong(46186158000)
    writer.addReal(5)
    writer.addLetter('L')
    writer.endValues(keys, 6)
    writer.end(keys, hasChildren: false)
    for start in reversed(starts.count)
    {
        writer.end(starts[start])
    }

    writer.end(takes)
    writer.addEmpty()
    return writer.bytes
}

#test
{
    // A binary file of version 6.1 stores each number and each letter as a value of its own.
    for big in [false, true]
    {
        let scene = expect Scene.decode(namedTriangle(big).toSlice(), "part.fbx")
        requireTriangle(ref scene)
        Swag.require(scene.nodes.count == 2 and scene.nodes[1].name == "Part")
        let clip = ref scene.animations[0]
        Swag.require(clip.name == "Walk" and clip.channels.count == 1 and clip.duration() == 1)
        var position: [3] f32
        sampleValues(ref clip.samplers[0], 0.5, position)
        Swag.require(position[0] == 3)
    }

    // Damaged ones fail or give a scene.
    let whole = namedTriangle(false)
    for index in HeaderBytes until whole.count
    {
        discard catch Scene.decode(whole.toSlice()[until index], "cut.fbx")
        for damage in [0_u8, 0x7F, 0xFF]
        {
            var bytes = whole
            bytes[index] = damage
            discard catch Scene.decode(bytes.toSlice(), "damaged.fbx")
        }
    }
}

#test
{
    // A comment, a leading comma and a byte-order mark are layout.
    let scene = expect Scene.decode(cast([..] const u8, Ascii), "part.fbx")
    requireTriangle(ref scene)
    Swag.require(scene.nodes[scene.nodes.count - 1].name == "Quoted \"name\"")

    var marked: Array!{u8}
    marked.add([0xEF_u8, 0xBB, 0xBF])
    marked.add(cast([..] const u8, Ascii))
    let second = expect Scene.decode(marked.toSlice(), "part.fbx")
    requireTriangle(ref second)

    var commas = String.from(Ascii)
    commas.replace("a: 0,1,-3", "a: ,0,1,-3")
    let third = expect Scene.decode(cast([..] const u8, commas.toString()), "part.fbx")
    requireTriangle(ref third)
}

func requireUnsupported(bytes: [..] const u8)
{
    var error: Swag.Error
    discard catch Scene.decode(bytes, "old.fbx") into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
}

func requireInvalid(bytes: [..] const u8)
{
    var error: Swag.Error
    discard catch Scene.decode(bytes, "bad.fbx") into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}

func requireLimit(bytes: [..] const u8)
{
    var error: Swag.Error
    discard catch Scene.decode(bytes, "deep.fbx") into error
    Swag.require(error.value() is Errors.OverflowError)
}

#test
{
    // Files older than version 6 are named as such.
    for version in [5800_u32, 5999, 8000]
    {
        requireUnsupported((expect triangle(version, false)).toSlice())
    }

    var old = String.from(Ascii)
    old.replace("FBX 7.4.0", "FBX 5.8.0")
    old.replace("7400", "5800")
    requireUnsupported(cast([..] const u8, old.toString()))
}

#test
{
    // Every truncation and every damaged byte either fails or gives a scene.
    for compress in [false, true]
    {
        let whole = expect triangle(NarrowVersion, compress)
        for count in whole.count
        {
            discard catch Scene.decode(whole.toSlice()[until count], "cut.fbx")
        }

        for index in HeaderBytes until whole.count
        {
            for damage in [0_u8, 0x7F, 0xFF]
            {
                var bytes = whole
                bytes[index] = damage
                discard catch Scene.decode(bytes.toSlice(), "damaged.fbx")
            }
        }
    }

    let text = cast([..] const u8, Ascii)
    for count in text.count
    {
        discard catch Scene.decode(text[until count], "cut.fbx")
    }
}

// Writes a mesh whose vertices declare `count` numbers over the compressed `content`.
func declaring(count: u32, content: [..] const u8)->Array!{u8} fail
{
    var writer  = BinaryWriter.create(NarrowVersion, true)
    let objects = writer.begin("Objects")
    writer.endValues(objects, 0)
    let geometry = writer.addObject("Geometry", 10, "Mesh")
    let vertices = writer.begin("Vertices")
    try writer.addArray('d', count, content)
    writer.endValues(vertices, 1)
    writer.end(vertices, hasChildren: false)
    writer.end(geometry)
    let model = writer.addObject("Model", 20, "Mesh")
    writer.end(model)
    writer.end(objects)
    let connections = writer.begin("Connections")
    writer.endValues(connections, 0)
    writer.addConnection(10, 20)
    writer.end(connections)
    return writer.bytes
}

#test
{
    // An array inflates to exactly the size it declares, never past it.
    var zeros: Array!{u8}
    zeros.resize(1024 * 1024)
    requireInvalid((expect declaring(3, zeros.toSlice())).toSlice())
    requireInvalid((expect declaring(300_000, zeros.toSlice())).toSlice())
    requireLimit((expect declaring(0xFFFF_FFFF, zeros.toSlice())).toSlice())
}

#test
{
    // Nesting is bounded in both containers.
    var writer = BinaryWriter.create()
    var starts: Array!{u64}
    for 200
    {
        let start = writer.begin("Nested")
        writer.endValues(start, 0)
        starts.add(start)
    }

    for index in reversed(starts.count)
    {
        writer.end(starts[index])
    }

    requireLimit(writer.bytes.toSlice())
    var text = String.from("; FBX 7.4.0 project file\n")
    for 100000
    {
        text.append("Nested: {\n")
    }

    requireLimit(cast([..] const u8, text.toString()))
}

// An import run by a cancelled task fails with `ImportCancelledError`.
#test
{
    if not Swag.workerCount()
    {
        return
    }

    var bytes = expect triangle(WideVersion, true)
    var task: Swag.Task!{bool}
    task.submit(func|ref bytes|()->bool
    {
        while not Swag.isCancelled()
        {
            Threading.Thread.sleep(1_ms)
        }

        var error: Swag.Error
        discard catch Scene.decode(bytes.toSlice(), "part.fbx") into error
        return error.value() is ImportCancelledError
    })

    task.cancel()
    Swag.require(expect task.take())
}

// Writes `count` triangles that share no point, with numbers of the types `real` and `integer`.
// `checksumAt` receives where the packed coordinates end.
func separateTriangles(writer: *BinaryWriter, count: u32, real, integer: u8, checksumAt: *u64) fail
{
    // Lists the bytes of numbers of a type, low byte first.
    func addAs(bytes: *Array!{u8}, value: s64, letter: u8)
    {
        let bits: u64 = letter == 'd' ? cast #bit(u64, cast(f64, value)) :
                        letter == 'f' ? cast #bit(u32, cast(f32, value)) :
                        cast #bit(u64, value)
        for index in letter == 'd' or letter == 'l' ? 8 : 4
        {
            bytes.add(cast(u8, (bits >> cast(u32, index * 8)) & 0xFF))
        }
    }

    var points, corners: Array!{u8}
    for index in cast(s64, count) * 9
    {
        let place = index % 9
        addAs(ref points, place == 3 or place == 7 ? 1 : place % 3 == 2 ? index / 9 : 0, real)
    }

    for index in cast(s64, count) * 3
    {
        addAs(ref corners, index % 3 == 2 ? -index - 1 : index, integer)
    }

    let objects = writer.begin("Objects")
    writer.endValues(objects, 0)
    let geometry = writer.addObject("Geometry", 10, "Mesh")
    let vertices = writer.begin("Vertices")
    try writer.addArray(real, count * 9, points.toSlice())
    deref checksumAt = writer.bytes.count
    writer.endValues(vertices, 1)
    writer.end(vertices, hasChildren: false)
    let polygons = writer.begin("PolygonVertexIndex")
    try writer.addArray(integer, count * 3, corners.toSlice())
    writer.endValues(polygons, 1)
    writer.end(polygons, hasChildren: false)
    writer.end(geometry)
    let model = writer.addObject("Model", 20, "Mesh")
    writer.end(model)
    writer.end(objects)
    let connections = writer.begin("Connections")
    writer.endValues(connections, 0)
    writer.addConnection(20, 0)
    writer.addConnection(10, 20)
    writer.end(connections)
    writer.addEmpty()
}

#test
{
    // Arrays of every type, order and encoding read the same, from a few numbers up to those that
    // are inflated in chunks, whose ends cut numbers in two.
    for count in [1_u32, 5, 12_000]
    {
        for layout in 16
        {
            var writer = BinaryWriter.create(NarrowVersion, compress: layout % 2 == 1, big: layout % 4 >= 2)
            var end: u64
            expect separateTriangles(ref writer, count, layout % 8 >= 4 ? 'f'_u8 : 'd'_u8, layout >= 8 ? 'l'_u8 : 'i'_u8, ref end)
            let scene     = expect Scene.decode(writer.bytes.toSlice(), "part.fbx")
            let primitive = ref scene.meshes[0].primitives[0]
            Swag.require(primitive.positions.count == cast(u64, count) * 3 and primitive.indices.count == primitive.positions.count)
            for position, index in primitive.positions
            {
                Swag.require(deref position == Vector3{index % 3 == 1 ? 1 : 0, index % 3 == 2 ? 1 : 0, cast(f32, index / 3)})
                Swag.require(primitive.indices[index] == index)
            }
        }
    }
}

#test
{
    // A large array is refused when its checksum or its last bytes are wrong.
    var writer = BinaryWriter.create(NarrowVersion, true)
    var end: u64
    expect separateTriangles(ref writer, 12_000, 'd', 'i', ref end)
    for offset in 1_u64 to 12
    {
        var bytes = writer.bytes
        bytes[end - offset] ^= 0x55
        requireInvalid(bytes.toSlice())
    }
}

#test
{
    // Integers that no double holds are read exactly, in both byte orders.
    const Far = 9007199254740993_s64
    let indices = [0_s64, Far, -3]
    let points  = [0_f64, 0, 0, 1, 0, 0, 0, 1, 0]
    for big in [false, true]
    {
        var writer  = BinaryWriter.create(big: big)
        let objects = writer.begin("Objects")
        writer.endValues(objects, 0)
        let geometry = writer.addObject("Geometry", 10, "Mesh")
        let vertices = writer.begin("Vertices")
        expect writer.addArray('d', 9, Swag.makeSlice(cast(*const u8, ref points[0]), #sizeof(points)))
        writer.endValues(vertices, 1)
        writer.end(vertices, hasChildren: false)
        let polygons = writer.begin("PolygonVertexIndex")
        expect writer.addArray('l', 3, Swag.makeSlice(cast(*const u8, ref indices[0]), #sizeof(indices)))
        writer.endValues(polygons, 1)
        writer.end(polygons, hasChildren: false)
        writer.end(geometry)
        let model = writer.addObject("Model", 20, "Mesh")
        writer.end(model)
        writer.end(objects)
        let connections = writer.begin("Connections")
        writer.endValues(connections, 0)
        writer.addConnection(20, 0)
        writer.addConnection(10, 20)
        writer.end(connections)
        writer.addEmpty()
        discard catch Scene.decode(writer.bytes.toSlice(), "far.fbx") as error
        {
            Swag.require(Utf8.contains(Errors.message(error), "9007199254740993"))
            continue
        }

        Swag.require(false)
    }
}
