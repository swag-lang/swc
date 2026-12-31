#global #[Swag.StrictSafety]
#global internal
#global namespace Driver

using Core

// Reports what the options ask for together and cannot have, and returns whether the command can start.
func checkOptions(options: *const Options, writer: *RecordWriter)->bool
{
    let isWorkspace = options.workspace.length != 0
    if options.isDelivery and not checkDelivery(options, writer)
    {
        return false
    }

    if options.command == .New
    {
        if options.project == .Script and isWorkspace
        {
            writer.error("cmd_err_new_script_workspace", "new script does not accept '--workspace'")
            return false
        }

        return true
    }

    if options.command == .Fix
    {
        if options.writesClauses and options.editsFile.length
        {
            return reportConflict(writer, "--clauses", "--edits")
        }

        if options.writesClauses and options.module.isEmpty()
        {
            writer.error("cmd_err_fix_no_module", "'fix --clauses' needs '--module'", "", "name the directory of the module, which holds 'module.swg'")
            return false
        }

        if not options.writesClauses and options.module.length
        {
            writer.error("cmd_err_fix_no_clauses", "'fix' takes '--module' with '--clauses' only", "", "the records of '--edits' name the files that they change")
            return false
        }

        if not options.writesClauses and options.editsFile.isEmpty()
        {
            writer.error("cmd_err_fix_no_edits", "command 'fix' needs '--edits' or '--clauses'", "", "save the compiler output to a file and pass it as '--edits <file>'")
            return false
        }
    }

    if options.command == .Test and options.os != #os and options.stage == .All
    {
        writer.error("cmd_err_test_target", "'test' can only run tests for the host operating system",
                     "", "use '--check-only' to check tests for another operating system")
        return false
    }

    if options.command == .Info and
       options.workspaceModule.length and
       not isPlainName(options.workspaceModule)
    {
        writer.error("cmd_err_new_module_name_invalid", Format.toString("module name '%' needs to be a Swag identifier", options.workspaceModule))
        return false
    }

    if options.workspaceModule.length and not isWorkspace
    {
        writer.error("cmd_err_workspace_module_requires_workspace", "argument '--workspace-module' needs '--workspace'")
        return false
    }

    if isWorkspace
    {
        let others = [
            {name: "--export-api-dir", isGiven: options.exportDirectory.length != 0},
            {name: "--module-file",    isGiven: options.moduleFile.length != 0},
            {name: "--module",         isGiven: options.module.length != 0},
            {name: "--directory",      isGiven: not options.directories.isEmpty()},
            {name: "--file",           isGiven: not options.files.isEmpty()}]
        for other in others where other.isGiven
        {
            return reportConflict(writer, "--workspace", other.name)
        }
    }

    for name in [options.workspace.toString(), options.module.toString()] where name.count and not Directory.exists(absolutePath(options.directory, name))
    {
        writer.error("cmd_err_invalid_folder", Format.toString("cannot use folder '%': path does not exist", name))
        return false
    }

    if options.moduleFile.length
    {
        let path = absolutePath(options.directory, options.moduleFile)
        if not File.exists(path)
        {
            writer.error("cmd_err_invalid_file", Format.toString("cannot use file '%': path does not exist", options.moduleFile))
            return false
        }

        if not Path.equals(Path.directoryName(path) orelse "", absolutePath(options.directory, options.module))
        {
            return reportConflict(writer, "--module-file", "--module")
        }
    }

    if options.module.length and
       options.moduleFile.isEmpty() and
       options.command != .Clean and
       options.command != .Info
    {
        let path = Path.combine(absolutePath(options.directory, options.module), "module.swg")
        if not File.exists(path)
        {
            writer.error("cmd_err_invalid_file", Format.toString("cannot use file '%': path does not exist", displayPath(options.directory, path)))
            return false
        }
    }

    return checkWarnings(options.warnAsErrors.toSlice(), "--warn-as-error", writer) and
           checkWarnings(options.warnAsWarnings.toSlice(), "--warn-as-warning", writer) and
           checkWarnings(options.warnDisabled.toSlice(), "--warn-disable", writer)
}

private func checkDelivery(options: *const Options, writer: *RecordWriter)->bool
{
    if options.command != .Test
    {
        writer.error("cmd_err_invalid_arg", "'--delivery' can only be used with 'test'")
        return false
    }

    if options.stage != .All
    {
        const Stopped = ["--lex-only", "--syntax-only", "--sema-only", "", "--check-only"]
        return reportConflict(writer, "--delivery", Stopped[cast(u64, options.stage)])
    }

    if not options.hasOutput
    {
        return reportConflict(writer, "--delivery", "--no-output")
    }

    if not options.testsAsFile
    {
        return reportConflict(writer, "--delivery", "--no-test-native")
    }

    for engine in options.engines where engine != .Native
    {
        writer.error("cmd_err_conflicting_arg", "'--delivery' needs the native engine", help: "leave out '--engine' or use '--engine native'")
        return false
    }

    let artifact = options.artifact
    if artifact != .Default and artifact != .Executable and artifact != .Test
    {
        writer.error("cmd_err_conflicting_arg", "'--delivery' needs a native test executable", help: "leave out '--artifact-kind' or use '--artifact-kind executable'")
        return false
    }

    if listsTests(ref options.arguments)
    {
        return reportConflict(writer, "--delivery", "--run-arg swag.test-list")
    }

    return true
}

// Reports two options that exclude each other, and returns false.
func reportConflict(writer: *RecordWriter, name, other: string)->bool
{
    writer.error("cmd_err_conflicting_arg", Format.toString("argument '%' cannot be combined with '%'", name, other))
    return false
}

private func checkWarnings(lists: [..] const String, option: string, writer: *RecordWriter)->bool
{
    for ref list in lists
    {
        let unknown = Semantic.findUnknownWarning(list.toString())
        if unknown.count
        {
            let near = Semantic.suggestWarning(unknown)
            writer.error("cmd_err_unknown_warning",
                         Format.toString("argument '%' does not accept value '%'", option, unknown),
                         "it accepts a warning identifier, or 'all' for every warning",
                         near.count ? Format.toString("use '%' instead", near) : String{})
            return false
        }
    }

    return true
}

// Holds the names of the options about the warnings as `Swag.Build.Warnings` takes them.
struct WarningNames
{
    private asErrors, asWarnings, disabled: String
}

impl WarningNames
{
    func of(options: *const Options)->WarningNames
    {
        return {joined(options.warnAsErrors.toSlice()), joined(options.warnAsWarnings.toSlice()), joined(options.warnDisabled.toSlice())}
    }

    // Returns views of the names, which end with this value.
    mtd const views()->Swag.Build.Warnings => {.asErrors, .asWarnings, .disabled}
}

private func joined(names: [..] const String)->String
{
    var result: #returntype
    for ref name in names
    {
        result.append(result.length ? "|" : "")
        result.append(name.toString())
    }

    return result
}
