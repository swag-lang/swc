#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

// Where a Windows shortcut leads, how it opens it and where it was made, in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("lnk/field-notes.lnk"), true, "viewer.shortcut.windows.paper", 960, 860)
}

// A desktop entry with its actions, in Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("desktop/survey-reader.desktop"), false, "viewer.shortcut.desktop.encre", 960, 640)
}
