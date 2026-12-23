#global internal
#global namespace Driver

using Core

// Holds a module that another one needs, compiled from its sources in the same program.
struct ImportedModule
{
    space:  string = ""          // Namespace that holds its declarations
    needs:  Array!{u32}          // Those of the same list that it needs itself
    shared: maybe *SourceSet     // Its sources, which the programs of a command share
}

impl ImportedModule
{
    mtd const sources()->*SourceSet => unwrap .shared
}

// Reads the sources of the modules that others need, once for a whole command.
#[Swag.NoCopy]
struct ImportedSources
{
    options: *const Options
    writer:  *RecordWriter
    set:     *const ModuleSet

    // Directory that keeps the syntax of the modules for the next command, or nothing.
    cache: String

    // What is known of the script that imports them.
    script: maybe *const ScriptCache

    private
    {
        read:    Array!{SourceSet}     // One for each module of the set
        isRead:  Array!{bool}
        caches:  Array!{SyntaxCache}
        writing: Swag.TaskGroup     // Fills the cache
    }
}

impl ImportedSources
{
    mtd opDrop()
    {
        .writing.wait()
    }

    // Returns the modules that a module needs, each one after those that it needs itself.
    mtd importsOf(index: u32)->Array!{ImportedModule}
    {
        var result: #returntype
        let closure = .set.closureOf(index)
        for other in closure
        {
            let setup    = ref .set.modules[other]
            var imported = ImportedModule{space: setup.space, shared: .sourcesOf(other)}
            for need in .set.closureOf(other)
            {
                imported.needs.add(cast(u32, Slice.findLinear(closure.toSlice(), need)))
            }

            result.add(#move imported)
        }

        return result
    }

    private mtd sourcesOf(index: u32)->*SourceSet
    {
        // The sets keep their address: the array has its final size from the start.
        if .read.isEmpty()
        {
            .read.resize(.set.modules.count)
            .isRead.resize(.set.modules.count)
            .caches.resize(.set.modules.count)
        }

        if not .isRead[index]
        {
            .isRead[index] = true
            let source = Path.combine(.set.modules[index].directory, "src")
            let cached = ref .caches[index]
            if .cache.length and Directory.exists(source)
            {
                cached.open(.cache, .options, source, .script != null ? .script.stampOfSources(source) : 0)
                if cached.load(ref .read[index], .options.workers)
                {
                    return ref .read[index]
                }
            }

            var everything: Options     // Selects every source
            var paths:      Array!{String}
            everything.directory = .options.directory
            if Directory.exists(source)
            {
                appendDirectory(ref paths, ref everything, source, .writer)
            }

            .read[index].load(paths.toSlice(), .options.workers, {os: .options.os, command: .Build})
            .keep(ref .read[index], cached)
        }

        return ref .read[index]
    }

    // Writes the syntax of a module for the next command. What the program reports later is not a part of it.
    private mtd keep(sources: *const SourceSet, cached: *const SyntaxCache)
    {
        if not cached.isOpen() or not SyntaxCache.accepts(sources)
        {
            return
        }

        if .options.workers == 1
        {
            cached.save(sources)
            return
        }

        let write: func||() = func|sources, cached|() { cached.save(sources) }
        .writing.spawn(write)
    }
}
