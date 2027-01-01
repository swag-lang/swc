#global #[Swag.StrictSafety]
#global internal
#global namespace Driver

using Core

// Names a file or a directory that `clean` removes, by what the compiler keeps there.
private struct CleanTarget
{
    label: String
    path:  String
    files: u64
    bytes: u64
    isOne: bool     // It is a file
}

// Removes what the compiler wrote for a workspace or a module, and the code that it keeps for the scripts.
//
// Nothing is an error when it is already gone.
struct Cleaner
{
    #[Swag.View]
    options: *const Options
    #[Swag.View]
    writer:  *RecordWriter

    private targets: Array!{CleanTarget}
}

impl Cleaner
{
    mtd run()->s32
        where ends .targets
    {
        let options = .options
        if options.module.isEmpty() and options.workspace.isEmpty() and not options.cleansCache
        {
            .writer.error("cmd_err_clean_no_target", "command 'clean' needs '--workspace', '--module', or '--cache'")
            return ExitCode.CommandLine
        }

        if not .addOutputs()
        {
            return ExitCode.CommandLine
        }

        if options.cleansCache and options.cacheDirectory.length
        {
            if options.cacheDays
            {
                .addUnused()
            }
            else
            {
                .addDirectory("Script cache", options.cacheDirectory)
            }
        }

        if not options.isDryRun and not .removeTargets()
        {
            return ExitCode.CompileError
        }

        if not options.isSilent
        {
            .report()
        }

        return ExitCode.Success
    }

    // Adds the directories of the workspace or of the module, and returns whether the command line is right.
    private mtd addOutputs()->bool
        where ends .targets
    {
        let options     = .options
        let isWorkspace = not options.workspace.isEmpty()
        let named       = isWorkspace ? options.workspace : options.module
        if named.isEmpty()
        {
            return true
        }

        let root = absolutePath(options.directory, named)
        if not Directory.exists(root)
        {
            .writer.error("cmd_err_invalid_folder", Format.toString("cannot use folder '%': path does not exist", named))
            return false
        }

        // Its name is a part of the paths to remove, and must not lead out of them.
        let module = options.workspaceModule
        if module.length and not isPlainName(module)
        {
            .writer.error("cmd_err_new_module_name_invalid", Format.toString("module name '%' needs to be a Swag identifier", module))
            return false
        }

        for place, i in [".output", ".tmp"]
        {
            let directory = Path.combine(root, place)
            .addDirectory(i ? "Intermediate" : "Artifacts", isWorkspace and module.length ? Path.combine(directory, module) : directory)
        }

        if options.outputDirectory.length
        {
            .addDirectory("Artifacts", absolutePath(options.directory, options.outputDirectory))
        }

        if options.workDirectory.length
        {
            .addDirectory("Intermediate", absolutePath(options.directory, options.workDirectory))
        }

        return true
    }

    private mtd addDirectory(label, path: string)
        where ends .targets
    {
        for ref target in .targets where Path.equals(target.path, path)
        {
            return
        }

        // A directory that is not there, or that cannot be read, has nothing to remove.
        let entries = catch Directory.enumerate(path, {recurse: true, wantDirectories: false})
        {
            return
        }

        var target = CleanTarget{label: String.from(label), path: path, files: entries.count}
        for ref entry in entries
        {
            target.bytes += entry.size
        }

        .targets.add(#move target)
    }

    // Adds the files of the scripts that no command used for the number of days of the options.
    private mtd addUnused()
        where ends .targets
    {
        let entries = catch Directory.enumerate(.options.cacheDirectory, {recurse: true, wantDirectories: false})
        {
            return
        }

        var oldest = Time.Timestamp.utcNow()
        oldest.addDays(-cast(s32, .options.cacheDays))
        let limit = oldest.toDateTime()
        for ref entry in entries where entry.lastAccessTime < limit and entry.lastWriteTime < limit
        {
            .targets.add(CleanTarget{label: String.from("Unused entry"), path: String.from(entry.fullName.toString()), files: 1, bytes: entry.size, isOne: true})
        }
    }

    private mtd removeTargets()->bool
    {
        // On Windows, a program that has just ended can hold its files for a moment.
        const Attempts = 10
        for ref target in .targets
        {
            for attempt in Attempts
            {
                catch remove(target) as e
                {
                    if not File.exists(target.path) and not Directory.exists(target.path)
                    {
                        break
                    }

                    if attempt == Attempts - 1
                    {
                        .writer.error("cmd_err_clean_remove_failed", Format.toString("cannot remove '%': %", target.path, e))
                        return false
                    }

                    Threading.Thread.sleep(150_ms)
                    continue
                }

                break
            }
        }

        return true
    }

    private mtd const report()
    {
        var text = String.from(.options.isDryRun ? "Would remove:\n" : "Removed:\n")
        var files, bytes: u64
        for ref target in .targets
        {
            files += target.files
            bytes += target.bytes
            text.appendFormat("  %: ", target.label)
            appendAscii(ref text, target.path)
            text.appendFormat(" (%, %)\n", countText(target.files, "file"), sizeText(target.bytes))
        }

        if .targets.isEmpty()
        {
            text.append("  Nothing: no generated directory is left to remove\n")
        }
        else if .targets.count > 1
        {
            text.appendFormat("  Total: %, %\n", countText(files, "file"), sizeText(bytes))
        }

        .writer.write(text)
    }
}

private func remove(target: *const CleanTarget) fail
{
    if target.isOne
    {
        try File.delete(target.path)
    }
    else
    {
        try Directory.delete(target.path, recurse: true)
    }
}

// Returns a number of bytes as it is shown to the reader.
private func sizeText(bytes: u64)->String
{
    if bytes < 1024
    {
        return countText(bytes, "byte")
    }

    var value = cast(f64, bytes) / 1024
    var unit  = "KB"
    for name in ["MB", "GB", "TB"] where value >= 1024
    {
        value /= 1024
        unit  = name
    }

    return Format.toString("%{f1} %", value, unit)
}
