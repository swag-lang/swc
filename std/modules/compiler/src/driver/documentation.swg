#global internal
#global namespace Driver

using Core

// Holds the sources of a module that the documentation reads.
private struct DocumentedSources
{
    set:     SourceSet
    sources: Array!{Doc.Source}
}

// Holds the pages of one module, made apart from the others.
private struct DocumentedModule
{
    imports:   Array!{Doc.Import}
    guides:    Array!{SourceFile}
    extras:    Array!{SourceFile}     // Texts and sources that have their own page
    pages:     Array!{Doc.Page}
    fileCount: u64     // Number of sources read for the pages
    elapsed:   u64
    missing:   String     // File of a page that cannot be read, or nothing
    hasFailed: bool       // A source is wrong, so that there is no page
}

private impl DocumentedSources
{
    mtd load(paths: [..] const String, options: *const Options, isRuntime: bool)
    {
        .set.load(paths, options.workers, {os: options.os, allowReserved: isRuntime})
        for ref file, i in .set.files
        {
            .sources.add({file, ref .set.units[i]})
        }
    }

    mtd const hasErrors()->bool
    {
        for ref unit, i in .set.units
        {
            if .set.failure(i).count or unit.diagnostics.hasErrors()
            {
                return true
            }
        }

        return false
    }
}

// Makes the documentation of the modules of a command.
//
// Every source is read once, then the pages of each module are made on their own thread. The first module also
// gives its look to the page of the runtime.
#[Swag.NoCopy]
struct DocumentationWriter
{
    options:  *const Options
    writer:   *RecordWriter
    set:      *const ModuleSet
    imported: ImportedSources     // Sources for the modules that have to be compiled

    private
    {
        runtime: DocumentedSources
        read:    Array!{DocumentedSources}     // One for each module of the set
        results: Array!{DocumentedModule}      // One for each module of the order
        sharing: Swag.Mutex     // Held to read the sources in `imported`
    }
}

impl DocumentationWriter
{
    // Makes and writes the pages of every module, with their records, and returns how many modules have theirs.
    mtd run()->u64
    {
        var watch: Time.Stopwatch
        watch.start()
        .load()
        let loading = watch.elapsedMicroseconds()
        .results.resize(.set.order.count)
        if .set.order.isEmpty()
        {
            return 0
        }

        forEachIndex(.set.order.count, .options.workers, func|var owner = me|(index: u64)
        {
            owner.makePages(index)
        })

        // The last lines give the details of a command that has only one module.
        let isAlone = .set.order.count == 1
        var done    = 0_u64
        for ref result, i in .results
        {
            let setup  = ref .set.modules[.set.order[i]]
            let errors = .writer.errorCount
            let files  = countText(result.fileCount, "file")
            if isAlone
            {
                let tokens = Format.toString("% tokens", .countTokens(.set.order[i]))
                .writer.stage("syntax", result.hasFailed ? .Error : .Ok, [files.toString(), tokens.toString()], loading)
            }

            if result.hasFailed
            {
                .report(ref .read[.set.order[i]].set, result.missing)
            }
            else
            {
                .writePages(ref setup.config.genDoc, result)
            }

            let isDone = .writer.errorCount == errors
            done += isDone ? 1 : 0
            if isAlone and not result.hasFailed
            {
                let pages = countText(result.pages.count, "page")
                .writer.stage("doc", isDone ? .Ok : .Error, [isDone ? pages.toString() : ""], result.elapsed)
            }

            if .options.workspace.length
            {
                let first = isDone and result.pages.count and setup.config.genDoc.kind != .None ? result.pages[0].name.toString() : ""
                .writer.stage("module", isDone ? .Ok : .Error, [setup.name.toString(), files.toString(), first], result.elapsed)
            }
        }

        return done
    }

    // Returns how many tokens the sources of a module have, with those of the modules that it needs and of the runtime.
    private mtd const countTokens(module: u32)->u64
    {
        func count(sources: *const DocumentedSources)->u64
        {
            var result = 0_u64
            for ref unit in sources.set.units
            {
                result += unit.tokens.items.count
            }

            return result
        }

        var result = count(ref .runtime) + count(ref .read[module])
        for other in .set.closureOf(module)
        {
            result += count(ref .read[other])
        }

        return result
    }

    // Reports why a module has no page.
    private mtd report(set: *SourceSet, missing: string)
    {
        for ref file, i in set.files
        {
            if set.failure(i).count
            {
                .writer.error("cmd_err_invalid_file", Format.toString("cannot use file '%': %", displayPath(.options.directory, file.path), set.failure(i)))
            }

            .writer.diagnostics(file, ref set.units[i].diagnostics)
        }

        if missing.count
        {
            .writer.error("cmd_err_invalid_file", Format.toString("cannot use file '%': path does not exist", displayPath(.options.directory, missing)))
        }
    }

