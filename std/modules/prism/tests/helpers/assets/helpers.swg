#global #[Swag.StrictSafety]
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

// Returns deterministic noise for tests that need incompressible data.
func testNoiseBytes(count: u64, seed: u32)->Array!{u8}
{
    var result: #returntype
    result.resize(count)
    var state = seed * #wrap 2654435761 + #wrap 1
    for i in count
    {
        state     = state * #wrap 1664525 + #wrap 1013904223
        result[i] = cast(u8, state >> 24)
    }

    return result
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
