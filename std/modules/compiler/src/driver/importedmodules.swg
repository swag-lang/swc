#global internal
#global namespace Driver

using Core

// Holds a module that another one needs, compiled from its sources in the same program.
struct ImportedModule
{
    space:    string = ""                // Namespace that holds its declarations
    needs:    Array!{u32}                // Those of the same list that it needs itself
    shared:   maybe *SourceSet           // Its sources, which the programs of a command share
    messages: Array!{DiagnosticList}     // What this program says about each source
    library:  String                     // Absolute path of the library that goes with the interface, or nothing for a module made from its sources
    isStatic: bool                       // That library is an archive
    module:   String                     // Name of the module in the imports
    location: String                     // Where an import of another module finds it
    home:     String                     // Absolute directory of the module
    name:     String                     // Name of that library in the interface
}

impl ImportedModule
{
    mtd const sources()->*const SourceSet => unwrap .shared
}

// Reads the sources of the modules that others need, once for a whole command.
#[Swag.NoCopy]
struct ImportedSources
{
    options:  *const Options
    set:      *const ModuleSet
    isShared: bool     // Several programs use the sources at once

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

    // Returns the modules that a module needs, each one after those that it needs itself. It reads the
    // sources of those that no other module needed, and changes nothing of the others, which programs can use.
    mtd importsOf(index: u32, writer: *RecordWriter)->Array!{ImportedModule}
    {
        var result: #returntype
        let closure = .set.closureOf(index)
        for other in closure
        {
            let setup    = ref .set.modules[other]
            var imported = ImportedModule{space: setup.space, shared: .sourcesOf(other, writer)}
            let above    = String.from(Path.directoryName(setup.directory) orelse "")
            imported.module   = setup.name
            imported.home     = setup.directory
            imported.location = .options.root.length and Path.equals(above, Path.combine(.options.root, "std", "modules")) ? String.from("swag@std") : above
            if setup.isInterface and setup.artifact != .Export
            {
                imported.name     = setup.config.name orelse ""
                imported.isStatic = setup.artifact == .StaticLibrary
                imported.library  = Path.combine(setup.directory, libraryFile(imported.name.toString(), setup.artifact == .StaticLibrary, .options.os))
            }

            for ref unit in imported.sources().units
            {
                imported.messages.add(#copy unit.diagnostics)
            }

            for need in .set.closureOf(other)
            {
                imported.needs.add(cast(u32, Slice.findLinear(closure.toSlice(), need)))
            }

            result.add(#move imported)
        }

        return result
    }

    private mtd sourcesOf(index: u32, writer: *RecordWriter)->*SourceSet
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
            let setup  = ref .set.modules[index]
            let source = Path.combine(setup.directory, "src")
            let cached = ref .caches[index]
            if .cache.length and setup.kept.isEmpty() and Directory.exists(source)
            {
                cached.open(.cache, .options, source, .script != null ? .script.stampOfSources(source) : 0)
                if not .options.isRebuild and cached.load(ref .read[index], .options.workers)
                {
                    return ref .read[index]
                }
            }

            var everything: Options     // Selects every source
            var paths:      Array!{String}
            everything.directory = .options.directory
            if not setup.kept.isEmpty()
            {
                paths = setup.kept
            }
            else if Directory.exists(source)
            {
                appendDirectory(ref paths, ref everything, source, writer)
            }

            let read = ref .read[index]
            read.load(paths.toSlice(), .options.workers, {os: .options.os, command: .Build})

            // The first question about a line looks for all of them, which must not happen while programs share them.
            if .isShared
            {
                forEachIndex(paths.count, .options.workers, func|read|(i: u64)
                {
                    discard read.files[i].locationOf(0)
                })
            }

            .keep(read, cached)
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
