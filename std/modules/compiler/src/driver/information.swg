#global #[Swag.StrictSafety]
#global internal
#global namespace Driver

using Core

// Shows where the compiler finds and keeps its files, without a source to compile.
struct Information
{
    #[Swag.View]
    options: *const Options
    #[Swag.View]
    writer:  *RecordWriter
}

impl Information
{
    mtd run()->s32
    {
        let options = .options
        var text    = Format.toString("Swag compiler %.%.%", CompilerVersion, CompilerRevision, CompilerBuildNum)
        text.append(versionStamp(CompilerStamp))
        text.append("\n")
        .addCompiler(ref text)
        .addInstallation(ref text)
        .addCaches(ref text)
        .addProject(ref text)
        .addEnvironment(ref text)
        if not options.isSilent
        {
            .writer.write(text)
        }

        return ExitCode.Success
    }

    private mtd const addCompiler(text: *String)
        where ends text.buffer
    {
        let options = .options
        text.append("Compiler:\n")
        let executable = options.compiler.length ? String.from(options.compiler.toString()) : String.from("(unknown)")
        appendField(text, "Executable", executable.toString())
        appendField(text, "Compiler build", #cfg)
        appendField(text, "Host OS", systemName(#os))
        appendField(text, "Host CPU", "x64")
        appendField(text, "Native target", Format.toString("% / x86_64", systemName(options.os)))
        appendField(text, "Build configurations", "devmode|release|release-safe")
        appendField(text, "Source files", ".swg (module source), .swgs (runnable script)")
        appendField(text, "Linker", "integrated; it needs no tool and no library of the system")
    }

    private mtd const addInstallation(text: *String)
    {
        let root = .options.root.toString()
        let base = root.count ? Path.combine(root, "std") : String{}
        text.append("Installation:\n")
        appendDirectoryField(text, "Resources", root)
        appendDirectoryField(text, "Runtime", inside(root, "runtime"))
        appendDirectoryField(text, "Standard library", base)
        appendDirectoryField(text, "Standard artifacts", inside(base, ".output"))
        appendDirectoryField(text, "Documentation", inside(root, "site"))
        appendDirectoryField(text, "Examples", inside(root, "examples"))
        appendDirectoryField(text, "Applications", inside(root, "apps"))
        appendField(text, "Library lookup", "from the directory of the compiler and those above, then from the current one, then SWAG_PATH")

        var names: String
        let paths = base.length ? modulePaths(Path.combine(base, "modules")) : Array!{String}{}
        for ref path in paths where File.exists(Path.combine(path.toString(), "module.swg"))
        {
            names.append(names.length ? ", " : "")
            names.append(Path.fileName(path.toString()) orelse "")
        }

        text.append("Standard modules:\n")
        appendField(text, "Source modules", names.length ? names : "(none found)")
        appendField(text, "Availability", "a program takes them in from their sources")
    }

    private mtd const addCaches(text: *String)
    {
        let root = .options.cacheDirectory.toString()
        text.append("Caches:\n")
        appendDirectoryField(text, "Scripts", root)
        appendDirectoryField(text, "Syntax of the modules", inside(root, "modules"))
        appendField(text, "Preview cleanup", Format.toString("% clean --cache --dry-run", compilerName(.options)))
    }

    private mtd const addProject(text: *String)
    {
        let options     = .options
        let isWorkspace = options.workspace.length != 0
        text.append("Project:\n")
        if not isWorkspace and options.module.isEmpty()
        {
            let name = compilerName(options)
            appendField(text, "Project folders", Format.toString("use % info --workspace <path> or % info --module <path>", name, name))
            return
        }

        let root = absolutePath(options.directory, isWorkspace ? options.workspace : options.module)
        appendDirectoryField(text, isWorkspace ? "Workspace" : "Module", root)
        if isWorkspace
        {
            appendDirectoryField(text, "Modules", Path.combine(root, "modules"))
        }

        // The files of a module alone go to the current directory.
        let output = isWorkspace ? Path.combine(root, ".output") : outputDirectoryOf(options)
        appendDirectoryField(text, "Build outputs", options.workspaceModule.length ? Path.combine(output, options.workspaceModule) : output)
    }

    private mtd const addEnvironment(text: *String)
    {
        text.append("Environment:\n")
        appendDirectoryField(text, "Current directory", .options.directory)
        appendDirectoryField(text, "Temporary directory", Env.getSpecialDirectory(.Temp).toString())
        for name in ["SWAG_PATH", "TEMP", "TMP"]
        {
            let value = Env.variable(name)
            appendField(text, name, value.length ? value : "(not set)")
        }
    }
}

// Returns what follows the version. A release has no state before its commit, and the value of a tag starts with no space.
func versionStamp(stamp: string)->String
{
    var text: String
    text.append(Utf8.startsWith(stamp, "(") ? " " : "")
    text.append(stamp)
    return text
}

// Returns the name of the compiler for the commands that a message shows.
func compilerName(options: *const Options)->String
{
    let name = Path.fileNameWithoutExtension(options.compiler.toString()) orelse ""
    return name.count ? name : "swc"
}

// Returns whether a name leads to a directory inside another one, and to no other place.
func isPlainName(name: string)->bool => Path.fileName(name) == name and name != "." and name != ".."

private func systemName(os: Swag.TargetOs)->string => os == .Windows ? "windows" : "linux"

// Returns the path of a directory inside another one, or nothing when this one is not known.
private func inside(directory, name: string)->String => directory.count ? Path.combine(directory, name) : String{}

private func appendDirectoryField(text: *String, label, path: string)
{
    if not path.count
    {
        appendField(text, label, "(not found)")
        return
    }

    appendField(text, label, String.join(path, Directory.exists(path) ? " [present]" : " [absent]"))
}