    // Reads the sources of every module, and those of the runtime.
    private mtd load()
    {
        var everything: Options     // Selects every source
        var runtime:    Array!{String}
        everything.directory = .options.directory
        if .options.root.length
        {
            let directory = Path.combine(.options.root, "runtime")
            if Directory.exists(directory)
            {
                appendDirectory(ref runtime, ref everything, directory, .writer)
            }
        }

        .runtime.load(runtime.toSlice(), .options, true)
        .read.resize(.set.modules.count)
        for ref setup, i in .set.modules
        {
            var paths: Array!{String}
            let source = Path.combine(setup.directory, "src")
            if .isNeeded(cast(u32, i)) and Directory.exists(source)
            {
                appendDirectory(ref paths, setup.isExternal ? ref everything : .options, source, .writer)
            }

            .read[i].load(paths.toSlice(), .options, false)
        }
    }

    // Returns whether a module has pages, or can be the target of a link.
    private mtd const isNeeded(index: u32)->bool
    {
        for target in .set.order
        {
            if target == index or Slice.findLinear(.set.closureOf(target).toSlice(), index) != Swag.U64.Max
            {
                return true
            }
        }

        return false
    }

    private mtd makePages(index: u64)
    {
        var watch: Time.Stopwatch
        watch.start()
        defer .results[index].elapsed = watch.elapsedMicroseconds()

        let result  = ref .results[index]
        let setup   = ref .set.modules[.set.order[index]]
        let sources = ref .read[.set.order[index]]
        var options = Doc.Options{settings: setup.config.genDoc, artifactName: setup.name}
        if .options.styleSheet.length
        {
            options.settings.css = .options.styleSheet.toString()
        }

        result.fileCount = sources.sources.count + .runtime.sources.count
        for module in .set.closureOf(.set.order[index])
        {
            result.fileCount += .read[module].sources.count
            result.imports.add({name: .set.modules[module].space, space: .set.modules[module].space, sources: .read[module].sources.toSlice()})
        }

        result.hasFailed = sources.hasErrors()
        if result.hasFailed
        {
            return
        }

        switch setup.config.genDoc.kind
        {
        case .None:     break
        case .Api:      .makeApi(result, setup, sources, ref options, .set.order[index])
        case .Examples: .makeExamples(result, sources, options)
        case .Pages:    .makeSources(result, setup, ref options)
        }

        if index == 0 and .runtime.sources.count
        {
            .makeRuntime(result, options)
        }
    }

    private mtd makeApi(result: *DocumentedModule, setup: *const ModuleSetup, sources: *const DocumentedSources, options: *const Doc.Options, module: u32)
    {
        var guides: Array!{*const SourceFile}
        .readGuides(result, setup)
        for ref guide in result.guides
        {
            guides.add(guide)
        }

        result.imports.add({name: "Swag", sources: .runtime.sources.toSlice()})
        var facts: DocumentedFacts
        var input = Doc.Input{sources: sources.sources.toSlice(), space: setup.space, directory: setup.directory}
        input.imports = result.imports.toSlice()
        input.guides  = guides.toSlice()
        input.header  = ref setup.file
        input.address = setup.config.repoPath orelse ""
        input.os      = .options.os
        var model = Doc.makeModel(ref input)
        if model.unread + model.inexact + model.unknown != 0
        {
            // Compiling takes much longer than reading, so only a module that asks something is.
            .readFacts(ref facts, setup, sources, module)
            input.semantics = cast(Doc.ISemantics, ref facts)
            model = Doc.makeModel(ref input)
        }

        result.pages.add(Doc.makeApiPage(ref model, ref input, options))
    }

    // Compiles a module, whose errors leave what they touch without an answer.
    private mtd readFacts(facts: *DocumentedFacts, setup: *const ModuleSetup, sources: *const DocumentedSources, module: u32)
    {
        var silent = RecordWriter{output: func(text: string) { discard text }, isSilent: true}
        var paths: Array!{String}
        for ref file in sources.set.files
        {
            paths.add(file.path)
        }

        var program = SourceProgram{
            options: .options,
            writer: ref silent,
            name: setup.name,
            space: setup.space,
            config: ref setup.config,
            home: setup.directory,
            loaded: setup.loaded.toSlice(),
            facts: ref facts.facts}
        scope
        {
            .sharing.lock()
            defer .sharing.unlock()
            program.imports = .imported.importsOf(module, ref silent)
        }

        facts.sources = sources.sources.toSlice()
        facts.first   = program.readFacts(paths.toSlice())
    }

