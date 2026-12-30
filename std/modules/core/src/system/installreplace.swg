#global public
#global namespace Env
#global #[Swag.StrictSafety]

using Core.Errors

// Replaces the files of an installed program while it runs, without any helper program.
//
// Windows forbids overwriting or deleting a loaded executable or library but allows renaming it,
// and Linux keeps the old content for the process that holds it. Each replaced file is therefore
// renamed aside, the new one takes its name, and the old one is deleted once nothing uses it. A
// journal in the installation lets an interrupted replacement be undone.

private const JournalName   = ".install-journal"
private const BackupSuffix  = ".replaced"
private const DiscardSuffix = ".discarded"
private const StateSwapping = "swapping"
private const StateSwapped  = "swapped"

private enum ChangeKind
{
    Replace     // The file exists, and a new one takes its place.
    Add         // The file is new.
    Remove      // The new version no longer has the file.
}

private struct Change
{
    kind: ChangeKind
    path: String     // Relative to the installation, with `/` separators.
}

// Puts the files of the directory `staged` into the installation `target`, and takes away the
// files of `remove`, relative to `target`, that the new version no longer has.
//
// Prepare `staged` on the same file system as `target`, for example with
// [[Core.Compress.Zip.extract]]; its files are moved out of it. Files of `target` that neither
// `staged` nor `remove` names are left alone. Everything is restored when a file cannot be moved.
// Call [[Core.Env.finishReplacement]] when the program starts, then restart it soon after this
// returns: the running process keeps its old code, while files that it opens later are the new
// ones. Another instance replacing the same installation makes this fail. After a failure,
// prepare `staged` again: some of its files may be gone.
//
// ```swag
// let executable = String.from(Env.executablePath())
// let folder     = unwrap Path.directoryName(executable)
// try Env.replaceInstallation("staging", folder)
// discard try Env.startProcess(executable)
// ```
func replaceInstallation(staged: string, target: string, remove: [..] const string = []) fail
{
    if not staged.count or not target.count or Path.equals(staged, target)
    {
        fail BadParameterError{"a replacement needs two directories"}
    }

    if not Directory.exists(staged) or not Directory.exists(target)
    {
        fail BadParameterError{"a replacement needs two directories"}
    }

    var lock: SessionInstance
    if not try lock.acquire(replacementId(target).toString())
    {
        fail BadParameterError{"this installation is being replaced"}
    }

    if not try completeReplacement(target)
    {
        fail BadParameterError{"the previous replacement is not finished: close the other instances"}
    }

    let changes = try planChanges(staged, target, remove)
    try writeJournal(target, StateSwapping, changes.toSlice())

    var failure: Swag.Error
    catch
    {
        for ref change in changes
        {
            try applyChange(staged, target, change)
        }

        try writeJournal(target, StateSwapped, changes.toSlice())
    } into failure

    if not failure.isEmpty()
    {
        try rollBack(target, changes.toSlice())
        try failure.raise()
    }

    // A file that is still loaded stays until the next start.
    discard catch completeReplacement(target)
}

// Ends what a previous [[Core.Env.replaceInstallation]] left in `target`: undoes it when it was
// interrupted, deletes the replaced files otherwise.
//
// Returns false while something remains, because a process still uses a replaced file or another
// instance is replacing the installation. Call it when the program starts. It costs one file
// lookup when there is nothing to do.
func finishReplacement(target: string)->bool fail
{
    if not File.exists(Path.combine(target, JournalName))
    {
        return true
    }

    var lock: SessionInstance
    if not try lock.acquire(replacementId(target).toString())
    {
        return false
    }

    return try completeReplacement(target)
}

private func replacementId(target: string)->String
{
    let digest = Hash.Sha256.compute(cast([..] const u8, target))
    return Format.toString("swag-install-%-%", digest[0], digest[1])
}

