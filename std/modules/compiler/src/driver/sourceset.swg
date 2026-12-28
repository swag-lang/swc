#global public
#global namespace Driver

using Core

// Holds the sources of one program: their text, their tokens and their syntax.
//
// Their order is the one they were asked in, whatever the number of threads that read them.
#[Swag.NoCopy]
struct SourceSet
{
    public
    {
        files: Array!{SourceFile}     // Text of each source
        units: Array!{SyntaxUnit}     // Syntax and messages of each source, in the same order
    }

    private failures: Array!{String}     // Why a source could not be read, empty when it was
}

impl SourceSet
{
    // Reads and parses the sources at `paths`, replacing the previous content.
    //
    // At most `workers` threads take part, or one per processor when it is zero. The result does not depend
    // on this number. A source that cannot be read stays empty, and [[Compiler.Driver.SourceSet.failure]]
    // tells why.
    mtd load(paths: [..] const String, workers: u32, options: LexOptions = {}, isLexed = false)
    {
        .prepare(paths.count)
        forEachIndex(paths.count, workers, func|var set = me, paths, options, isLexed|(index: u64)
        {
            set.loadOne(index, paths[index], options, isLexed)
        })
    }

    // Makes place for `count` empty sources, replacing the previous content.
    internal mtd prepare(count: u64)
    {
        .files.clear()
        .units.clear()
        .failures.clear()
        .files.resize(count)
        .units.resize(count)
        .failures.resize(count)
    }

    // Returns why the source at `index` could not be read, or nothing when it was.
    mtd const failure(index: u64)->string => .failures[index].toString()

    // Returns the number of tokens of every source.
    mtd const tokenCount()->u64
    {
        var count = 0_u64
        for ref unit in .units
        {
            count += unit.tokens.items.count
        }

        return count
    }

    // Frees the tokens and the syntax, once nothing is to be read but the texts and the messages.
    internal mtd releaseSyntax()
    {
        for ref unit in .units
        {
            unit.tokens = {}
            unit.tree   = {}
        }
    }

    private mtd loadOne(index: u64, path: string, options: LexOptions, isLexed: bool)
    {
        var file = catch SourceFile.fromFile(path)
        {
            .files[index]    = SourceFile.fromText(path, "")
            .failures[index] = File.exists(path) ? "the file cannot be read" : "path does not exist"
            return
        }

        deref ref .files[index] = #move file
        parseUnit(ref .units[index], ref .files[index], options, isLexed)
    }
}

// Lexes a source, and parses it unless `isLexed` is set or a token is wrong.
internal func parseUnit(unit: *SyntaxUnit, file: *const SourceFile, options: LexOptions, isLexed: bool)
    where ends unit.diagnostics.items
    where ends unit.tokens.items
    where ends unit.tree.nodes
    where ends unit.tree.pool
{
    unit.lex(file, options)
    if not isLexed and not unit.diagnostics.hasErrors()
    {
        unit.parseLexed(file)
    }

    // The sources stay until the code is written.
    unit.tree.fit()
    fit(ref unit.tokens.items)
}

// Calls `body` once for each index below `count`, from at most `workers` threads.
//
// Zero stands for one thread per processor. The calling thread is one of them, and the call returns when
// every index is done. The order of the calls is not specified, so `body` only writes what belongs to its
// index.
func forEachIndex(count: u64, workers: u32, body: func||(index: u64))
{
    let threads = Math.min(cast(u64, workers ? workers : Hardware.processorCount()), count)
    if threads < 2
    {
        for i in count
        {
            body(i)
        }

        return
    }

    // Sources differ much in size, so that each thread takes the next one when it is free.
    var next: Swag.AtomicValue!{u64}
    let work: func||() = func|ref next, ref body, count|()
    {
        for
        {
            let index = next.add(1)
            if index >= count
            {
                break
            }

            body(index)
        }
    }

    var group: Swag.TaskGroup
    for _ in threads - 1
    {
        group.spawn(work)
    }

    work()
    group.wait()
}

