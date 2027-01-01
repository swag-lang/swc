#global public
#global namespace Driver

using Core

// Name of the file that a directory holds to change the layout of the sources in it and below.
const FormatConfigName = ".swc-format"

// Holds the layout options of one directory.
private struct DirectoryLayout
{
    directory: String
    options:   Formatting.Options
}

// Finds the layout options of sources from the `.swc-format` files of their directories.
//
// The options of a directory are those of its parent, changed by its own file. The options of the topmost
// one are these of `base`.
struct FormatLayouts
{
    public
    {
        directory: String     // Directory left out of the shown paths
        base:      Formatting.Style = .Swag     // Layout that every file changes
    }

    private
    {
        layouts: Array!{DirectoryLayout}     // One for each directory that was asked for, and for its parents
        texts:   Array!{Own!{Array!{u8}}}          // Owners keep the config bytes in place for the options that view them
    }
}

impl FormatLayouts
{
    // Returns the position of the options of `directory` for [[Compiler.Driver.FormatLayouts.options]], or
    // `Swag.U64.Max` after it has reported a file that is wrong.
    mtd find(directory: string, writer: *RecordWriter)->u64
        where ends .layouts
        where ends .texts
    {
        for ref layout, i in .layouts where layout.directory == directory
        {
            return i
        }

        var options = Formatting.Options.of(.base)
        let parent  = Path.directoryName(directory) orelse ""
        if parent.count and parent != directory
        {
            let above = .find(parent, writer)
            if above == Swag.U64.Max
            {
                return Swag.U64.Max
            }

            options = .layouts[above].options
        }

        if not .apply(ref options, Path.combine(directory, FormatConfigName), writer)
        {
            return Swag.U64.Max
        }

        .layouts.add({String.from(directory), options})
        return .layouts.count - 1
    }

    // Returns the options that [[Compiler.Driver.FormatLayouts.find]] found.
    //
    // The address is valid until the next search.
    mtd const options(index: u64)->*const Formatting.Options
        where result keeps .layouts => ref .layouts[index].options