    private mtd makeRuntime(result: *DocumentedModule, options: Doc.Options)
    {
        var look = options
        look.settings.outputName   = "swag.runtime"
        look.settings.titleContent = "Swag Runtime"
        var input = Doc.Input{sources: .runtime.sources.toSlice(), isRuntime: true, os: .options.os}
        let model = Doc.makeModel(ref input)
        result.pages.add(Doc.makeApiPage(ref model, ref input, ref look))
    }

    private mtd makeExamples(result: *DocumentedModule, sources: *const DocumentedSources, options: Doc.Options)
    {
        var look = options
        if not look.settings.titleContent.count
        {
            look.settings.titleContent = "Swag Examples"
        }

        var files: Array!{*const SourceFile}
        for ref file in sources.set.files
        {
            files.add(file)
        }

        result.pages.add(Doc.makeExamplesPage(files.toSlice(), ref look))
    }

    // Makes one page for each text and each source of `src`, then for those that the settings add.
    private mtd makeSources(result: *DocumentedModule, setup: *const ModuleSetup, options: *const Doc.Options)
    {
        var paths: Array!{String}
        let entries = catch Directory.enumerateFiles(Path.combine(setup.directory, "src"), recurse: true) orelse {}
        for ref entry in entries
        {
            let path = entry.fullName.toString()
            if Path.hasExtension(path, ".md") or
               Path.hasExtension(path, ".swg") or
               Path.hasExtension(path, ".swgs")
            {
                paths.add(path)
            }
        }

        paths.sort(func(a, b) => Utf8.compare(a, b))
        for part in Tokenize.split(setup.config.genDoc.morePages orelse "", ';'_u8) where Latin1.trim(part).count
        {
            paths.add(absolutePath(setup.directory, Latin1.trim(part)))
        }

        for ref path in paths
        {
            var file = catch SourceFile.fromFile(path.toString())
            {
                result.missing   = path
                result.hasFailed = true
                result.pages.clear()
                return
            }

            result.pages.add(Doc.makeSourcePage(ref file, options))
        }
    }

    private mtd readGuides(result: *DocumentedModule, setup: *const ModuleSetup)
    {
        let directory = Path.combine(setup.directory, "help")
        if not Directory.exists(directory)
        {
            return
        }

        var paths: Array!{String}
        let entries = catch Directory.enumerateFiles(directory, recurse: true) orelse {}
        for ref entry in entries where Path.hasExtension(entry.fullName, ".md")
        {
            paths.add(entry.fullName)
        }

        paths.sort(func(a, b) => Utf8.compare(a, b))
        for ref path in paths
        {
            var file = catch SourceFile.fromFile(path.toString())
            {
                continue
            }

            result.guides.add(#move file)
        }
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Files

    // Writes the pages of a module and the style sheet that they name.
    private mtd writePages(settings: *const Swag.Build.GenDoc, result: *DocumentedModule)
    {
        if not .options.hasPages
        {
            return
        }

        let directory = pageDirectoryOf(.options)
        let named     = .options.styleSheet.length ? .options.styleSheet.toString() : settings.css orelse ""
        let style     = named.count ? named : "style.css"
        let path      = absolutePath(directory, style, resolveParentLinks: false)
        let isInside  = Utf8.startsWith(cast([..] const u8, path), directory) and
                        path.length > directory.length and
                        Path.isDirectorySeparator(path[directory.length])
        if Path.isRooted(style) or Utf8.contains(cast([..] const u8, style), "://")
        {
            .refuse(style, "the stylesheet path must be relative to the documentation output directory")
            return
        }

        if not isInside
        {
            .refuse(path, "the stylesheet path must stay inside the documentation output directory")
            return
        }

        if not .writeFile(path, Doc.styleSheet())
        {
            return
        }

        for ref page in result.pages
        {
            if not .writeFile(Path.combine(directory, page.name), page.html)
            {
                return
            }
        }
    }

    // Writes a file, unless the one that is there already has the same content.
    private mtd writeFile(path, content: string)->bool
    {
        let known = catch File.readAllBytes(path) orelse {}
        if known.count == content.count and Swag.makeString(known.buffer, known.count) == content
        {
            return true
        }

        if not writeProgram(path, cast([..] const u8, content), false)
        {
            .refuse(path, "the system refuses it")
            return false
        }

        return true
    }

    private mtd refuse(path, because: string)
    {
        .writer.error("cmd_err_doc_file_write_failed", Format.toString("cannot write documentation file '%': %", displayPath(.options.directory, path), because))
    }
}

// Returns the directory where the options ask for the documentation.
private func pageDirectoryOf(options: *const Options)->String
{
    if options.pageDirectory.length
    {
        return absolutePath(options.directory, options.pageDirectory, resolveParentLinks: false)
    }

    let place = options.workspace.length ? options.workspace.toString() : options.module.toString()
    return absolutePath(absolutePath(options.directory, place), ".output/doc")
}
