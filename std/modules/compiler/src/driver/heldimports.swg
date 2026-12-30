#global internal
#global namespace Driver

using Core

// Changes when what is kept has another form that the compiler itself does not tell.
private const HeldVersion = 2_u32

// Bytes that what is kept for every module can take together.
private const HeldLimit = 0x1_8000_0000_u64

// Hours without any change after which nothing writes a file any more. A build writes one in seconds.
private const UnfinishedHours = 1_s32

// Keeps what the compiler knows of the modules that another one imports, from one command to the next.
//
// Checking them takes most of the time of a build, and depends on none of the sources of the module itself. A first
// build notes what it used of them. The next one, when nothing they come from changed since then, checks that alone, in a
// memory that it writes to a file. The other ones start from this file.
#[Swag.NoCopy]
struct HeldImports
{
    private
    {
        choice:   u64                          // Changes with the compiler and with its options
        path:     String                       // Files of the module, without their extension, or nothing when it cannot have any
        state:    u64                          // Everything that the content depends on, the sources of the module itself aside
        memory:   maybe *HeldMemory = null     // What was read, or made
        use:      Semantic.ImportUse           // What the last builds used, when they had the same state
        useKey:   u64                          // Names the file that tells it, and so the memory made from it
        names:    HeldNames                    // Those of the last build, then those of this one
        isSeen:   bool                         // The last build had the same state
        isBarred: bool                         // No memory can replace the check of the imports
    }
}

// What the memory holds.
private struct HeldContent
{
    lowering: Lowering
    names:    HeldNames
    imports:  Array!{ImportedModule}
    spaces:   Array!{String}        // Namespaces of these modules
    sets:     Array!{SourceSet}     // Their sources
    included: Array!{HeldFile}      // Files that these include
}

private struct HeldFile
{
    path:  String
    stamp: u64
}

impl HeldImports
{
    mtd opDrop()
    {
        if .memory != null
        {
            .memory.drop()
        }
    }

    // Finds the files of the module at `index`. Nothing is kept when the options leave no place to them, or ask for
    // something that is not in the state, or for all the modules of a workspace, whose memories would be there together.
    mtd open(options: *const Options, inputs: *BuildInputs, index: u32)
    {
        if options.command != .Build or
           options.workspace.length != 0 and
           options.workspaceModule.isEmpty() or
           options.cacheDirectory.isEmpty() or
           options.compiler.isEmpty() or
           not options.tags.isEmpty() or
           not options.testTags.isEmpty() or
           not options.testFiles.isEmpty()
        {
            return
        }

        let start = placeOfCompiler()
        if start == 0
        {
            return
        }

        let setup = ref inputs.set.modules[index]
        .choice = Hash.xxHash64(cast([..] const u8, choicesOf(options).toString()), stampOfFile(options.compiler.toString()) + HeldVersion)
        let place = Format.toString("%\n%\n%", setup.directory, choicesOf(options), options.os)
        let state = Format.toString("% % %", start, inputs.stateOfImports(index), HeldVersion)
        .state = Hash.xxHash64(cast([..] const u8, state.toString()))
        .path  = Path.combine(options.cacheDirectory, "imports", Format.toString("%", Hash.xxHash64(cast([..] const u8, place.toString()))))
        if options.isRebuild
        {
            // The use can come out the same, and the next build would then take this memory again.
            discard catch File.delete(.file("held"))
            return
        }

        .readUse()
        if .isSeen
        {
            .memory = HeldMemory.read(.file("held"), .useKey)
            if .memory != null and not .isSame()
            {
                .memory.drop()
                .memory = null
            }
        }
    }

    mtd const isOpen()->bool => .path.length != 0

    // Returns the file that keeps the optimized code of a program.
    mtd const codePath(artifact: Artifact)->String => Format.toString("%.%.code", .path, cast(u8, artifact))

    // Returns a number that changes with the compiler and with its options.
    mtd const choices()->u64 => .choice

    // Returns whether the last build left what it knew of the imported modules.
    mtd const isReady()->bool => .memory != null