    private mtd apply(options: *Formatting.Options, path: string, writer: *RecordWriter)->bool
        where ends .texts
    {
        if not File.exists(path)
        {
            return true
        }

        let shown = displayPath(.directory, path)
        var bytes = catch File.readAllBytes(path)
        {
            writer.error("cmd_err_config_read_failed", Format.toString("cannot read config file '%'", shown))
            return false
        }

        .texts.add(Own!{Array!{u8}}.create(#move bytes))
        let text = .texts[.texts.count - 1].getMutable()
        catch options.load(Swag.makeString(text.buffer, text.count)) as failure
        {
            if failure is Formatting.ConfigError as error
            {
                writer.error("cmd_err_config_invalid_entry", Format.toString("cannot apply config entry at '%:%': %", shown, error.line, error.message))
            }

            return false
        }

        return true
    }
}

// Tells what happened to a source.
private enum FormatOutcome: u8
{
    Unchanged
    Rewritten
    SyntaxError
    ReadError
    WriteError
}

private struct FormatResult
{
    outcome: FormatOutcome
    place:   SourceLocation     // First syntax error
}

// Writes the canonical layout of the sources back to their files.
//
// A source that does not parse stays as it is, which is an error unless its options keep every source. An error in a `.swc-format` file is found before any source is
// written.
func formatSources(options: *const Options, paths: [..] const String, writer: *RecordWriter)
{
    var watch: Time.Stopwatch
    watch.start()

    let root    = options.directory.toString()
    var layouts = FormatLayouts{directory: String.from(root), base: options.formatStyle}
    var selected: Array!{string}
    var places:   Array!{u64}
    for path in paths where isVisible(options, path.toString())
    {
        let directory = absolutePath(root, Path.directoryName(path.toString()) orelse ".")
        let place     = layouts.find(directory, writer)
        if place == Swag.U64.Max
        {
            writer.stage("format", .Error, [], watch.elapsedMicroseconds())
            return
        }

        selected.add(path.toString())
        places.add(place)
    }

    var results: Array!{FormatResult}
    results.resize(selected.count)
    let isDryRun = options.isDryRun
    forEachIndex(selected.count, options.workers, func|ref selected, ref places, ref layouts, ref results, isDryRun|(index: u64)
    {
        results[index] = formatSource(selected[index], layouts.options(places[index]), isDryRun)
    })

    var rewritten, invalid = 0_u64
    for result, i in results
    {
        switch result.outcome
        {
        case .Unchanged:
            break

        case .Rewritten:
            rewritten += 1

        case .SyntaxError:
            invalid += 1
            if not layouts.options(places[i]).keepsSource()
            {
                let place = Format.toString("%:%:%", displayPath(root, selected[i]), result.place.line, result.place.column)
                writer.error("cmd_err_format_failed", Format.toString("cannot format '%': the source does not parse", place))
            }

        case .ReadError:
            writer.error("cmd_err_format_failed", Format.toString("cannot format '%': the file cannot be read", displayPath(root, selected[i])))

        case .WriteError:
            writer.error("cmd_err_format_failed", Format.toString("cannot format '%': the file cannot be written", displayPath(root, selected[i])))
        }
    }

    if writer.errorCount
    {
        writer.stage("format", .Error, [], watch.elapsedMicroseconds())
        return
    }

    var summary = selected.isEmpty() ? String.from("no source files selected") : countText(selected.count, "file")
    if rewritten
    {
        summary.appendFormat(", %", countText(rewritten, "rewritten file"))
    }

    if invalid
    {
        summary.appendFormat(", %", countText(invalid, "parse-error file"))
    }

    writer.stage("format", .Ok, [summary.toString()], watch.elapsedMicroseconds())
}

private func formatSource(path: string, options: *const Formatting.Options, isDryRun: bool)->FormatResult
{
    var file = catch SourceFile.fromFile(path)
    {
        return {outcome: .ReadError}
    }

    var formatter: Formatting.Formatter
    let text = formatter.format(ref file, options)
    if not text
    {
        for ref item in formatter.unit.diagnostics.items where item.severity == .Error
        {
            return {.SyntaxError, file.locationOf(item.start)}
        }

        return {outcome: .SyntaxError}
    }

    if text == file.text()
    {
        return {outcome: .Unchanged}
    }

    if not isDryRun
    {
        discard catch File.writeAllText(path, text)
        {
            return {outcome: .WriteError}
        }
    }

    return {outcome: .Rewritten}
}

// Returns whether a source is named by itself, or is outside the hidden directories of the others.
private func isVisible(options: *const Options, path: string)->bool
{
    let root = options.directory.toString()
    for file in options.files where Path.equals(absolutePath(root, file.toString()), absolutePath(root, path))
    {
        return true
    }

    let whole = absolutePath(root, path)
    var start = 0_u64
    for directory in options.directories
    {
        let above = absolutePath(root, directory.toString())
        if Utf8.startsWith(cast([..] const u8, whole), above.toString())
        {
            start = above.length
        }
    }

    for part in Tokenize.split(whole[start until whole.count], '/'_u8)
    {
        if part.count > 1 and part[0] == '.' and part != ".."
        {
            return false
        }
    }

    return true
}

// Shows the layout of the first directory that the options name, as a complete configuration file.
internal func showLayout(options: *const Options, writer: *RecordWriter)->s32
{
    var place = String.from(options.directory)
    if options.files.count
    {
        place = Path.directoryName(absolutePath(options.directory, options.files[0])) orelse ""
    }
    else if options.directories.count
    {
        place = absolutePath(options.directory, options.directories[0])
    }
    else if options.module.length
    {
        place = absolutePath(options.directory, options.module)
    }

    var layouts = FormatLayouts{directory: options.directory, base: options.formatStyle}
    let found   = layouts.find(place, writer)
    if found == Swag.U64.Max
    {
        return ExitCode.CommandLine
    }

    writer.write(layouts.options(found).toText())
    return ExitCode.Success
}
