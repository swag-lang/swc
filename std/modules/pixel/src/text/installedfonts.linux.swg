#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux

using Core

internal const InstalledFallbackFamilies: [5] string = [
    "DejaVu Sans", "Liberation Sans", "Noto Sans", "Noto Sans Symbols2", "Noto Color Emoji"]

internal func linuxFontDirectories(userHome, dataHome: string)->Array!{String}
{
    var result: #returntype
    result.add("/usr/local/share/fonts")
    result.add("/usr/share/fonts")
    if Path.isValidPathName(dataHome) and Path.isRooted(dataHome)
    {
        let path = Path.combine(dataHome, "fonts")
        if not result.contains(path)
        {
            result.add(path)
        }
    }

    if Path.isValidPathName(userHome) and Path.isRooted(userHome)
    {
        let path = Path.combine(userHome, ".fonts")
        if not result.contains(path)
        {
            result.add(path)
        }
    }

    return result
}

// Lists the files of the conventional font directories. Nothing gives their names without reading them.
internal func installedFontFiles()->Array!{InstalledFontFile}
{
    var result: #returntype
    let directories = linuxFontDirectories(Env.variable("HOME"), Env.realSpecialDirectory(.UserAppData))
    for ref directory in directories
    {
        let files = catch fontFilesIn(directory.toString()) orelse {}
        for ref file in files
        {
            result.add({path: deref file})
        }
    }

    return result
}

// Fontconfig aliases are not resolved.
internal func installedFontSubstitute(_: string)->String => {}
