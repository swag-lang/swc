#global #[Swag.StrictSafety]
#global internal

using Swag, Core

func chainPath(extension: string)->String => audioRunTempPath("ogg-chained", extension)

// Writes the named fixtures one after the other as a chained file.
func writeChain(names: [..] const string, path: string) fail
{
    var bytes: Array!{u8}
    for name in names
    {
        bytes.add((try File.readAllBytes(audioGetTestFixturePath(name))).toSlice())
    }

    try File.writeAllBytes(path, bytes.toSlice())
}
