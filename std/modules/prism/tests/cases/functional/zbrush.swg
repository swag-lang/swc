#global private

using Core, Core.Math

struct Writer
{
    bytes: Array!{u8}
}

impl Writer
{
    mtd word(value: u32)
    {
        let little = Math.nativeToLittleEndian(value)
        .bytes.add(Swag.makeSlice(cast(*const u8, ref little), #sizeof(u32)))
    }

    mtd chunk(tag, count, size: u32)
    {
        .word(tag)
        .word(size + 16)
        .word(count)
        .word(0)
    }

    mtd floats(values: [..] const f32)
    {
        for value in values
        {
            .word(cast #bit(u32, value))
        }
    }

    func sculpt(lastVertex = 4_u32, cornerV = 0.875_f32, paintCount = 5_u32)->Writer
    {
        var result: #returntype
        result.bytes.add("GoZb 1.0 ZBrush GoZ Binary......")
        result.chunk(1, 1, 16)
        result.bytes.add("GoZMesh_Sculpt\0\0")

        // Optional blocks can precede the face and vertex blocks.
        result.chunk(25001, 2, 64)
        result.floats([0.25, 0.125, 1, 0, 0.5, 0.5, 0, 1])
        result.floats([0.75, cornerV, 0.5, 0.5, 0, 1, 0, 0])

        result.chunk(35001, paintCount, 20)
        result.bytes.add([64_u8, 128, 255, 0])
        for 4
        {
            result.word(0)
        }

        // A sculpt mask is a length-delimited block and has no Prism representation.
        result.chunk(30002, 5, 10)
        result.bytes.add([255_u8, 255, 255, 255, 255, 255, 255, 255, 255, 255])

        result.chunk(10001, 5, 60)
        result.floats([0, 0, 0, 1, 0, 0, 1, 1, 0, 0, 1, 0, -1, 1, 0])

        result.chunk(20001, 2, 32)
        for index in [0_u32, 1, 2, 3, 0, 2, lastVertex, Swag.U32.Max]
        {
            result.word(index)
        }

        for 4
        {
            result.word(0)
        }

        return result
    }
}

#test
{
    let writer = Writer.sculpt()
    let scene  = expect Scene.decode(writer.bytes.toSlice(), "")
    Swag.require(Scene.canLoad("model.GoZ"))
    Swag.require(scene.nodes.count == 1 and scene.meshes.count == 1 and scene.roots.toSlice() == [0_u32])
    Swag.require(scene.nodes[0].name == "Sculpt" and scene.meshes[0].name == "Sculpt")
    let mesh = ref scene.meshes[0].primitives[0]
    Swag.require(mesh.indices.toSlice() == [0_u32, 1, 2, 0, 2, 3, 5, 2, 4])
    Swag.require(mesh.positions.count == 6 and mesh.positions[0] == mesh.positions[5])
    Swag.require(mesh.texCoords()[0] == Vector2{0.25, 0.125})
    Swag.require(mesh.texCoords()[5] == Vector2{0.75, 0.875})
    Swag.require(mesh.normals[0] == Vector3.UnitZ and mesh.normals[5] == Vector3.UnitZ)
    let paint = mesh.colors[0]
    Swag.require(paint.x == 1 and Math.abs(paint.y - 0.216) < 0.001 and paint.w == 1)
    Swag.require(mesh.colors[5] == paint)
}

func requireInvalid(bytes: [..] const u8, location = #callerlocation)
{
    var error: Swag.Error
    discard catch Scene.decode(bytes, "mesh.goz") into error
    Swag.require(error.value() is Errors.InvalidFormatError, "malformed GoZ", location)
}

#test
{
    let good  = Writer.sculpt()
    let bytes = good.bytes.toSlice()
    requireInvalid(bytes[until 31])
    requireInvalid(bytes[until bytes.count - 1])
    requireInvalid(Writer.sculpt(lastVertex: 5).bytes.toSlice())
    requireInvalid(Writer.sculpt(cornerV: Swag.F32.Inf).bytes.toSlice())
    requireInvalid(Writer.sculpt(paintCount: 6).bytes.toSlice())

    let limits = [ImportOptions{maxInputBytes: bytes.count - 1},
                  ImportOptions{maxNodes: 0},
                  ImportOptions{maxIndices: 8},
                  ImportOptions{maxVertices: 5}]
    for options in limits
    {
        var error: Swag.Error
        discard catch Scene.decode(bytes, "mesh.goz", options: options) into error
        Swag.require(error.value() is Errors.OverflowError)
    }
}
