#global internal
#global namespace Viewers.Model.Unreal

using Core

private struct ProjectVersion
{
    #[Serialization.Key("EngineAssociation")]
    association: String
}

private struct InstalledVersion
{
    #[Serialization.Key("MajorVersion")]
    major: u32
    #[Serialization.Key("MinorVersion")]
    minor: u32
}

// Derive directory names only from the canonical numeric association. A custom
// build identifier or ambiguous project needs the explicit engine mount.
func installedEngineContent(game, base: string)->String fail
{
    if not base.count or not game.count
    {
        return {}
    }

    let parent = Path.directoryName(game) orelse ""
    if not parent.count
    {
        return {}
    }

    let projects = try Directory.enumerate(parent, {wantDirectories: false, matchExtension: ".uproject"})
    if projects.count != 1
    {
        return {}
    }

    let source = try File.readAllBytes(projects[0].fullName, 4 * 1024 * 1024)
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    let project = try decoder.readAll!{ProjectVersion}(source.toSlice())
    defer Memory.delete(project)
    let version = project.association.toString()
    let dot = Utf8.indexOf(version, '.'_rune)
    if dot == Swag.U64.Max or not dot or dot + 1 >= version.count
    {
        return {}
    }

    let major = try StrConv.toU32(version[until dot])
    let minor = try StrConv.toU32(version[dot + 1 to])
    if not major or Format.toString("%.%", major, minor) != version
    {
        return {}
    }

    let root = Path.combine(base, "Epic Games", Format.toString("UE_%.%", major, minor), "Engine")
    let content = Path.combine(root, "Content")
    if not Directory.exists(content)
    {
        return {}
    }

    let metadata = try File.readAllBytes(Path.combine(root, "Build", "Build.version"), 4 * 1024 * 1024)
    var reader: Serialization.Decoder!{Serialization.Read.Json}
    let installed = try reader.readAll!{InstalledVersion}(metadata.toSlice())
    defer Memory.delete(installed)
    if installed.major == major and installed.minor == minor
    {
        return content
    }

    return {}
}
