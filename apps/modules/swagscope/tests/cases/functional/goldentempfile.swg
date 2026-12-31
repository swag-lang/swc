#global #[Swag.StrictSafety]
#global private

using Core

#test
{
    const Name = "two readings.txt"
    let first = goldenTempFile(Name)
    defer discardIsolatedScopeFixture(first)
    let second = goldenTempFile(Name)
    defer discardIsolatedScopeFixture(second)

    let firstFolder  = unwrap Path.directoryName(first)
    let secondFolder = unwrap Path.directoryName(second)
    Swag.require(firstFolder != secondFolder)
    Swag.require(Path.fileName(first) == Name)
    Swag.require(Path.fileName(second) == Name)
    discard expect File.writeAllText(first, "First reading")
    discard expect File.writeAllText(second, "Second reading")

    discardIsolatedScopeFixture(first)
    Swag.require(not Directory.exists(firstFolder))
    Swag.require(File.exists(second))
}
