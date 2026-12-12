#global if #command == Swag.CompilerCommand.Test
#global internal

using Core

// Returns a path in the temporary directory that no other test run uses, prefixed with `name`.
func makeTestPath(name: string)->String
{
    let tempDir = Env.getSpecialDirectory(Env.SpecialDirectory.Temp)
    Swag.require(not tempDir.isEmpty(), "missing temp directory")

    var fileName: String = "swag_assets_"
    fileName += name
    fileName += "_"
    fileName += Guid64.random().toString()
    return Path.combine(tempDir.toString(), fileName.toString())
}
