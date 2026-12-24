#global internal
#global namespace Driver

using Core

private const HelloSource = """\
                               #main
                               {
                                   Swag.print("Hello, world!\\n")
                               }
                               """

private const SetupSource = """\
                               #run
                               {
                                   let itf = Swag.compiler()
                                   let cfg = unwrap itf.getBuildCfg()
                                   cfg.backendKind = .Executable
                               }
                               """

// Writes the first sources of a script or of a module, which run as they are.
//
// Nothing that exists is changed: it is an error.
struct ProjectMaker
{
    options: *const Options
    writer:  *RecordWriter
}

impl ProjectMaker
{
    mtd run()->s32
    {
        let isMade = .options.project == .Script ? .makeScript() : .makeModule()
        return isMade ? ExitCode.Success : ExitCode.CommandError
    }

    private mtd makeScript()->bool
    {
        let shown = scriptName(.options)
        if String.toLower(Path.extension(shown) orelse "") != ".swgs"
        {
            .writer.error("cmd_err_new_script_extension", Format.toString("script path '%' needs the '.swgs' extension", shown))
            return false
        }

        let path = absolutePath(.options.directory, shown)
        if not .isFree(path) or
           not .makeDirectory(Path.directoryName(path) orelse "") or
           not .write(path, HelloSource)
        {
            return false
        }

        let place = displayPath(.options.directory, path)
        var text  = String.from("Created:\n")
        appendField(ref text, "Script", place)
        appendField(ref text, "Run", String.join(compilerName(.options).toString(), " ", quoted(place).toString()))
        .finish(ref text)
        return true
    }

    private mtd makeModule()->bool
    {
        let name = .options.projectName.toString()
        if not isModuleName(name)
        {
            .writer.error("cmd_err_new_module_name_invalid", Format.toString("module name '%' needs to be a Swag identifier", name))
            return false
        }

        let workspace = absolutePath(.options.directory, .options.workspace.length ? .options.workspace.toString() : name)
        let module    = Path.combine(workspace, "modules", name)
        let source    = Path.combine(module, "src")
        if not .isFree(module) or not .makeDirectory(source)
        {
            return false
        }

        if not .write(Path.combine(module, "module.swg"), SetupSource) or not .write(Path.combine(source, "main.swg"), HelloSource)
        {
            // Half a module would keep the next try from making it.
            discard catch Directory.delete(module, recurse: true)
            return false
        }

        let place = displayPath(.options.directory, workspace)
        var text  = String.from("Created:\n")
        appendField(ref text, "Workspace", place)
        appendField(ref text, "Module", displayPath(.options.directory, module))
        appendField(ref text, "Run", Format.toString("% run --workspace % --workspace-module %", compilerName(.options), quoted(place), name))
        .finish(ref text)
        return true
    }

    private mtd finish(text: *String)
    {
        appendField(text, "Learn", Format.toString("% help", compilerName(.options)))
        .writer.write(deref text)
    }

    private mtd isFree(path: string)->bool
    {
        if File.exists(path) or Directory.exists(path)
        {
            .writer.error("cmd_err_new_target_exists", Format.toString("cannot create '%': the path already exists", displayPath(.options.directory, path)))
            return false
        }

        return true
    }

    private mtd makeDirectory(path: string)->bool
    {
        if not Directory.exists(path)
        {
            catch Directory.create(path, recurse: true)
            {
                .writer.error("cmd_err_new_directory_create_failed", Format.toString("cannot create directory '%': the system refuses it", displayPath(.options.directory, path)))
                return false
            }
        }

        return true
    }

    private mtd write(path, text: string)->bool
    {
        catch File.writeAllText(path, text)
        {
            .writer.error("cmd_err_new_file_write_failed", Format.toString("cannot write starter file '%': the system refuses it", displayPath(.options.directory, path)))
            return false
        }

        return true
    }
}

// Returns the path of the script that `new` writes, as the options give it.
func scriptName(options: *const Options)->String
{
    let name = options.projectName.length ? options.projectName.toString() : "hello"
    return Path.hasExtension(name) ? String.from(name) : String.join(name, ".swgs")
}

private func isModuleName(name: string)->bool
{
    for c, i in name
    {
        if not Latin1.isLetter(c) and c != '_' and (i == 0 or c < '0' or c > '9')
        {
            return false
        }
    }

    return name.count != 0
}

// Returns a path as a command line takes it.
private func quoted(path: string)->String
{
    return Utf8.contains(cast([..] const u8, path), " ") ? Format.toString("\"%\"", path) : path
}
