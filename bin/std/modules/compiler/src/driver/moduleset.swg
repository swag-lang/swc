#global internal
#global namespace Driver

using Core

// Holds the modules of a command, with those that they import.
struct ModuleSet
{
    modules: Array!{ModuleSetup}
    order:   Array!{u32}        // Indices of the modules to compile, each one after those that it imports
    missing: Array!{String}     // Files that would have given another module to an import
}

impl ModuleSet
{
    // Finds the modules that the options select, and returns whether they can be compiled.
    mtd load(options: *const Options, writer: *RecordWriter)->bool
    {
        let errors = writer.errorCount
        if options.script.length
        {
            let path = absolutePath(options.directory, options.script)
            .modules.add(ModuleSetup{name: Path.fileNameWithoutExtension(path), directory: path, isScript: true})
            var states: Array!{ModuleState}
            .order.add(0)
            return .visit(0, ref states, options, writer) and writer.errorCount == errors
        }

        if options.module.length
        {
            let path = absolutePath(options.directory, options.module)
            if not Directory.exists(path)
            {
                writer.error("cmd_err_invalid_folder", Format.toString("cannot use folder '%': path does not exist", displayPath(options.directory, path)))
                return false
            }

            .addModule(path, false)
            var states: Array!{ModuleState}
            if not .visit(0, ref states, options, writer)
            {
                return false
            }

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

        for path in modulePaths(directory)
        {
            .addModule(path.toString(), false)
            if not File.exists(Path.combine(path.toString(), "module.swg"))
            {
                writer.error("cmd_err_workspace_module_file_missing", Format.toString("workspace module '%' is missing 'module.swg'", displayPath(options.directory, path.toString())))
            }
        }

        if writer.errorCount != errors
        {
            return false
        }

        return .select(options, writer) and writer.errorCount == errors
    }

    // Returns the modules that a module needs, itself left out, each one after those that it needs.
    mtd const closureOf(index: u32)->Array!{u32}
    {
        var result: #returntype
        .appendClosure(ref result, index)
        result.removeBack()
        return result
    }

    private mtd const appendClosure(result: *Array!{u32}, index: u32)
    {
        for other in .modules[index].dependencies where Slice.findLinear(result.toSlice(), other) == Swag.U64.Max
        {
            .appendClosure(result, other)
        }

        result.add(index)
    }

    // Finds the interfaces that the options add to sources which are no module.
    mtd loadInterfaces(options: *const Options, writer: *RecordWriter)->bool
    {
        let errors = writer.errorCount
        var states: Array!{ModuleState}
        .modules.add(ModuleSetup{isScript: true})
        for other in .interfacesOf(options, writer)
        {
            .modules[0].dependencies.add(other)
            if not .visit(other, ref states, options, writer)
            {
                return false
            }
        }

        .order.add(0)
        return writer.errorCount == errors
    }

    // Lists the interfaces that the options add to each module, by a name or by a file.
    private mtd interfacesOf(options: *const Options, writer: *RecordWriter)->Array!{u32}
    {
        var result: #returntype
        let outputs = Path.combine(options.root, "std", ".output")
        for ref name in options.importModules
        {
            let place = interfacePlace(options, name.toString(), [outputs])
            if place.isEmpty()
            {
                writer.error("cmd_err_invalid_folder", Format.toString("cannot use folder '%': it holds no interface of module '%'", displayPath(options.directory, Path.combine(outputs, name.toString())), name), "", "write it with '--export-api-dir'")
                continue
            }

            appendOnce(ref result, .addInterface(place.toString(), name.toString()))
        }

        for ref file in options.importFiles
        {
            // The setup of the interface can be above the directory of the file.
            let path  = absolutePath(options.directory, file.toString())
            var place = String.from(Path.directoryName(path) orelse "")
            while place.length and not isInterface(place)
            {
                let above = String.from(Path.directoryName(place) orelse "")
                place = above.length < place.length ? above : String{}
            }

            if place.isEmpty() or not File.exists(path)
            {
                writer.error("cmd_err_invalid_file", Format.toString("cannot use file '%': %", displayPath(options.directory, path), place.isEmpty() ? "it belongs to no interface" : "path does not exist"))
                continue
            }

            let index = .addInterface(place.toString(), Path.fileName(place) orelse "")
            .modules[index].kept.add(path)
            appendOnce(ref result, index)
        }

        return result
    }

    private mtd addInterface(directory, name: string)->u32
    {
        for ref known, i in .modules where Path.equals(known.directory, directory)
        {
            return cast(u32, i)
        }

        .modules.add(ModuleSetup{name: name, directory: directory, isExternal: true, isInterface: true})
        return cast(u32, .modules.count - 1)
    }

    private mtd addModule(directory: string, isExternal: bool)
    {
        .modules.add(ModuleSetup{name: Path.fileName(directory), directory: directory, isExternal: isExternal})
    }

    // Reads the wanted modules and those that they import, and puts them in order.
    private mtd select(options: *const Options, writer: *RecordWriter)->bool
    {
        var states:  Array!{ModuleState}
        let count = cast(u32, .modules.count)
        var isFound: bool
        for i in count
        {
            if not options.workspaceModule.length or .modules[i].name == options.workspaceModule
            {
                isFound = true
                if not .visit(i, ref states, options, writer)
                {
                    return false
                }

                if options.workspaceModule.length and .modules[i].isIgnored
                {
                    writer.error("cmd_err_workspace_requested_module_ignored", Format.toString("requested workspace module '%' is marked 'ignoreInWorkspace'", .modules[i].name))
                    return false
                }
            }
        }

        if not isFound and options.workspaceModule.length
        {
            writer.error("cmd_err_workspace_requested_module_missing", Format.toString("workspace '%' does not contain module '%'", options.workspace, options.workspaceModule))
        }

        // The first module that is ready comes next, in the order of the names.
        states.resize(.modules.count)
        while true
        {
            var next = count
            for i in count where states[i] == .Done and next == count
            {
                if .isReady(i, ref states)
                {
                    next = i
                }
            }

            if next == count
            {
                break
            }

            states[next] = .Ordered
            if .modules[next].isIgnored
            {
                continue
            }

            .order.add(next)
            for other in .modules[next].dependencies where .modules[other].isIgnored and not .modules[other].isExternal
            {
                writer.error("cmd_err_workspace_ignored_dependency", Format.toString("workspace module '%' depends on ignored module '%'", .modules[next].name, .modules[other].name))
            }
        }

        return isFound
    }

    private mtd const isReady(index: u32, states: *const Array!{ModuleState})->bool
    {
        for other in .modules[index].dependencies where not .modules[other].isExternal and states[other] != .Ordered
        {
            return false
        }

        return true
    }

    private mtd visit(index: u32, states: *Array!{ModuleState}, options: *const Options, writer: *RecordWriter)->bool
    {
        states.resize(Math.max(states.count, .modules.count))
        switch states[index]
        {
        case .Done, .Ordered:
            return true

        case .Open:
            writer.error("cmd_err_workspace_dependency_cycle", Format.toString("workspace dependency cycle detected involving module '%'", .modules[index].name))
            return false

        case .Unread:
            break
        }

        states[index] = .Open
        if .modules[index].isScript
        {
            .modules[index].loadScript(options, writer)
        }
        else
        {
            let path = String.from(.modules[index].directory)
            discard .modules[index].load(path, options, writer)
        }

        for i in .modules[index].imports.count
        {
            let other = .find(index, i, options, writer)
            if other == NoModule
            {
                continue
            }

            .modules[index].dependencies.add(other)
            if not .visit(other, states, options, writer)
            {
                return false
            }
        }

        if not .modules[index].isExternal and not isReadOnly(options.command)
        {
            for other in .interfacesOf(options, writer)
            {
                .modules[index].dependencies.add(other)
                if not .visit(other, states, options, writer)
                {
                    return false
                }
            }
        }

        states[index] = .Done
        return true
    }

    // Returns the module that an import names, which is added when it is met for the first time.
    //
    // An import without a location names a neighbor of the module, `swag@std` a module of the standard library, and
    // any other one the directory of a workspace or the one that holds the module.
    private mtd find(index: u32, at: u64, options: *const Options, writer: *RecordWriter)->u32
    {
        let name     = String.from(.modules[index].imports[at].name)
        let place    = interfacePlace(options, name.toString(), options.importDirs.toSlice())
        if place.length
        {
            return .addInterface(place.toString(), name.toString())
        }

        let location = String.from(.modules[index].imports[at].location)
        let isStd    = location == "swag@std"

        // A command that looks for no meaning stays in the workspace.
        if location.length and isReadOnly(options.command)
        {
            return NoModule
        }

        var places: Array!{String}
        if .modules[index].isInterface and location.isEmpty()
        {
            // Its own library was made with the library of the import.
        }
        else if isStd
        {
            if options.root.length
            {
                places.add(Path.combine(options.root, "std", "modules"))
            }
        }
        else if location.length
        {
            let place = absolutePath(.modules[index].place(), location)
            places.add(Path.combine(place, "modules"))
            places.add(place)
            if Path.fileName(place) == ".output"
            {
                places.add(Path.combine(Path.directoryName(place) orelse "", "modules"))
            }
        }
        else
        {
            places.add(Path.directoryName(.modules[index].place()) orelse "")
        }

        for ref place in places
        {
            let directory = Path.combine(place.toString(), name)
            for ref known, i in .modules where Path.equals(known.directory, directory)
            {
                return cast(u32, i)
            }

            let setup = Path.combine(directory, "module.swg")
            if File.exists(setup)
            {
                .addModule(directory, true)
                return cast(u32, .modules.count - 1)
            }

            .missing.add(setup)
        }

        if isReadOnly(options.command)
        {
            return NoModule
        }

        var text: String
        let setup   = ref .modules[index]
        let because = setup.isInterface and location.isEmpty() ? "this interface needs the one of the import, which '--import-api-dir' finds" : isStd and not options.root.length ? "the directory of the standard library is not known" : "no 'module.swg' was found for it"
        appendError(ref text, options.directory, ref setup.file, setup.imports[at].start, setup.imports[at].length, "cmd_err_module_import_missing", Format.toString("cannot import module '%': %", name, because))
        writer.errorCount += 1
        writer.write(text)
        return NoModule
    }
}

private func appendOnce(list: *Array!{u32}, value: u32)
{
    if Slice.findLinear(list.toSlice(), value) == Swag.U64.Max
    {
        list.add(value)
    }
}

// Stands for no module.
private const NoModule = Swag.U32.Max

private enum ModuleState: u8
{
    Unread
    Open        // Its imports are being read
    Done        // Its imports are read
    Ordered     // It has its place in the order
}

// Lists the directories of the modules of a workspace, in the order of their names.
func modulePaths(directory: string)->Array!{String}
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

// Returns whether sources are those of a runtime, the directory `runtime` beside the standard library.
func isRuntimeSource(paths: [..] const String)->bool
{
    for path in paths
    {
        let directory = Path.directoryName(path.toString()) orelse ""
        let above     = Path.directoryName(directory) orelse ""
        if Path.fileName(directory) != "runtime" or not Directory.exists(Path.combine(above, "std", "modules"))
        {
            return false
        }
    }

    return paths.count != 0
}

// Returns the directory that holds the runtime and the standard library, from the ones where a program and its user are.
//
// It is one of those directories, one above them, or the `bin` of one of these. The directory of the variable
// `SWAG_PATH` comes last. The result is empty when there is none.
public func findRoot(program, current: string)->String
{
    let named = Env.variable("SWAG_PATH")
    for start in [program, current, named.toString()] where start.count
    {
        var place = absolutePath(current, start)
        while place.length
        {
            for candidate in [String.from(place.toString()), Path.combine(place, "bin")]
            {
                if Directory.exists(Path.combine(candidate.toString(), "runtime")) and Directory.exists(Path.combine(candidate.toString(), "std", "modules"))
                {
                    return deref candidate
                }
            }

            let above = String.from(Path.directoryName(place) orelse "")
            if above.length == place.length
            {
                break
            }

            place = above
        }
    }

    return ""
}
