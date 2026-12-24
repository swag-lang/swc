#global internal

using Core

func fileStepTestFolder()->String
{
    let folder = Gui.Testing.tempFilePath("scope-steps-", "")
    expect Directory.create(folder)
    return folder
}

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
