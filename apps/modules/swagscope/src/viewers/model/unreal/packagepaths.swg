#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Errors

struct ProjectMounts
{
    game:            String
    pluginDirectory: String
    plugins:         HashTable!{String, String}
    scanned:         bool
    engineScanned:   bool
    engine:          String
}

impl ProjectMounts
{
    func open(folder: string, project: bool)->ProjectMounts fail
    {
        var result: ProjectMounts
        if project
        {
            let content = Path.combine(folder, "Content")
            result.game = Directory.exists(content) ? content : String.from(folder)
            result.pluginDirectory = Path.combine(folder, "Plugins")
            return #move result
        }

        result.game = findContentRoot(folder)
        if not isContentDirectory(result.game)
        {
            return #move result
        }

        let parent = Path.directoryName(result.game) orelse "."
        result.pluginDirectory = Path.combine(parent, "Plugins")
        let descriptors = catch Directory.enumerate(parent, {wantDirectories: false, matchExtension: ".uplugin"})
        {
            return #move result
        }

        if not descriptors.isEmpty()
        {
            for descriptor in descriptors
            {
                let name = Path.fileNameWithoutExtension(descriptor.fullName) orelse ""
                result.plugins[String.from(name)] = result.game
            }

            var ancestor = String.from(parent)
            while not ancestor.isEmpty()
            {
                try checkCancellation()
                let next = Path.directoryName(ancestor) orelse ""
                if next == ancestor
                {
                    break
                }

                if Latin1.compare(Path.fileName(ancestor) orelse "", "Plugins", ignoreCase: true) == 0
                {
                    let projectContent = Path.combine(next, "Content")
                    let projects       = catch Directory.enumerate(next, {wantDirectories: false, matchExtension: ".uproject"}) orelse Array!{File.FileInfo}{}
                    if not projects.isEmpty() or Directory.exists(projectContent)
                    {
                        result.game = #move projectContent
                        result.pluginDirectory = #move ancestor
                        break
                    }
                }

                ancestor = String.from(next)
            }
        }

        return #move result
    }

    mtd engineContent()->string
        where ends .engine
    {
        if not .engineScanned
        {
            .engineScanned = true
            .engine = Env.variable("SWAGSCOPE_UNREAL_ENGINE_CONTENT")
            #static if #os == Swag.TargetOs.Windows
            {
                for variable in ["ProgramFiles", "USERPROFILE"] where .engine.isEmpty()
                {
                    .engine = catch installedEngineContent(.game, Env.variable(variable)) orelse String{}
                }
            }
        }

        return .engine.toString()
    }

    mtd readPlugins() fail
        where ends .plugins
        where ends .engine
    {
        if .scanned
        {
            return
        }

        .scanned = true
        var pending: Array!{String}
        if not .pluginDirectory.isEmpty() and Directory.exists(.pluginDirectory)
        {
            pending.add(.pluginDirectory)
        }

        let engine = .engineContent()
        if engine.count
        {
            let root = try Path.absolute(engine)
            if let parent = Path.directoryName(root)
            {
                let plugins = Path.combine(parent, "Plugins")
                if Directory.exists(plugins)
                {
                    pending.add(plugins)
                }
            }
        }
        while not pending.isEmpty()
        {
            try checkCancellation()
            let directory = pending.popBack()
            let entries = catch Directory.enumerate(directory, {skipAttributes: .Hidden | .ReparsePoint}) { continue }
            var found = false
            for entry in entries where not entry.isDirectory() and Path.hasExtension(entry.fullName, ".uplugin")
            {
                found = true
                let content = Path.combine(directory, "Content")
                if Directory.exists(content)
                {
                    let name = Path.fileNameWithoutExtension(entry.fullName) orelse ""
                    if let prior = .plugins.tryFind(name)
                    {
                        if not Path.equals(prior.value, content)
                        {
                            prior.value.clear()
                        }
                    }
                    else
                    {
                        .plugins[String.from(name)] = #move content
                    }
                }
            }

            if not found
            {
                for entry in entries where entry.isDirectory()
                {
                    pending.add(entry.fullName)
                }
            }
        }
    }
}

func findContentRoot(folder: string)->String
{
    var current = String.from(folder)
    while not current.isEmpty()
    {
        if isContentDirectory(current)
        {
            return #move current
        }

        let parent = Path.directoryName(current) orelse ""
        if not parent.count or parent == current
        {
            break
        }

        current = String.from(parent)
    }

    return String.from(folder)
}

private func isContentDirectory(path: string)->bool
{
    return Latin1.compare(Path.fileName(path) orelse "", "Content", ignoreCase: true) == 0
}

