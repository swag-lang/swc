#global #[Swag.StrictSafety]
#global internal
#global namespace Driver

using Core

// Shows what a command would read and write, or the options that it got, and does neither.
//
// No setup runs. A module is then shown with the options only, and a workspace with its modules in the order of
// their names.
struct Description
{
    #[Swag.View]
    options: *const Options
    #[Swag.View]
    writer:  *RecordWriter
}

impl Description
{
    // Shows the value of every option.
    mtd showOptions()->s32
    {
        let options = .options
        var text    = String.from("Command Line:\n")
        appendField(ref text, "Command", commandName(options.command))
        appendField(ref text, "Target OS", options.os == .Windows ? "Windows" : "Linux")
        appendField(ref text, "Target architecture", "x86_64")
        appendField(ref text, "Target CPU", options.cpuName())
        appendField(ref text, "Build config", configurationName(options.configuration))
        appendField(ref text, "Artifact", artifactText(options.artifact))
        appendField(ref text, "Name", textOf(options.artifactName))
        appendField(ref text, "Module namespace", textOf(options.moduleNamespace))
        appendField(ref text, "Optimization level", Format.toString("O%", cast(u8, options.optimizationLevel())))
        appendField(ref text, "Debug information", stateOf(options.hasDebugInfo))
        text.append("Modes & Diagnostics:\n")
        appendList(ref text, "Warnings as errors", options.warnAsErrors.toSlice())
        appendList(ref text, "Warnings as warnings", options.warnAsWarnings.toSlice())
        appendList(ref text, "Warnings disabled", options.warnDisabled.toSlice())
        appendField(ref text, "Silent", stateOf(options.isSilent))
        appendField(ref text, "Rebuild", stateOf(options.isRebuild))
        appendField(ref text, "Verbose verify", stateOf(options.showsExpected))
        appendField(ref text, "Verify filter", textOf(options.expectedFilter))
        if options.isDelivery
        {
            appendField(ref text, "Delivery", "on")
        }

        appendField(ref text, "Test native", stateOf(options.testsAsFile))
        appendField(ref text, "Test JIT", stateOf(options.testsInMemory and not options.isDelivery))
        if options.command == .Audit and options.readsTests()
        {
            appendField(ref text, "Include tests", stateOf(options.includesTests))
        }

        appendField(ref text, "Emit output", stateOf(options.hasOutput))
        appendField(ref text, "Last stage", stageText(options.stage))
        appendField(ref text, "Core count", Format.toString("%", options.workers))
        text.append("Inputs:\n")
        .addInputs(ref text)
        appendList(ref text, "File filters", options.fileFilters.toSlice())
        appendList(ref text, "Test file filters", options.testFiles.toSlice())
        appendList(ref text, "Test tag filters", options.testTags.toSlice())
        text.append("Process:\n")
        appendField(ref text, "Host OS", #os == .Windows ? "windows" : "linux")
        appendField(ref text, "Host CPU", "x64")
        appendField(ref text, "Executable", textOf(options.compiler))
        appendField(ref text, "Current directory", options.directory)
        .writer.write(text)
        return ExitCode.Success
    }

    // Shows the sources, the stages and the files of the command.
    mtd showPlan()->s32
    {
        let options     = .options
        let isWorkspace = options.workspace.length != 0
        if not isWorkspace
        {
            let module = options.module.length ? absolutePath(options.directory, options.module) : String{}
            return .addPlan(module, "") ? ExitCode.Success : ExitCode.CommandLine
        }

        let root = absolutePath(options.directory, options.workspace)
        var isFound: bool
        for ref path in modulePaths(Path.combine(root, "modules"))
        {
            let name = Path.fileName(path.toString()) orelse ""
            if options.workspaceModule.length and options.workspaceModule != name
            {
                continue
            }

            isFound = true
            if not .addPlan(path.toString(), root)
            {
                return ExitCode.CommandLine
            }
        }

        if not isFound
        {
            .writer.error("cmd_err_workspace_requested_module_missing",
                          options.workspaceModule.length ? Format.toString("workspace '%' does not contain module '%'", displayPath(options.directory, root), options.workspaceModule)
                          : Format.toString("workspace '%' has no module", displayPath(options.directory, root)))
            return ExitCode.CommandLine
        }

        return ExitCode.Success
    }

    private mtd const addInputs(text: *String)
    {
        let options = .options
        appendField(text, "Workspace path", placeOf(options, options.workspace))
        appendField(text, "Workspace module", textOf(options.workspaceModule))
        appendField(text, "Module path", placeOf(options, options.module))
        appendField(text, "Module file", placeOf(options, options.moduleFile))
        appendField(text, "Output directory", placeOf(options, options.outputDirectory))
        appendField(text, "Work directory", placeOf(options, options.workDirectory))
        appendField(text, "Export API directory", placeOf(options, options.exportDirectory))
        appendList(text, "Import API modules", options.importModules.toSlice())
        appendList(text, "Import API directories", options.importDirs.toSlice())
        appendList(text, "Import API files", options.importFiles.toSlice())
        appendList(text, "Source directories", options.directories.toSlice())
        appendList(text, "Source files", options.files.toSlice())
    }

    // Shows the plan of one program. `module` is the directory of its module and `workspace` the one that holds
    // it, or nothing. It returns false when the sources cannot be found.
    private mtd addPlan(module, workspace: string)->bool
    {
        let options = .options
        let errors  = .writer.errorCount
        var setup   = ModuleSetup{directory: module, name: Path.fileName(module) orelse ""}
        var chosen: Array!{String}
        if not module.count
        {
            chosen = collectPaths(options, .writer)
        }
        else if options.moduleFile.isEmpty()
        {
            for name in ["src", "tests"] where Directory.exists(Path.combine(module, name)) and (name == "src" or options.readsTests())
            {
                appendDirectory(ref chosen, options, Path.combine(module, name), .writer)
            }
        }

        if module.count and not workspace.count
        {
            var added = deref options
            added.directory = module
            chosen.add(collectPaths(ref added, .writer).toSlice())
        }

        if .writer.errorCount == errors and chosen.isEmpty()
        {
            reportNoInput(.writer)
        }

        if .writer.errorCount != errors
        {
            return false
        }

        let name = options.artifactName.length ? options.artifactName : module.count ? setup.name : chosen.count ? nameOfSources(options, chosen[0]) : String{}
        let kind = options.command == .Run ? "the program in memory" : options.command == .Test ? "the tests" : "the program"
        var text = String.from("Dry Run:\n")
        appendField(ref text, "Command", commandName(options.command))
        appendField(ref text, "Build config", configurationName(options.configuration))
        appendField(ref text, "Resolved inputs", countText(chosen.count, "file"))
        appendField(ref text, "Compile-time execution", module.count ? "suppressed, and the setup of the module with it" : "suppressed")
        appendField(ref text, "Filesystem mutation", "suppressed")
        text.append("Resolved Inputs:\n")
        .addInputs(ref text)
        if module.count
        {
            appendField(ref text, "Module setup", options.moduleFile.length ? placeOf(options, options.moduleFile) : Path.combine(module, "module.swg"))
        }

        appendList(ref text, "Sources", chosen.toSlice())
        text.append("Plan:\n")
        var steps = 0_u32
        if module.count
        {
            appendStep(ref text, ref steps, "Would run the setup of the module, and read the sources of the modules that it imports")
        }

        appendStep(ref text, ref steps, Format.toString("Would parse %", countText(chosen.count, "source")))
        if options.command != .Syntax and
           options.command != .Audit and
           options.stage != .Lex and
           options.stage != .Syntax
        {
            appendStep(ref text, ref steps, "Would run semantic analysis, including compile-time evaluation when required")
            if options.command == .Doc
            {
                appendStep(ref text, ref steps, options.hasPages ? "Would write the pages of the documentation" : "Would make the pages of the documentation, and write none")
            }
            else if options.command == .Build
            {
                appendStep(ref text, ref steps, Format.toString("Would write % in %, unless the setup chooses another name or kind", name, .outputOf(workspace, setup.name)))
            }
            else if options.command != .Sema and options.stage == .All
            {
                if options.isDelivery
                {
                    appendStep(ref text, ref steps, Format.toString("Would write and run native tests in % with the build's settings", .outputOf(workspace, setup.name)))
                }
                else
                {
                    appendStep(ref text, ref steps, Format.toString("Would run %", kind))
                }

                if not options.isDelivery and
                   options.command == .Test and
                   options.testsAsFile and
                   options.hasOutput
                {
                    appendStep(ref text, ref steps, Format.toString("Would write the tests of an executable in %, and run them again from there", .outputOf(workspace, setup.name)))
                }
            }
        }

        .writer.write(text)
        return true
    }

    private mtd const outputOf(workspace, name: string)->String
    {
        let options = .options
        return workspace.count and options.outputDirectory.isEmpty() ? Path.combine(workspace, ".output", name) : outputDirectoryOf(options)
    }
}

private const Nothing = "<empty>"

private func textOf(text: string)->string => text.count ? text : Nothing

private func placeOf(options: *const Options, path: string)->String => path.count ? absolutePath(options.directory, path) : String.from(Nothing)

private func stateOf(isOn: bool)->string => isOn ? "on" : "off"

private func artifactText(artifact: Artifact)->string
{
    switch artifact
    {
    case .Default:       return "the one of the module, or an executable"
    case .Executable:    return "executable"
    case .SharedLibrary: return "shared-library"
    case .StaticLibrary: return "static-library"
    case .Object:        return "object"
    case .Export:        return "export"
    case .Test:          return "test"
    }
}

private func stageText(stage: Stage)->string
{
    switch stage
    {
    case .Lex:    return "lexer"
    case .Syntax: return "syntax"
    case .Sema:   return "sema"
    case .Check:  return "check"
    case .All:    return "all"
    }
}

private func appendList(text: *String, label: string, items: [..] const String)
{
    appendField(text, label, items.count ? items.count == 1 ? "1 entry" : Format.toString("% entries", items.count).toString() : Nothing)
    for ref item, i in items
    {
        text.appendFormat("    [%]: ", i)
        appendAscii(text, item.toString())
        text.append("\n")
    }
}

private func appendStep(text: *String, count: *u32, step: string)
{
    deref count += 1
    text.appendFormat("  [%]: ", deref count)
    appendAscii(text, step)
    text.append("\n")
}
