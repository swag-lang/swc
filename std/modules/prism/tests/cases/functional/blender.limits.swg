#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A Blender file holding only its SDNA: one `int`, and one structure named `Thing` whose single
// field carries `fieldName`.
func dnaOnlyFile(fieldName: string)->Array!{u8}
{
    func name(bytes: *Array!{u8}, text: string)
    {
        bytes.add(text)
        bytes.add(0_u8)
    }

    func word(bytes: *Array!{u8}, value: u64, size: u64)
    {
        for index in size
        {
            bytes.add(cast(u8, value >> (index * 8) & 0xFF))
        }
    }

    func align(bytes: *Array!{u8})
    {
        while bytes.count % 4 != 0
        {
            bytes.add(0_u8)
        }
    }

    var dna: Array!{u8}
    dna.add("SDNANAME")
    word(ref dna, 1, 4)
    name(ref dna, fieldName)
    align(ref dna)
    dna.add("TYPE")
    word(ref dna, 2, 4)
    name(ref dna, "int")
    name(ref dna, "Thing")
    align(ref dna)
    dna.add("TLEN")
    word(ref dna, 4, 2)
    word(ref dna, 4, 2)
    dna.add("STRC")
    word(ref dna, 1, 4)
    for value in [1_u64, 1, 0, 0]
    {
        word(ref dna, value, 2)
    }

    var file: Array!{u8}
    file.add("BLENDER-v302")
    for code, index in ["DNA1", "ENDB"]
    {
        file.add(code)
        word(ref file, index == 0 ? dna.count : 0, 4)
        word(ref file, 0, 8)
        word(ref file, 0, 4)
        word(ref file, 1, 4)
        if index == 0
        {
            file.add(dna.toSlice())
        }
    }

    return file
}

// A structure copies the name of each of its fields, so names have a bound of their own.
#test
{
    var name: String
    for _ in 256
    {
        name += "n"
    }

    let longest = dnaOnlyFile(name)
    requireError(try Scene.decode(longest.toSlice(), "names.blend"), Errors.UnsupportedFormatError)

    name += "n"
    let tooLong = dnaOnlyFile(name)
    requireError(try Scene.decode(tooLong.toSlice(), "names.blend"), Errors.OverflowError)
}

func riggedDocumentBytes()->Array!{u8}
{
    let bytes = expect File.readAllBytes(testFixturePath("rigged-action-5.3.blend"))
    return expect Compress.Zstd.decompress(bytes.toSlice(), 4 * 1024 * 1024)
}

func structureIndex(document: *const Blender.Document, name: string)->u64
{
    for ref structure, index in document.schema.structures where structure.name == name
    {
        return index
    }

    Swag.require(false, name)
    return 0
}

// The fixture keeps the weights of each vertex apart. Pointing every vertex at one block multiplies
// what the file stores by the number of vertices.
#test
{
    var bytes = riggedDocumentBytes()
    var document = Blender.Document{reader: {bytes: bytes.toSlice()}}
    expect document.read()

    // The file uses the large block header, and its end marker is one empty block.
    let headerSize = 32_u64
    let shared     = 0x7FFF_FFFF_0000_u64
    let weights    = bytes.count / 8
    let item       = structureIndex(ref document, "MDeformWeight")
    var vertices: u64
    for ref block in document.blocks where block.structure < document.schema.structures.count
    {
        if document.schema.structures[block.structure].name != "MDeformVert"
        {
            continue
        }

        for index in block.count
        {
            let record  = expect document.record(deref block, "MDeformVert", index)
            let address = record.offset + (expect document.field(record, "dw")).offset
            let count   = record.offset + (expect document.field(record, "totweight")).offset
            Math.writeLittleEndian!{u64}(bytes.toSlice(), address, shared)
            Math.writeLittleEndian!{u32}(bytes.toSlice(), count, cast(u32, weights))
            vertices += 1
        }
    }

    Swag.require(vertices > 2)
    var patched: Array!{u8}
    patched.add(bytes[until bytes.count - headerSize])

    let start = patched.count
    patched.add("DATA")
    patched.resize(start + headerSize + weights * 8)
    Math.writeLittleEndian!{u32}(patched.toSlice(), start + 4, cast(u32, item))
    Math.writeLittleEndian!{u64}(patched.toSlice(), start + 8, shared)
    Math.writeLittleEndian!{u64}(patched.toSlice(), start + 16, weights * 8)
    Math.writeLittleEndian!{u64}(patched.toSlice(), start + 24, weights)
    patched.add(bytes[bytes.count - headerSize until])

    requireError(try Scene.decode(patched.toSlice(), "shared-weights.blend"), Errors.OverflowError)
}

// Objects that share a mesh read its weights once each, within one budget for the whole import.
#test
{
    let bytes = riggedDocumentBytes()
    var document = Blender.Document{reader: {bytes: bytes.toSlice()}}
    expect document.read()

    var rig: Blender.ArmatureRig
    rig.groups.add("Root", 0)
    rig.groups.add("Tip \"hinge\"", 1)
    var checked = false
    for ref block in document.blocks where block.code == Blender.blockCode("OB")
    {
        let object  = expect document.record(deref block, "Object")
        let address = expect document.pointerIf(object, "data")
        let data    = document.blockAt(address)
        if not data or data.code != Blender.blockCode("ME")
        {
            continue
        }

        let mesh     = expect document.record(deref data, "Mesh")
        let points   = expect document.count(mesh, "verts_num", "totvert")
        var elements = 0_u64
        let weights  = expect document.rigWeights(mesh, object, points, ref rig, ref elements)
        if weights.influences.isEmpty()
        {
            continue
        }

        Swag.require(elements > points)
        var spent = Blender.maxDeformElements() - elements + 1
        requireError(try document.rigWeights(mesh, object, points, ref rig, ref spent), Errors.OverflowError)
        checked = true
    }

    Swag.require(checked)
}
