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
}

impl BinaryWriter
{
    func create(version = NarrowVersion, compress = false)->BinaryWriter
    {
        var result = BinaryWriter{version: version, compress: compress}
        result.addText("Kaydara FBX Binary  ")
        result.bytes.add([0_u8, 0x1A, 0])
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
            .bytes.add(cast(u8, (value >> cast(u32, index * 8)) & 0xFF))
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
            .bytes[at + index] = cast(u8, (value >> cast(u32, index * 8)) & 0xFF)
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
        if .compress
        {
            packed = try codec.compress(content)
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
func triangle(version: u32, compress: bool)->Array!{u8} fail
{
    var writer  = BinaryWriter.create(version, compress)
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

    // Both record sizes and both array encodings read the same.
    for version in [NarrowVersion, WideVersion]
    {
        for compress in [false, true]
        {
            let bytes = expect triangle(version, compress)
            let scene = expect Scene.decode(bytes.toSlice(), "part.fbx")
            requireTriangle(ref scene)
            Swag.require(scene.nodes[scene.nodes.count - 1].name == "Part")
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
    // Files older than version 7 and big-endian files are named as such.
    for version in [6100_u32, 6999, 8000]
    {
        requireUnsupported((expect triangle(version, false)).toSlice())
    }

    var big = expect triangle(NarrowVersion, false)
    big[22] = 1
    requireUnsupported(big.toSlice())

    var old = String.from(Ascii)
    old.replace("FBX 7.4.0", "FBX 6.1.0")
    old.replace("7400", "6100")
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
