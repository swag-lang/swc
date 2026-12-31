#global namespace ZBrush

using Core

const Signature = "GoZb 1.0 ZBrush GoZ Binary......"

func invalidError(format: string, values: ...)->Errors.InvalidFormatError
    where result from nothing
        => Errors.InvalidFormatError{Errors.mkString(Format.toString(format, values))}

func limitError(format: string, values: ...)->Errors.OverflowError
    where result from nothing
        => Errors.OverflowError{Errors.mkString(Format.toString(format, values))}

// Reads the sculpt mesh of a ZBrush GoZ transfer file, or the meshes of every file that a
// `GoZ_ObjectList.txt` names, which only `Scene.load` recognizes by that name.
struct Importer {}

impl ISceneImporter for Importer
{
    mtd impl format()->SceneFormat => {"ZBrush GoZ", ".goz"}

    mtd impl matches(head: [..] const u8)->bool
        => head.count >= Signature.count and head[until Signature.count] == cast([..] const u8, Signature)

    mtd impl load(bytes: [..] const u8, baseDirectory: maybe string, options: ImportOptions)->Scene fail
    {
        if bytes.count > options.maxInputBytes
        {
            fail limitError("GoZ input exceeds the limit of %", Format.byteSize(options.maxInputBytes))
        }

        if not options.maxNodes
        {
            fail limitError("GoZ scene exceeds the limit of % nodes", options.maxNodes)
        }

        if not .matches(bytes)
        {
            if isTransferList(options.documentPath)
            {
                if let directory = baseDirectory
                {
                    return try loadTransfer(bytes, directory, options)
                }
            }

            fail invalidError("GoZ file has an invalid binary header")
        }

        let document = try Document.read(bytes[Signature.count until])
        var builder  = MeshBuilder{document: ref document, options: options}
        return try builder.build(baseDirectory, bytes.count)
    }
}