// Returns the paths that the options select, absolute and each one once, or reports why it cannot.
//
// The sources of the directories come first, in the order of their paths, then the files.
func collectPaths(options: *const Options, writer: *RecordWriter)->Array!{String}
{
    var result: #returntype
    for directory in options.directories
    {
        appendDirectory(ref result, options, absolutePath(options.directory, deref directory), writer)
    }

    for file in options.files
    {
        let path = absolutePath(options.directory, deref file)
        if not File.exists(path)
        {
            writer.error("cmd_err_invalid_file", Format.toString("cannot use file '%': path does not exist", file))
        }
        else
        {
            addPath(ref result, path)
        }
    }

    return result
}

// Adds the sources of a directory and of the directories inside, in the order of their paths.
//
// The directories of a module that hold the data of its tests are left out.
func appendDirectory(result: *Array!{String}, options: *const Options, directory: string, writer: *RecordWriter)
    where ends result
{
    let entries = catch Directory.enumerateFiles(directory, recurse: true)
    {
        writer.error("cmd_err_invalid_folder", Format.toString("cannot use folder '%': path does not exist", displayPath(options.directory, directory)))
        return
    }

    var paths: Array!{String}
    for ref entry in entries
    {
        let path = entry.fullName.toString()
        if Path.hasExtension(path, ".swg") or Path.hasExtension(path, ".swgs")
        {
            if isSelected(options, path) and not isTestData(directory, path)
            {
                paths.add(path)
            }
        }
    }

    paths.sort(func(a, b) => comparePaths(a, b))

    // Two paths of one directory are never the same.
    let known = result.count
    for path in paths where not contains(result.toSlice()[0 until known], path.toString())
    {
        result.add(deref path)
    }
}

// Resolves a relative path against `directory` and returns an absolute path.
//
// On Linux, paths with a `..` component are resolved through the filesystem. If resolution
// fails, the absolute spelling is preserved so later file operations resolve the same path.
// Pass `resolveParentLinks: false` to collapse parents lexically for an output path.
func absolutePath(directory, path: string, resolveParentLinks = true)->String
{
    var whole = Path.isRooted(path) ? String.from(path) : Path.combine(directory, path)
    Path.normalize(ref whole)

    #static if #os != Swag.TargetOs.Linux
    {
        discard resolveParentLinks
    }

    let root   = Path.rootLength(whole)
    var result = String.from(whole[until root])
    var parts: Array!{string}
    for part in Tokenize.split(whole[root until whole.count], '/'_u8)
    {
        if part == ".."
        {
            #static if #os == Swag.TargetOs.Linux
            {
                if resolveParentLinks
                {
                    if not Path.isValidPathName(whole)
                    {
                        return whole
                    }

                    if let resolved = Linux.realpath(whole.storage(), null)
                    {
                        defer Linux.free(resolved)
                        return String.from(cast(string, cast(cstring, resolved)))
                    }

                    return whole
                }
            }

            if not parts.isEmpty()
            {
                parts.removeBack()
            }
        }
        else if part != "."
        {
            parts.add(part)
        }
    }

    for part, i in parts
    {
        result.append(i ? "/" : "")
        result.append(part)
    }

    return result
}

private func addPath(result: *Array!{String}, path: string)
{
    if not contains(result.toSlice(), path)
    {
        result.add(path)
    }
}

private func contains(paths: [..] const String, path: string)->bool
{
    for known in paths where Path.equals(deref known, path)
    {
        return true
    }

    return false
}

private func isSelected(options: *const Options, path: string)->bool
{
    for filter in options.fileFilters where not Utf8.contains(cast([..] const u8, path), filter.toString())
    {
        return false
    }

    return true
}

private func isTestData(directory, path: string)->bool
{
    if Path.fileName(directory) != "tests" or not File.exists(Path.combine(Path.directoryName(directory), "module.swg"))
    {
        return false
    }

    let inside = path[directory.count + 1 until path.count]
    let bytes  = cast([..] const u8, inside)
    return Utf8.startsWith(bytes, "fixtures/") or Utf8.startsWith(bytes, "goldens/")
}

// Orders the paths as a walk that sorts the names of each directory does.
private func comparePaths(a, b: string)->s32
{
    let count = Math.min(a.count, b.count)
    for i in count where a[i] != b[i]
    {
        let first  = Path.isDirectorySeparator(a[i]) ? 0_s32 : cast(s32, a[i]) + 1
        let second = Path.isDirectorySeparator(b[i]) ? 0_s32 : cast(s32, b[i]) + 1
        return first < second ? -1 : 1
    }

    return a.count == b.count ? 0 : a.count < b.count ? -1 : 1
}
