#global namespace Maya

using Core, Core.Errors

func invalidError(format: string, values: ...)->InvalidFormatError
    where result from nothing
        => InvalidFormatError{Errors.mkString(Format.toString(format, values))}

func limitError(format: string, values: ...)->OverflowError
    where result from nothing
        => OverflowError{Errors.mkString(Format.toString(format, values))}

struct Importer {}

impl ISceneImporter for Importer
{
    mtd impl format()->SceneFormat => {"Autodesk Maya", ".ma;.mb"}

    mtd impl matches(head: [..] const u8)->bool
    {
        let text = Utf8.startsWith(head, "\uFEFF") ? head[3 until] : head
        return Utf8.startsWith(text, "//Maya ASCII") or isBinary(head)
    }

    mtd impl load(bytes: [..] const u8, baseDirectory: maybe string, options: ImportOptions)->Scene fail
    {
        if bytes.count > options.maxInputBytes
        {
            fail limitError("Maya input exceeds the limit of %", Format.byteSize(options.maxInputBytes))
        }

        var document: Document
        document.references.start(baseDirectory, options.documentPath, options.maxInputBytes, bytes.count)
        if isBinary(bytes)
        {
            try readBinary(bytes, ref document)
        }
        else
        {
            let offset = Utf8.startsWith(bytes, "\uFEFF") ? 3_u64 : 0_u64
            if not Utf8.startsWith(bytes[offset until], "//Maya ASCII")
            {
                fail InvalidFormatError{"Maya input is missing its ASCII or binary file signature"}
            }

            document.reader = {text: cast(string, bytes), offset: offset}
            try document.read()
        }

        try document.generate(options)
        try document.tessellate(options)
        try document.prepareSkins(options)
        document.resolveTransforms()
        try document.expandDag(options)
        var scene = try document.build(options, baseDirectory, bytes.count + document.references.bytes)
        scene.generateTangents()
        try checkVertexBudget(ref scene, options)
        return scene
    }
}

// Tangent generation splits the vertices that two frames share, after the mesh builder has
// counted the vertices of each shape.
private func checkVertexBudget(scene: *const Scene, options: ImportOptions) fail
{
    let maxVertices = Math.min(options.maxVertices, Swag.U32.Max)
    var vertices: u64
    for ref mesh in scene.meshes
    {
        for ref primitive in mesh.primitives
        {
            vertices += primitive.positions.count
        }
    }

    if vertices > maxVertices
    {
        fail limitError("Maya scene exceeds the limit of % output vertices", maxVertices)
    }
}