    // Returns these modules, whose sources are in the memory.
    mtd const modules()->Array!{ImportedModule}
    {
        var result: #returntype
        for ref item in .content().imports
        {
            var made = ImportedModule{space: item.space, shared: item.shared, needs: item.needs, isStatic: item.isStatic}
            made.library  = item.library.toString()
            made.module   = item.module.toString()
            made.location = item.location.toString()
            made.home     = item.home.toString()
            made.name     = item.name.toString()
            made.messages.resize(item.sources().files.count)
            result.add(#move made)
        }

        return result
    }

    // Lowers the program from what is known of its imports, or returns false when that does not suit its sources.
    //
    // `imports` are its modules, and `sources` start with theirs. `isAlone` tells that no other program uses these.
    mtd lower(sources: *Array!{LoweringSource}, imports: *Array!{ImportedModule}, options: LoweringOptions, isAlone: bool, result: *LoweredProgram)->bool
    {
        if not .isOpen()
        {
            return false
        }

        // A source that changes how the imported modules are written needs another memory.
        var names: HeldNames
        for ref source in sources where source.module == imports.count
        {
            names.read(source.file.text())
        }

        .names = names
        if .memory != null and .content().names != names
        {
            .isSeen = false
        }
        else if .memory == null and .isSeen and not .isBarred
        {
            .make(sources, imports, options, names, isAlone)
        }

        if .memory != null and .content().names == names
        {
            let lowering  = ref .content().lowering
            let before    = lowering.count()
            let lentCount = lowering.program.module.functions.count
            lowering.startOwn(sources.toSlice(), options)
            .note(ref lowering.program, before)
            deref result     = lowering.finish()
            result.lentCount = cast(u32, lentCount)
            return true
        }

        var lowering = Lowering{parts: ref Semantic.WholeParts}
        lowering.start(sources.toSlice(), options)
        .note(ref lowering.program, 0)
        deref result = lowering.finish()
        return true
    }
}

// The names that change the code of the imported modules when a source of the program has one of them.
private struct HeldNames
{
    borrows:  bool
    panics:   bool
    messages: bool
}

private impl HeldNames
{
    mtd read(text: string)
    {
        let bytes = cast([..] const u8, text)
        .borrows  = .borrows or Utf8.contains(bytes, "ValueBorrow")
        .panics   = .panics or Utf8.contains(bytes, "catchPanic")
        .messages = .messages or Utf8.contains(bytes, "errorAllocator")
    }
}

private impl HeldImports
{
    mtd const file(extension: string)->String => Format.toString("%.%", .path, extension)
    mtd const content()->*HeldContent         => cast(*HeldContent, unwrap .memory!.content())

    // Returns whether the files that the imported modules include did not change.
    mtd const isSame()->bool
    {
        for ref item in .content().included
        {
            if stampOfFile(item.path) != item.stamp
            {
                return false
            }
        }

        return true
    }

    // Checks the imported modules in a new memory, and writes it.
    mtd make(sources: *Array!{LoweringSource}, imports: *Array!{ImportedModule}, options: LoweringOptions, names: HeldNames, isAlone: bool)
    {
        let memory = HeldMemory.make(.useKey)
        if memory == null
        {
            return
        }

        let context  = Swag.getContext()
        let previous = context.allocator
        context.allocator = memory.allocator()
        let content = Memory.new!{HeldContent}()
        memory.setContent(content)
        content.names = names
        content.keep(imports)
        var at = 0_u64
        for ref set, i in content.sets
        {
            // The program now uses the same sources as the next ones.
            let former = unwrap imports[i].shared
            imports[i].shared = ref content.sets[i]
            for j in set.files.count
            {
                sources[at].file   = ref set.files[j]
                sources[at].syntax = ref set.units[j]
                at += 1
            }

            if isAlone
            {
                former.releaseSyntax()
            }
        }

        content.lowering.parts = ref Semantic.WholeParts
        content.lowering.startImports(sources.toSlice(), options, use: ref .use)
        content.lowering.program.optimized = {}
        for ref path in content.lowering.program.included
        {
            content.included.add({path, stampOfFile(path.toString())})
        }

        if not options.skipsValues
        {
            Semantic.judgeImports(ref content.lowering.program, options.workers, previous)
        }

        context.allocator = previous
        memory.close()
        .memory = memory
        if not isSilent(ref content.lowering.program, imports)
        {
            .isBarred = true
            .writeUse(ref .use)
            return
        }

        if memory.save(.file("held"))
        {
            .limit()
        }
    }

    // Notes what the program used of the imported modules, when the next build does not know it already.
    mtd note(program: *Semantic.Program, before: u64)
    {
        // Checking a few more functions each time costs less than making the memory again.
        let more = program.owners.count - before
        if .isBarred or .isSeen and before != 0 and more < Math.max(before / 8, 2000)
        {
            return
        }

        var use: Semantic.ImportUse
        use.read(program)
        if .isSeen and before != 0
        {
            let known = .use.functions.count
            if use.functions.count < known + Math.max(known / 8, 1000)
            {
                return
            }
        }

        // The memory made from the last file is no longer the one of this file, and the next build makes another. It is
        // not deleted here: Windows refuses that while something maps it.
        .writeUse(use)
    }