private func planChanges(staged, target: string, remove: [..] const string)->Array!{Change} fail
{
    var result: #returntype
    var names:  HashTable!{String, bool}
    let files = try Directory.enumerateFiles(staged, recurse: true)
    for ref file in files
    {
        var path = String.from(file.fullName[staged.count to])
        #static if #os == Swag.TargetOs.Windows
        {
            path.replace('\\'_rune, "/")
        }

        while path.count and path[0] == '/'
        {
            path = String.from(path[1 to])
        }

        // These names belong to the replacement itself.
        if not isJournalPath(path.toString()) or
           path == JournalName or
           Utf8.endsWith(path.toString(), BackupSuffix)
        {
            fail BadParameterError{"a new file has a name that cannot be installed"}
        }

        // Compared without case, so a removal never takes away a new file.
        names.add(lowercase(path.toString()), true)
        let installed = Path.combine(target, path.toString())
        if Directory.exists(installed)
        {
            fail BadParameterError{"a directory of the installation has the name of a new file"}
        }

        result.add({File.exists(installed) ? ChangeKind.Replace : .Add, path})
    }

    if result.isEmpty()
    {
        fail BadParameterError{"the staged directory has no file"}
    }

    var removed: HashSet!{String}
    for path in remove
    {
        if not isJournalPath(path)
        {
            fail BadParameterError{"a file to remove must be relative to the installation"}
        }

        if not names.contains(lowercase(path)) and
           not removed.contains(path) and
           File.exists(Path.combine(target, path))
        {
            removed.add(path)
            result.add({.Remove, String.from(path)})
        }
    }

    // A backup name that already exists belongs to someone else.
    for ref change in result
    {
        if change.kind != .Add and File.exists(backupOf(target, change.path.toString()).toString())
        {
            fail BadParameterError{"the installation holds a file with a reserved name"}
        }
    }

    return result
}

// Returns whether the journal, which holds one name per line, can name the file `path` of an installation.
private func isJournalPath(path: string)->bool => Path.isContainedPath(path) and not Utf8.contains(path, '\n'_u8)

private func lowercase(path: string)->String
{
    var result = String.from(path)
    result.makeLower(.Unicode)
    return result
}

private func backupOf(target, path: string)->String
{
    var result = Path.combine(target, path)
    result += BackupSuffix
    return result
}

private func applyChange(staged, target: string, change: *const Change) fail
{
    let installed = Path.combine(target, change.path.toString())
    if change.kind != .Add
    {
        try File.move(backupOf(target, change.path.toString()).toString(), installed, replace: false)
    }

    if change.kind != .Remove
    {
        try Directory.create(unwrap Path.directoryName(installed.toString()), recurse: true)
        try File.move(installed, Path.combine(staged, change.path.toString()), replace: false)
    }
}

// Puts every file back under its name. A new file that is running is renamed aside.
private func rollBack(target: string, changes: [..] const Change) fail
{
    for ref change in changes
    {
        let installed = Path.combine(target, change.path.toString())
        let backup    = backupOf(target, change.path.toString())
        if change.kind == .Add
        {
            discardFile(installed.toString())
        }
        else if File.exists(backup.toString())
        {
            discardFile(installed.toString())
            try File.move(installed, backup.toString(), replace: false)
        }
    }

    try File.delete(Path.combine(target, JournalName))
}

private func discardFile(path: string)
{
    if not File.exists(path)
    {
        return
    }

    catch File.delete(path)
    {
        var aside = String.from(path)
        aside += DiscardSuffix
        discard catch File.move(aside.toString(), path, replace: true)
    }
}

// Under the lock of the installation: finishes what its journal describes.
private func completeReplacement(target: string)->bool fail
{
    let journal = Path.combine(target, JournalName)
    if not File.exists(journal)
    {
        return true
    }

    let text = try File.readAllText(journal)
    var changes: Array!{Change}
    var state:   String
    for line, index in Tokenize.split(text.toString(), '\n'_rune)
    {
        if index == 0
        {
            state = String.from(line)
            continue
        }

        if line.count < 3
        {
            continue
        }

        let path = line[2 to]
        if not Path.isContainedPath(path)
        {
            fail InvalidFormatError{"the installation journal is damaged"}
        }

        let kind = line[0] == 'R' ? ChangeKind.Replace : line[0] == 'A' ? ChangeKind.Add : ChangeKind.Remove
        changes.add({kind, String.from(path)})
    }

    if state == StateSwapping
    {
        try rollBack(target, changes.toSlice())
        return true
    }

    if state != StateSwapped
    {
        fail InvalidFormatError{"the installation journal is damaged"}
    }

    var isDone = true
    for ref change in changes where change.kind != .Add
    {
        let backup = backupOf(target, change.path.toString())
        if File.exists(backup.toString())
        {
            catch File.delete(backup.toString())
            {
                isDone = false
            }
        }
    }

    if isDone
    {
        try File.delete(journal)
    }

    return isDone
}

// The journal is replaced whole, so a reader never sees half of it.
private func writeJournal(target, state: string, changes: [..] const Change) fail
{
    var text = String.from(state)
    text += "\n"
    for ref change in changes
    {
        text += change.kind == .Replace ? "R " : change.kind == .Add ? "A " : "D "
        text += change.path.toString()
        text += "\n"
    }

    try File.writeAllTextAtomic(Path.combine(target, JournalName).toString(), text.toString())
}
