#global internal
#global namespace Semantic

using Core

// Changes when the files of the results have another form.
private const EvaluationVersion = 1_u32

// Bytes of the largest result that is kept.
private const EvaluationLimit = 16_u64 * 1024 * 1024

// Bytes that all the files can take. The ones that were not used for the longest time go first.
private const DirectoryLimit = 256_u64 * 1024 * 1024

// Keeps the results of the evaluations at compile time that are long, for the next programs.
//
// A result has one file, named by all that decides it. When something outside of the program could change it, such as
// the place of the memory, only a second evaluation that gives the same one in another build makes it usable.
struct EvaluationCache
{
    directory: String     // Nothing when the results are not kept
    compiler:  String     // Tells which compiler gives them
    isRead:    bool       // Uses the results that are there, and does not only write them

    reused: u32     // Number of evaluations that did not run
    kept:   u32     // Number of results written

    private
    {
        build:     u64      // Tells this build from the other ones
        isTrimmed: bool     // The files were already counted
    }
}

// Tells what is known of a result.
private enum ResultState: u8
{
    Once       // One build found it, and it could depend on something else
    Known      // It is right
    Varies     // Two builds found another one
}

impl EvaluationCache
{
    // Prepares the cache, which stays unused without a directory.
    mtd open(directory, compiler: string, isRead: bool)
    {
        let start = Format.toString("%\n%\n%", Time.DateTime.utcNow(), Time.monotonicTicks(), Env.Process.currentProcessId())
        .directory = directory
        .compiler  = compiler
        .isRead    = isRead
        .reused    = 0
        .kept      = 0
        .isTrimmed = false
        .build     = Hash.xxHash64(cast([..] const u8, start.toString()))
    }

    mtd const isOpen()->bool => .directory.length != 0

    // Reads the functions that an evaluation ran the last time, by their order in its walk. `outline` is the key of the
    // expression itself.
    mtd const readFunctions(outline: EvaluationKey)->Array!{bool}
    {
        var result: #returntype
        var bytes:  Array!{u8}
        if .isRead and .readFile(.pathOf(outline, "calls"), outline, ref bytes)
        {
            var reader = Driver.CacheReader{bytes: bytes.toSlice()}
            reader.items(ref result)
        }

        return result
    }

    mtd const writeFunctions(outline: EvaluationKey, functions: *const Array!{bool})
    {
        var writer = startFile(outline)
        writer.items(functions)
        .writeFile(.pathOf(outline, "calls"), ref writer)
    }

    // Reads a result that can be used, with the instructions that it takes to find it.
    mtd const readResult(key: EvaluationKey, log: *ResultLog, steps: *s64)->bool
    {
        var bytes: Array!{u8}
        if not .isRead or not .readFile(.pathOf(key, "value"), key, ref bytes)
        {
            return false
        }

        var reader = Driver.CacheReader{bytes: bytes.toSlice()}
        let state  = reader.value!{ResultState}()
        discard reader.value!{u64}()
        deref steps = reader.value!{s64}()
        reader.items(ref log.steps)
        reader.items(ref log.bytes)
        return state == .Known and not reader.isWrong
    }

    // Writes a result. `isSure` tells that nothing else than its key decides it.
    mtd writeResult(key: EvaluationKey, log: *const ResultLog, steps: s64, isSure: bool)
    {
        var content: Driver.CacheWriter
        content.value(steps)
        content.items(ref log.steps)
        content.items(ref log.bytes)
        if content.bytes.count > EvaluationLimit
        {
            return
        }

        let path  = .pathOf(key, "value")
        var state = isSure ? ResultState.Known : ResultState.Once
        var before: Array!{u8}
        if .readFile(path, key, ref before)
        {
            var reader = Driver.CacheReader{bytes: before.toSlice()}
            let known  = reader.value!{ResultState}()
            let build  = reader.value!{u64}()
            let isSame = Slice.equals(reader.take(before.count - reader.at), content.bytes.toSlice())
            if known == .Varies or isSame and (known == .Known or build == .build)
            {
                return
            }

            state = isSame ? .Known : .Varies
        }

        var writer = startFile(key)
        writer.value(state)
        writer.value(.build)
        writer.raw(ref content.bytes)
        .writeFile(path, ref writer)
        .kept += 1
        .trim()
    }
}

private impl EvaluationCache
{
    mtd const pathOf(key: EvaluationKey, extension: string)->String
    {
        return Path.combine(.directory, Format.toString("%-%.%", key[0], key[1], extension))
    }

    func startFile(key: EvaluationKey)->Driver.CacheWriter
    {
        var result: #returntype
        result.value(EvaluationVersion)
        result.value(key)
        return result
    }

    // Reads what follows the key in a file. Returns false when it is not there, not whole, or not the one of the key.
    mtd const readFile(path: string, key: EvaluationKey, content: *Array!{u8})->bool
    {
        const SumSize = 8_u64
        if not Driver.isOwned(path)
        {
            return false
        }

        let bytes = catch File.readAllBytes(path)
        {
            return false
        }

        if bytes.count < SumSize
        {
            return false
        }

        let whole = bytes.toSlice()[0 until bytes.count - SumSize]
        if deref cast(*const u64, bytes.storage() + whole.count) != Hash.xxHash64(whole)
        {
            return false
        }

        var reader = Driver.CacheReader{bytes: whole}
        if reader.value!{u32}() != EvaluationVersion or
           reader.value!{EvaluationKey}() != key or
           reader.isWrong
        {
            return false
        }

        content.clear()
        content.add(whole[reader.at until whole.count])
        return true
    }

    mtd const writeFile(path: string, writer: *Driver.CacheWriter)
    {
        writer.value(Hash.xxHash64(writer.bytes.toSlice()))
        Driver.writeCached(path, writer.bytes.toSlice())
    }

    // Removes files when all of them take too much, once in a build.
    mtd trim()
    {
        if .isTrimmed
        {
            return
        }

        .isTrimmed = true
        var entries = catch Directory.enumerate(.directory, {wantDirectories: false})
        {
            return
        }

        var total = 0_u64
        for ref entry in entries
        {
            total += entry.size
        }

        if total <= DirectoryLimit
        {
            return
        }

        func usedAt(entry: *const File.FileInfo)->Time.DateTime => entry.lastAccessTime < entry.lastWriteTime ? entry.lastWriteTime : entry.lastAccessTime
        entries.sort(func(a, b) => usedAt(a) <=> usedAt(b))
        for ref entry in entries where total > DirectoryLimit / 2
        {
            total -= entry.size
            discard catch File.delete(entry.fullName)
        }
    }
}
