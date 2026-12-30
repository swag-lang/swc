#global internal
#global namespace Driver

using Core

// Writes in the sources of a module the clauses that its signatures lack, for `fix --clauses`.
//
// What a clause says comes from the analyses of `sema`. The sources change only when the module has no error.
struct ClauseWriter
{
    options: *const Options
    writer:  *RecordWriter
}

impl ClauseWriter
{
    mtd run()->s32
    {
        var options = deref .options
        options.command   = .Sema
        options.isRebuild = true
        var set: ModuleSet
        if not set.load(ref options, .writer)
        {
            return ExitCode.CompileError
        }

        let index    = set.order.back()
        let setup    = ref set.modules[index]
        let paths    = setup.sources(ref options, .writer)
        var proposal: Semantic.ClauseProposal
        var imported = ImportedSources{ref options, ref set}
        var program  = SourceProgram{
            options: ref options,
            writer: .writer,
            name: setup.name,
            space: setup.space,
            config: ref setup.config,
            home: setup.directory,
            loaded: setup.loaded.toSlice(),
            proposal: ref proposal}
        program.imports = imported.importsOf(index, .writer)
        if not .writer.errorCount
        {
            program.prepare(paths.toSlice())
        }

        if .writer.errorCount
        {
            return ExitCode.CompileError
        }

        return .apply(ref proposal)
    }

    private mtd apply(proposal: *const Semantic.ClauseProposal)->s32
    {
        var files:   Array!{EditedFile}
        var texts:   Array!{Array!{u8}}
        var clauses: u64
        for ref item in proposal.items
        {
            var place = 0_u64
            while place < files.count and files[place].path != item.path
            {
                place += 1
            }

            if place == files.count
            {
                var bytes = catch File.readAllBytes(item.path)
                {
                    return .refuse(item.path, "the file cannot be read")
                }

                files.add(EditedFile{path: item.path, digest: digestOf(bytes.toSlice())})
                texts.add(#move bytes)
            }

            clauses += item.texts.count
            files[place].add(SourceEdit{item.offset, item.offset, clauseLines(item, texts[place].toSlice())})
        }

        for ref file, i in files
        {
            let because = file.applyTo(ref texts[i])
            if because.length
            {
                return .refuse(file.path, because)
            }
        }

        for ref file, i in files where not .options.isDryRun
        {
            catch File.writeAllBytes(file.path, texts[i].toSlice())
            {
                return .refuse(file.path, "the file cannot be written")
            }
        }

        var text = String.from(.options.isDryRun ? "Would write:\n" : "Written:\n")
        appendField(ref text, "Clauses", Format.toString("% in %", clauses, countText(files.count, "file")))
        appendField(ref text, "Functions", Format.toString("%", proposal.items.count))
        if proposal.unknown
        {
            appendField(ref text, "Not known", Format.toString("%, whose body calls what the analyses cannot follow", countText(proposal.unknown, "function")))
        }

        if proposal.unnamed
        {
            appendField(ref text, "Left out", Format.toString("%, with a place that has no name there", countText(proposal.unnamed, "function")))
        }

        if not .options.isSilent
        {
            .writer.write(text)
        }

        return ExitCode.Success
    }

    private mtd refuse(path, because: string)->s32
    {
        .writer.error("cmd_err_invalid_file", Format.toString("cannot use file '%': %", displayPath(.options.directory, path), because))
        return ExitCode.CommandError
    }
}

// Returns the lines of some clauses, four columns after the line that their signature starts on.
private func clauseLines(item: *const Semantic.ProposedClauses, bytes: [..] const u8)->String
{
    var first = cast(u64, item.start)
    while first > 0 and bytes[first - 1] != '\n'_u8
    {
        first -= 1
    }

    var last = first
    while last < bytes.count and bytes[last] == ' '_u8
    {
        last += 1
    }

    let newLine = Utf8.contains(bytes, "\r\n") ? "\r\n" : "\n"
    var result: String
    var previous = ""
    for ref text in item.texts
    {
        let line = text.toString()
        let head = groupHead(line)
        if head.count and head == previous
        {
            result.append(", ")
            result.append(line[head.count until line.count])
        }
        else
        {
            result.append(newLine)
            result.append(cast(string, bytes[first until last]))
            result.append("    where ")
            result.append(line)
        }

        previous = head
    }

    return result
}

// Adjacent generated clauses with the same head can share its spelling.
private func groupHead(text: string)->string
{
    if text == "ends tls"
    {
        return ""
    }

    for head in ["ends any ", "ends "] where Utf8.startsWith(text, head)
    {
        return head
    }

    const Keeps = " keeps "
    let keeps = Utf8.indexOf(text, Keeps)
    return keeps == Swag.U64.Max ? "" : text[0 until keeps + Keeps.count]
}
