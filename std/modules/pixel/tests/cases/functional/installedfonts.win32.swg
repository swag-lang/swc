#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Windows
#global private

using Core

// Registry values name the faces of a file, whose path can be relative to the font directory.
#test
{
    var files: Array!{InstalledFontFile}
    addInstalledFontFile(ref files, "Cambria & Cambria Math (TrueType)", "cambria.ttc", "C:\\Windows\\Fonts")
    addInstalledFontFile(ref files, "@Mine (TrueType)", "D:\\user\\mine.ttc", "C:\\Windows\\Fonts")
    addInstalledFontFile(ref files, "Mine (TrueType)", "d:\\USER\\mine.ttc", "C:\\Windows\\Fonts")
    addInstalledFontFile(ref files, "Mono Mine (TrueType)", "D:\\user\\mine.ttc", "C:\\Windows\\Fonts")
    Swag.require(files.count == 2)
    Swag.require(files[0].path == Path.combine("C:\\Windows\\Fonts", "cambria.ttc"))
    Swag.require(files[0].title == "Cambria & Cambria Math", files[0].title.toString())
    Swag.require(files[1].path == "D:\\user\\mine.ttc" and files[1].title == "Mine & Mono Mine")
}
