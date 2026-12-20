#global internal

using Swag, Core

// Returns the path of a fixture in this module's test data.
//
// Resolving it from the source location keeps a focused run working from every worktree and
// current directory.
func guiTestFixturePath(name: string)->String
{
    let extension = Path.extension(name) orelse ""
    Swag.require(extension.count > 1)
    return Path.combine(testSourceRoot(#curlocation), "fixtures", String.toLower(extension[1 to]), name)
}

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
