#global internal

using Core

func fileStepTestFolder()->String => privateReadingFolder("scope-steps-")

func fileStepText(folder, name, text: string)->String
{
    let path = Path.combine(folder, name)
    discard expect File.writeAllText(path, text)
    return path
}

func fileStepFixture(folder, name, fixture: string)->String
{
    let path  = Path.combine(folder, name)
    let bytes = expect File.readAllBytes(scopeTestFixturePath(fixture))
    expect File.writeAllBytes(path, bytes.toSlice())
    return path
}
