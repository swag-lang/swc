#global if #command == Swag.CompilerCommand.Test
#global internal

using Core

// Returns the module's test root for test cases stored under cases/<type>.
func testSourceRoot(loc: Swag.SourceCodeLocation = #callerlocation)->String
{
    var directory = Path.directoryName(loc.fileName)
    while directory != null
    {
        if Path.fileName(directory) == "cases" or Path.fileName(directory) == "helpers"
        {
            return unwrap Path.directoryName(directory)
        }

        directory = Path.directoryName(directory)
    }

    Swag.require(false, "test source is outside cases or helpers")
    return ""
}

// Returns the path of the fixture `fileName` under the test data directory.
func testFixturePath(fileName: string, loc = #callerlocation)->String
{
    let extension = Path.extension(fileName) orelse ""
    Swag.require(extension.count > 1)
    let fixtureRoot   = Path.combine(testSourceRoot(loc), "fixtures")
    let extensionRoot = Path.combine(fixtureRoot, String.toLower(extension[1 to]))
    let path          = Path.combine(extensionRoot, fileName)
    Swag.require(File.exists(path))
    return path
}

// Reads the SPIR-V words of the compiled fixture `fileName`.
func loadFixtureWords(fileName: string)->Array!{u32}
{
    return expect Shader.wordsFromBytes(expect File.readAllBytes(testFixturePath(fileName)).toSlice())
}

// Returns an empty directory for the test `name` under the temporary directory.
func emptyTestDirectory(name: string)->String
{
    let root   = Path.combine(Env.getSpecialDirectory(Env.SpecialDirectory.Temp).toString(), "swag-shader-tests")
    let folder = Path.combine(root, Format.toString("%-%", name, Env.Process.currentProcessId()))
    if Directory.exists(folder)
    {
        expect Directory.delete(folder, recurse: true)
    }

    expect Directory.create(folder, recurse: true)
    return folder
}