// Identifies references which can name editor packages in a content mount.
func isContentReference(path: string)->bool
{
    return Utf8.startsWith(path, "/") and not Utf8.startsWith(path, "/Script/") and
           not Utf8.startsWith(path, "/Temp/") and not Utf8.startsWith(path, "/Memory/")
}

// Maps a long package name to the project's Content or to a local content mount.
func projectAsset(mounts: *ProjectMounts, asset: string, extension = "uasset")->String fail
    where ends mounts.plugins
    where ends mounts.engine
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

    let file = Format.toString("%.%", relative, extension)
    switch mount
    {
    case "Game": return Path.combine(mounts.game, file)
    case "Engine":
        let engine = mounts.engineContent()
        if engine.count
        {
            return Path.combine(try Path.absolute(engine), file)
        }
    default:
        if not mounts.pluginDirectory.isEmpty()
        {
            let plugin = Path.combine(mounts.pluginDirectory, mount)
            if File.exists(Path.combine(plugin, Format.toString("%.uplugin", mount)))
            {
                return Path.combine(plugin, "Content", file)
            }
        }

        try mounts.readPlugins()
        if let location = mounts.plugins.tryFind(mount)
        {
            if location.value.isEmpty()
            {
                fail InvalidFormatError{Errors.mkString(Format.toString("More than one local Unreal plugin provides the /% content mount.", mount))}
            }

            return Path.combine(location.value, file)
        }
    }

    fail UnsupportedFormatError{Errors.mkString(Format.toString("Unreal content mount /% is unavailable for %.", mount, asset))}
}

func loadMountedAsset(mounts: *ProjectMounts, asset: string)->Package fail
    where ends mounts.engine
    where ends mounts.plugins
{
    return try loadAssetFile(mounts, try projectAsset(mounts, asset))
}

func loadAssetFile(mounts: *ProjectMounts, file: string)->Package fail
    where ends mounts.engine
    where ends mounts.plugins
{
    var package = try Package.load(file)
    var visited: Array!{String}
    for _ in 16
    {
        let target = try package.assetRedirect()
        if target.isEmpty()
        {
            return #move package
        }

        try checkCancellation()
        visited.add(package.path)
        let next = try projectAsset(mounts, target)
        for previous in visited where previous == next
        {
            fail InvalidFormatError{Errors.mkString(Format.toString("Cyclic Unreal asset redirect to %.", target))}
        }

        package = try Package.load(next)
    }

    fail UnsupportedFormatError{"The Unreal asset redirect chain exceeds the supported depth."}
}

private func isMountCharacter(char: u8)->bool
{
    return (char >= 'a'_u8 and char <= 'z'_u8) or (char >= 'A'_u8 and char <= 'Z'_u8) or
           (char >= '0'_u8 and char <= '9'_u8) or char == '_'_u8 or char == '-'_u8
}

// Prefer the map the editor opens, then the playable default. Only resolve
// mounted package references, never arbitrary file names from the project.
func projectStartupMap(mounts: *ProjectMounts)->String fail
    where ends mounts.engine
    where ends mounts.plugins
{
    let parent = Path.directoryName(mounts.game) orelse ""
    let config = Path.combine(parent, "Config/DefaultEngine.ini")
    let bytes = catch File.readAllBytes(config, 4 * 1024 * 1024) { return {} }
    var settings = false
    var editor, game: String
    for raw in Tokenize.split(cast(string, bytes.toSlice()), '\n'_u8)
    {
        let line = Latin1.trim(raw)
        if Utf8.startsWith(line, "[")
        {
            settings = Latin1.compare(line, "[/Script/EngineSettings.GameMapsSettings]", ignoreCase: true) == 0
            continue
        }

        if not settings
        {
            continue
        }

        let fields = Tokenize.split(line, '='_u8)
        if fields.count != 2
        {
            continue
        }

        let key = Latin1.trim(fields[0])
        var asset = Latin1.trim(fields[1])
        if asset.count >= 2 and asset[0] == '"'_u8 and asset[asset.count - 1] == '"'_u8
        {
            asset = asset[1 until asset.count - 1]
        }

        let suffix = Utf8.indexOf(asset, '.'_rune)
        if suffix != Swag.U64.Max
        {
            asset = asset[until suffix]
        }

        if Latin1.compare(key, "EditorStartupMap", ignoreCase: true) == 0
        {
            editor = String.from(asset)
        }
        else if Latin1.compare(key, "GameDefaultMap", ignoreCase: true) == 0
        {
            game = String.from(asset)
        }
    }

    for candidate in [editor, game] where not candidate.isEmpty()
    {
        try checkCancellation()
        let path = catch projectAsset(mounts, candidate.toString(), extension: "umap") { continue }
        if File.exists(path)
        {
            return path
        }
    }

    return {}
}