    // Returns whether another program would find the same thing in the imported modules without telling anything.
    func isSilent(program: *const Semantic.Program, imports: *const Array!{ImportedModule})->bool
    {
        if program.asksSystem or not program.printed.isEmpty()
        {
            return false
        }

        for ref item in imports
        {
            for ref messages in item.messages where not messages.items.isEmpty()
            {
                return false
            }
        }

        return true
    }

    mtd writeUse(use: *const Semantic.ImportUse)
    {
        var writer: CacheWriter
        writer.value(.state)
        writer.value(.isBarred)
        writer.value(.names)
        for list in [ref use.functions, ref use.symbols, ref use.drops, ref use.starts]
        {
            writer.value(list.count)
            for key in deref list
            {
                writer.value(key)
            }
        }

        writer.save(.file("use"))
    }

    mtd readUse()
    {
        let bytes  = catch File.readAllBytes(.file("use"))
        {
            return
        }
        var reader = CacheReader{}
        if not reader.open(bytes.toSlice()) or reader.value!{u64}() != .state
        {
            return
        }

        .isBarred = reader.value!{bool}()
        .names    = reader.value!{HeldNames}()
        for list in [ref .use.functions, ref .use.symbols, ref .use.drops, ref .use.starts]
        {
            let count = reader.count()
            list.reserve(count)
            for _ in count
            {
                list.add(reader.value!{u64}())
            }
        }

        .isSeen = not reader.isWrong
        .useKey = Hash.xxHash64(reader.bytes)
    }

    // Deletes what stopped builds left, and the oldest files when all of them take too much room.
    mtd limit()
    {
        let directory = Path.directoryName(.path) orelse ""
        var latest    = Time.Timestamp.utcNow()
        latest.addHours(-UnfinishedHours)
        deleteUnfinished(directory, latest.toDateTime())
        var entries = catch Directory.enumerate(directory, {wantDirectories: false})
        {
            return
        }
        var total   = 0_u64
        for ref entry in entries
        {
            total += entry.size
        }

        while total > HeldLimit
        {
            var oldest = Swag.U64.Max
            for ref entry, i in entries
            {
                if oldest == Swag.U64.Max or entry.lastWriteTime < entries[oldest].lastWriteTime
                {
                    oldest = i
                }
            }

            if oldest == Swag.U64.Max
            {
                return
            }

            total -= entries[oldest].size
            discard catch File.delete(entries[oldest].fullName)
            entries.removeAt(oldest)
        }
    }
}

// Deletes the files of a directory that a build began before `latest`, and never finished.
//
// The process whose number ends their name can be on another machine, and its number can be the one of another process by
// now: only the last write tells that nothing writes them any more.
func deleteUnfinished(directory: string, latest: Time.DateTime)
{
    func isNumber(text: string)->bool
    {
        for c in text where not Latin1.isDigit(c)
        {
            return false
        }

        return text.count != 0
    }

    let entries = catch Directory.enumerate(directory, {wantDirectories: false})
    {
        return
    }
    for ref entry in entries where entry.lastWriteTime < latest
    {
        let kind = Path.extension(entry.fullName) orelse ""
        if kind.count != 0 and isNumber(kind[1 until kind.count])
        {
            discard catch File.delete(entry.fullName)
        }
    }
}

private impl HeldContent
{
    // Copies the modules and their sources with the allocator of the context.
    mtd keep(imports: *const Array!{ImportedModule})
    {
        .sets.resize(imports.count)
        .spaces.resize(imports.count)
        .imports.resize(imports.count)
        for ref item, i in imports
        {
            let from = item.sources()
            let set  = ref .sets[i]
            set.prepare(from.files.count)
            for j in from.files.count
            {
                copyFile(ref set.files[j], ref from.files[j])
                copyUnit(ref set.units[j], ref from.units[j])
            }

            let made = ref .imports[i]
            .spaces[i]    = item.space
            made.space    = .spaces[i].toString()
            made.shared   = set
            made.isStatic = item.isStatic
            made.library  = item.library.toString()
            made.module   = item.module.toString()
            made.location = item.location.toString()
            made.home     = item.home.toString()
            made.name     = item.name.toString()
            made.needs.add(item.needs.toSlice())
        }
    }

    func copyFile(made: *SourceFile, from: *const SourceFile)
    {
        made.path      = from.path.toString()
        made.byteCount = from.byteCount
        made.bytes.add(from.bytes.toSlice())
    }

    func copyUnit(made: *SyntaxUnit, from: *const SyntaxUnit)
    {
        made.tokens.items.add(from.tokens.items.toSlice())
        made.tokens.longLengths.add(from.tokens.longLengths.toSlice())
        made.tokens.skipped = from.tokens.skipped
        made.tree.nodes.add(from.tree.nodes.toSlice())
        made.tree.pool.add(from.tree.pool.toSlice())
        made.tree.root = from.tree.root
    }
}
