#global #[Swag.StrictSafety]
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

// Returns the place of the displayed file among the files F8 walks, such as "2/3".
func fileOrdinal(window: *ViewerWindow)->String
{
    let sequence = window.fileSequence()
    return sequence.displayed == Swag.U64.Max ? "" : Format.toString("%/%", sequence.displayed + 1, sequence.files.count)
}

func canStep(window: *ViewerWindow, delta: s32)->bool => window.fileSequence().canStep(delta)
