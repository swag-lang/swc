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
    mtd impl format()->SceneFormat => {"Maya ASCII", ".ma"}

    mtd impl matches(head: [..] const u8)->bool
    {
        let text = Utf8.startsWith(head, "\uFEFF") ? head[3 until] : head
        return Utf8.startsWith(text, "//Maya ASCII")
    }

    mtd impl load(bytes: [..] const u8, _: maybe string, options: ImportOptions)->Scene fail
    {
        if bytes.count > options.maxInputBytes
        {
            fail limitError("Maya ASCII input exceeds the limit of % bytes", options.maxInputBytes)
        }

        if not .matches(bytes)
        {
            fail InvalidFormatError{"Maya ASCII input is missing its file signature"}
        }

        let offset   = Utf8.startsWith(bytes, "\uFEFF") ? 3_u64 : 0_u64
        var document = Document{reader: {text: cast(string, bytes), offset: offset}}
        try document.read()
        return try document.build(options)
    }
}
