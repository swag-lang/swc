#global internal
#global namespace Driver

using Core

// Holds the modules of a command, each one after those that it imports from the same workspace.
struct ModuleSet
{
    modules: Array!{ModuleSetup}
    order:   Array!{u32}     // Indices of the modules to compile
}

impl ModuleSet
{
    // Finds the modules that the options select, and returns whether they can be compiled.
    mtd load(options: *const Options, writer: *RecordWriter)->bool
    {
        let errors = writer.errorCount
        if options.module.length
        {
            let path = absolutePath(options.directory, options.module)
            if not Directory.exists(path)
            {
                writer.error("cmd_err_invalid_folder", Format.toString("cannot use folder '%': path does not exist", displayPath(options.directory, path)))
                return false
            }

            .modules.add(ModuleSetup{})
            discard .modules[0].load(path, options, writer)
            .order.add(0)
            return writer.errorCount == errors
        }

        let workspace = absolutePath(options.directory, options.workspace)
        let shown     = displayPath(options.directory, workspace)
        let directory = Path.combine(workspace, "modules")
        if not Directory.exists(directory)
        {
            writer.error("cmd_err_workspace_modules_missing", Format.toString("workspace '%' is missing the required 'modules' directory", shown))
            return false
        }

        let paths = modulePaths(directory)
        .modules.resize(paths.count)
        for i in paths.count
        {
            let path = paths[i].toString()
            .modules[i].name      = Path.fileName(path)
            .modules[i].directory = path
            if not File.exists(Path.combine(path, "module.swg"))
            {
                writer.error("cmd_err_workspace_module_file_missing", Format.toString("workspace module '%' is missing 'module.swg'", displayPath(options.directory, path)))
            }
        }

        if writer.errorCount != errors
        {
            return false
        }

        return .select(options, writer) and writer.errorCount == errors
    }

    // Reads the wanted modules and those that they import, and puts them in order.
    private mtd select(options: *const Options, writer: *RecordWriter)->bool
    {
        var states: Array!{ModuleState}
        states.resize(.modules.count)
        var isFound: bool
        for ref module, i in .modules
        {
            if not options.workspaceModule.length or module.name == options.workspaceModule
            {
                isFound = true
                if not .visit(cast(u32, i), ref states, options, writer)
                {
                    return false
                }
            }
        }

        if not isFound and options.workspaceModule.length
        {
            writer.error("cmd_err_workspace_requested_module_missing", Format.toString("workspace '%' does not contain module '%'", options.workspace, options.workspaceModule))
        }

        return isFound
    }

    private mtd visit(index: u32, states: *Array!{ModuleState}, options: *const Options, writer: *RecordWriter)->bool
    {
        switch states[index]
        {
        case .Done:
            return true

        case .Open:
            writer.error("cmd_err_workspace_dependency_cycle", Format.toString("workspace dependency cycle detected involving module '%'", .modules[index].name))
            return false

        case .Unread:
            break
        }

        states[index] = .Open
        let path = .modules[index].directory
        discard .modules[index].load(path, options, writer)
        for i in .modules[index].imports.count
        {
            let name = .modules[index].imports[i].name
            for ref other, at in .modules where .modules[index].imports[i].location.isEmpty() and other.name == name
            {
                if not .visit(cast(u32, at), states, options, writer)
                {
                    return false
                }

                break
            }
        }

        states[index] = .Done
        .order.add(index)
        return true
    }
}

private enum ModuleState: u8
{
    Unread
    Open     // Its imports are being read
    Done
}

// Lists the directories of the modules of a workspace, in the order of their names.
private func modulePaths(directory: string)->Array!{String}
{
    var result: #returntype
    let entries = catch Directory.enumerateDirectories(directory)
    {
        return result
    }

    for ref entry in entries
    {
        if not Utf8.startsWith(cast([..] const u8, Path.fileName(entry.fullName) orelse "."), ".")
        {
            result.add(entry.fullName)
        }
    }

    result.sort(func(a, b) => Utf8.compare(a, b))
    return result
}
