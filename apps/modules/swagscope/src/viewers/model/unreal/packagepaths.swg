#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Errors

// Identifies references which can name editor packages in a content mount.
func isContentReference(path: string)->bool
{
    return Utf8.startsWith(path, "/") and not Utf8.startsWith(path, "/Script/") and
           not Utf8.startsWith(path, "/Temp/") and not Utf8.startsWith(path, "/Memory/")
}

// Maps a long package name to the project's Content or to a local content mount.
func projectAsset(root, asset: string)->String fail
{
    let separator = Utf8.indexOf(asset, '/'_rune, 1)
    if not isContentReference(asset) or separator == Swag.U64.Max or separator <= 1 or separator + 1 == asset.count
    {
        fail UnsupportedFormatError{"The Unreal reference does not name a content package."}
    }

    let mount = asset[1 until separator]
    let relative = asset[separator + 1 to]
    for char in mount where not isMountCharacter(char)
    {
        fail InvalidFormatError{"Invalid Unreal content mount."}
    }

    for part in Tokenize.split(relative, "/", removeEmpty: false)
    {
        if not part.count or Utf8.endsWith(part, ".") or Utf8.endsWith(part, " ")
        {
            fail InvalidFormatError{"Invalid Unreal asset path."}
        }

        for char in part where char < 32 or Utf8.contains("\\:*?\"<>|", char)
        {
            fail InvalidFormatError{"Invalid Unreal asset path."}
        }
    }

    let file = Format.toString("%.uasset", relative)
    switch mount
    {
    case "Game": return Path.combine(root, file)
    case "Engine":
        let engine = Env.variable("SWAGSCOPE_UNREAL_ENGINE_CONTENT")
        if not engine.isEmpty()
        {
            return Path.combine(try Path.absolute(engine), file)
        }
    default:
        if Latin1.compare(Path.fileName(root) orelse "", "Content", ignoreCase: true) == 0
        {
            let parent = Path.directoryName(root) orelse "."
            let plugin = Path.combine(parent, "Plugins", mount)
            if File.exists(Path.combine(plugin, Format.toString("%.uplugin", mount)))
            {
                return Path.combine(plugin, "Content", file)
            }
        }
    }

    fail UnsupportedFormatError{Errors.mkString(Format.toString("Unreal content mount /% is unavailable for %.", mount, asset))}
}

private func isMountCharacter(char: u8)->bool
{
    return (char >= 'a'_u8 and char <= 'z'_u8) or (char >= 'A'_u8 and char <= 'Z'_u8) or
           (char >= '0'_u8 and char <= '9'_u8) or char == '_'_u8 or char == '-'_u8
}
