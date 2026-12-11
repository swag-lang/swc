#global if #command == Swag.CompilerCommand.Test
#global internal

using Core, Core.Math

// Tolerance of the floating-point comparisons of the tests.
const Tolerance = 0.0001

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

// Requires `actual` to equal `expected` within [[Tolerance]].
func requireVector(actual, expected: Vector3)
{
    Swag.require(actual.isEqualEpsilon(expected, Tolerance))
}

// Requires every element of `actual` to equal that of `expected` within `tolerance`.
func requireMatrix(actual, expected: Matrix4x4, tolerance: f32 = cast(f32, Tolerance))
{
    for row in 4
    {
        for column in 4
        {
            Swag.require(Math.abs(actual.m[row, column] - expected.m[row, column]) <= tolerance)
        }
    }
}

// Returns the message of the failure that decoding `bytes` from memory reports.
func decodeBytesFailure(bytes: [..] const u8, options: ImportOptions = {}, baseDirectory: maybe string = null)->String
{
    var error: Swag.Error
    discard catch Scene.decode(bytes, "", baseDirectory, options) into error
    Swag.require(error.value() != null)
    return Errors.message(error.value())
}

// Returns the message of the failure that decoding the glTF document `json` reports.
func decodeFailure(json: string, options: ImportOptions = {}, baseDirectory: maybe string = null)->String
{
    return decodeBytesFailure(json, options, baseDirectory)
}
