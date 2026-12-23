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

    private
    {
        read:   Array!{SourceSet}     // One for each module of the set
        isRead: Array!{bool}
    }
}

impl ImportedSources
{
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
        }

        if not .isRead[index]
        {
            .isRead[index] = true
            var everything: Options     // Selects every source
            var paths:      Array!{String}
            everything.directory = .options.directory
            let source = Path.combine(.set.modules[index].directory, "src")
            if Directory.exists(source)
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
        }

        return ref .read[index]
    }
}
