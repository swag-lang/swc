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
func testDataPath(fileName: string, loc = #callerlocation)->String
{
    let path = Path.combine(testSourceRoot(loc), "datas", fileName)
    Swag.require(File.exists(path))
    return path
}
