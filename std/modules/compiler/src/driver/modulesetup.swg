#global internal
#global namespace Driver

using Core

// Holds one `#import` of a module.
struct ModuleImport
{
    name:     String     // Name of the module
    location: String     // Where to find it, or nothing for the same workspace
    start:    u32        // Range of the import in `module.swg`
    length:   u32
}

// Holds what the `module.swg` of a module states.
//
// The file is a program of its own, which runs before the module is compiled: it names the modules to import, and its
// `#run` blocks change the build configuration that `Swag.compiler` gives them.
struct ModuleSetup
{
    name:      String         // Name of the directory of the module
    directory: String         // Absolute path of the module
    file:      SourceFile     // Text of `module.swg`
    unit:      SyntaxUnit     // Tokens and syntax of `module.swg`
    imports:   Array!{ModuleImport}
    loaded:    Array!{String}        // Absolute paths of the sources that `#load` adds to those of the module
    config:    Swag.Build.Config     // What the setup chose, whose texts are in `texts`
    texts:     Array!{u8}
    artifact:  Artifact = .Default     // Kind of file that the module asks for
    space:     String     // Namespace that holds the declarations of the module
    outputs:   String     // Absolute path of the directory of the written files that the command line gives, or nothing
    work:      String     // Same for the work directory

    isIgnored:    bool               // The commands on the workspace leave the module out
    isExternal:   bool               // Only read because another module needs it
    isInterface:  bool               // The directory holds the interface of the module, which its library goes with
    kept:         Array!{String}     // Absolute paths of the only sources to take from it, or nothing for all of them
    isScript:     bool               // `directory` is the path of a script, which has its own imports
    dependencies: Array!{u32}        // Modules of its imports in the [[Compiler.Driver.ModuleSet]]
}

impl ModuleSetup
{
    // Reads the imports of the script.
    //
    // The compilation of the script reports the errors of its syntax and those of its other declarations.
    mtd loadScript(options: *const Options, writer: *RecordWriter)
    {
        .file = catch SourceFile.fromFile(.directory)
        {
            return
        }
        .unit.parse(ref .file)
        if not .unit.diagnostics.hasErrors()
        {
            var reader = ImportReader{setup: me, file: ref .file, unit: ref .unit}
            reader.read()
            .loadSources(ref reader, options, writer)
        }
    }

    // Finds the sources that `#load` names, with those that they load and the modules that they import.
    private mtd loadSources(reader: *const ImportReader, options: *const Options, writer: *RecordWriter)
    {
        for ref item in reader.loads
        {
            let path = absolutePath(Path.directoryName(reader.file.path) orelse "", item.name)
            if Slice.findLinear(.loaded.toSlice(), path) != Swag.U64.Max
            {
                continue
            }

            var file: SourceFile
            var unit: SyntaxUnit
            file = catch SourceFile.fromFile(path)
            {
                writer.error("cmd_err_invalid_file", Format.toString("cannot use file '%': path does not exist", displayPath(options.directory, path)))
                continue
            }

            // The compilation of the module reports the errors of its syntax.
            .loaded.add(path)
            unit.parse(ref file)
            if unit.diagnostics.hasErrors()
            {
                continue
            }

            // What reports a missing module only knows the setup.
            let first  = .imports.count
            let origin = reader.origin orelse item
            var inner  = ImportReader{setup: me, file: ref file, unit: ref unit, origin: origin}
            inner.read()
            for i in first until .imports.count
            {
                .imports[i].start  = origin.start
                .imports[i].length = origin.length
            }

            .loadSources(ref inner, options, writer)
        }
    }

    // Reads the `module.swg` of a directory, and returns whether it is accepted.
    mtd load(directory: string, options: *const Options, writer: *RecordWriter)->bool
    {
        .directory = directory
        .name      = .isInterface ? .name : String.from(Path.fileName(directory) orelse "")
        .space     = spaceNamed(.name.toString())

        let isNamed = not .isExternal and options.moduleFile.length != 0
        let path    = isNamed ? absolutePath(options.directory, options.moduleFile) : Path.combine(directory, "module.swg")
        .file = catch SourceFile.fromFile(path)
        {
            writer.error("cmd_err_invalid_file", Format.toString("cannot use file '%': path does not exist", displayPath(options.directory, path)))
            return false
        }

        var lexical: LexOptions
        if options.command == .Audit
        {
            lexical.os      = options.os
            lexical.command = options.readsTests() ? .Test : .Build
        }

        .unit.parse(ref .file, lexical)
        if .unit.diagnostics.hasErrors()
        {
            var text: String
            let list  = ref .unit.diagnostics
            var first = 0_u64
            while first < list.items.count
            {
                let next = nextDiagnostic(list, first)
                appendDiagnostic(ref text, options.directory, ref .file, list.items[first until next])
                writer.errorCount += list.items[first].severity == .Error ? 1 : 0
                first = next
            }

            writer.write(text)
            return false
        }

        if isReadOnly(options.command)
        {
            // These commands need no meaning: the imports only give an order to the modules.
            var reader = ImportReader{setup: me, file: ref .file, unit: ref .unit}
            reader.read()
            return true
        }

        if not .evaluate(options, writer)
        {
            return false
        }

        // Running the setup gave the imports.
        var known  = #move .imports
        var reader = ImportReader{setup: me, file: ref .file, unit: ref .unit}
        reader.read()
        .imports = #move known
        .loadSources(ref reader, options, writer)
        return true
    }

    // Checks the setup and runs it, then keeps the configuration that it leaves. Returns whether it is right.
    private mtd evaluate(options: *const Options, writer: *RecordWriter)->bool
    {
        var printed: Printed
        printed.write = writer.output
        var config = presetOf(options)
        .outputs = options.outputDirectory.length ? absolutePath(options.directory, options.outputDirectory) : String{}
        .work    = options.workDirectory.length ? absolutePath(options.directory, options.workDirectory) : String{}
        let warnings = WarningNames.of(options)
        if not .isExternal
        {
            .space             = options.moduleNamespace.length ? options.moduleNamespace : .space
            config.name        = options.artifactName.length ? options.artifactName : .name
            config.outDir      = .outputs
            config.workDir     = .work
            config.backendKind = kindOf(options.artifact)
        }
        else
        {
            config.name = .name
        }

        config.moduleNamespace = .space
        let sources = [LoweringSource{ref .file, ref .unit}]
        var lowered = lowerSources(sources, {
            isSetup: true,
            target: options.os,
            hasTests: options.command == .Test and not options.isDelivery,
            isDevmode: options.configuration != .Release,
            configuration: configurationName(options.configuration),
            config: ref config,
            warnings: .isExternal ? {} : warnings.views(),
            cpu: options.cpuName(),
            tags: options.tags.toSlice(),
            context: cast(u64, ref printed)})
        let errors = writer.errorCount
        let isSeen = not .isExternal or .unit.diagnostics.hasErrors()
        if isSeen
        {
            writer.diagnostics(ref .file, ref .unit.diagnostics)
        }

        if writer.errorCount != errors or lowered.errorCount != 0
        {
            return false
        }

        for ref item in lowered.imports
        {
            .imports.add({item.name, item.location, item.start, item.length})
        }

        // What does not ask for the configuration leaves the one of a program.
        var kept:   Array!{u32}
        var hasRun: bool
        for ref entry in lowered.entries where entry.kind == .Need or entry.kind == .Run
        {
            kept.add(entry.function)
            hasRun = hasRun or entry.kind == .Run
        }

        var runner: ProgramRunner
        if hasRun
        {
            let moved = removeUnusedFunctions(ref lowered.module, kept.toSlice())
            optimizeModule(ref lowered.module, .None)
            let reason = runner.load(ref lowered.module, .Jit, ref printed)
            if reason.length
            {
                writer.error("cmd_err_program_not_loaded", reason)
                return false
            }

            for function in kept
            {
                let stop = runner.call(moved[function])
                printed.flush()
                if stop.message.length
                {
                    reportStop(writer, options.directory, sources, stop)
                    return false
                }
            }

            if lowered.configPlace != NoSetup
            {
                Memory.copy(ref config, runner.dataAddress(lowered.configPlace), #sizeof(Swag.Build.Config))
            }
        }

        // What the command line asks for wins over the setup.
        if not .isExternal
        {
            config.name = options.artifactName.length ? options.artifactName.toString() : config.name
            config.moduleNamespace = options.moduleNamespace.length ? options.moduleNamespace.toString() : config.moduleNamespace
        }

        .keep(ref config)
        return .checkWarnings(writer)
    }

    // Reports a name of the configuration that is no warning, and returns whether there is none.
    private mtd const checkWarnings(writer: *RecordWriter)->bool
    {
        const Names = ["asErrors", "asWarnings", "disabled"]
        let warnings = ref .config.warnings
        for list, i in [warnings.asErrors, warnings.asWarnings, warnings.disabled]
        {
            let unknown = Semantic.findUnknownWarning(list orelse "")
            if unknown.count
            {
                let near = Semantic.suggestWarning(unknown)
                writer.error("cmd_err_build_cfg_unknown_warning",
                             Format.toString("build configuration field 'warnings.%' does not accept value '%'", Names[i], unknown),
                             "it accepts a warning identifier, or 'all' for every warning",
                             near.count ? Format.toString("use '%' instead", near) : String{})
                return false
            }
        }

        return true
    }

    // Keeps a configuration, with a copy of its texts.
    private mtd keep(config: *const Swag.Build.Config)
    {
        .config   = deref config
        .artifact = artifactOf(config.backendKind)
        let places = Semantic.textsOf(#typeof(Swag.Build.Config))
        var size   = 0_u64
        for offset in places
        {
            size += textAt(ref .config, offset).count
        }

        .texts.clear()
        .texts.reserve(size)
        for offset in places
        {
            let text  = textAt(ref .config, offset)
            let first = .texts.count
            .texts.add(cast([..] const u8, text))
            deref cast(*(maybe string), cast(u64, ref .config) + offset) = text.count != 0 ? cast(string, .texts.toSlice()[first until .texts.count]) : ""
        }

        .space     = .config.moduleNamespace orelse ""
        .isIgnored = .config.ignoreInWorkspace
    }

    // Writes the configuration, without its addresses.
    mtd const writeConfig(writer: *CacheWriter)
    {
        var plain = .config
        for offset in Semantic.textsOf(#typeof(Swag.Build.Config))
        {
            writer.text(textAt(ref .config, offset))
            deref cast(*(maybe string), cast(u64, ref plain) + offset) = null
        }

        writer.value(plain)
    }

    // Returns the directory that the locations of the imports start from.
    mtd const place()->string => .isScript ? Path.directoryName(.directory) orelse "" : .directory.toString()

    // Lists the sources of the module: those of `src`, then those of `tests` when requested.
    //
    // `module.swg` is one of them only when nothing gives it a meaning.
    mtd const sources(options: *const Options, writer: *RecordWriter)->Array!{String}
    {
        var result: #returntype
        if options.command == .Syntax or options.command == .Audit or options.command == .Format
        {
            result.add(.file.path)
        }

        result.add(.loaded.toSlice())
        if not .isExternal
        {
            // The sources that the options add start from the directory of the module.
            var chosen = deref options
            chosen.directory = .directory
            for path in collectPaths(ref chosen, writer) where Slice.findLinear(result.toSlice(), deref path) == Swag.U64.Max
            {
                result.add(deref path)
            }

            if options.moduleFile.length
            {
                return result
            }
        }

        let source = Path.combine(.directory, "src")
        let tests  = Path.combine(.directory, "tests")
        if not Directory.exists(source) and not Directory.exists(tests)
        {
            let shown = displayPath(options.directory, .directory)
            writer.error("cmd_err_workspace_module_sources_missing", Format.toString("workspace module '%' has neither a 'src' nor a 'tests' directory", shown))
            return result
        }

        if Directory.exists(source)
        {
            appendDirectory(ref result, options, source, writer)
        }

        if options.readsTests() and Directory.exists(tests)
        {
            appendDirectory(ref result, options, tests, writer)
        }

        return result
    }
}

// Returns whether a command reads each source without looking for its meaning in a program.
func isReadOnly(command: Command)->bool
    where never writes => command == .Syntax or command == .Audit or command == .Format or command == .Suite

// Returns the text at an offset in a configuration.
private func textAt(config: *const Swag.Build.Config, offset: u64)->string
{
    return deref cast(*const (maybe string), cast(u64, config) + offset) orelse ""
}

private func artifactOf(kind: Swag.Build.BackendKind)->Artifact
{
    switch kind
    {
    case .Executable:    return .Executable
    case .SharedLibrary: return .SharedLibrary
    case .StaticLibrary: return .StaticLibrary
    case .Export, .None: return .Export
    }
}

private func kindOf(artifact: Artifact)->Swag.Build.BackendKind
{
    switch artifact
    {
    case .Executable, .Test, .Default: return .Executable
    case .SharedLibrary:               return .SharedLibrary
    case .StaticLibrary, .Object:      return .StaticLibrary
    case .Export:                      return .Export
    }
}

// Returns the checks that a configuration makes before the setup of a module changes them.
func guardsOf(configuration: BuildConfiguration)->Swag.SafetyWhat => configuration == .Release ? .None : .All

// Returns the namespace that holds the declarations of a program, from its name.
func spaceNamed(name: string)->String
{
    var result = String.from(name)
    if result.length and result[0] >= 'a' and result[0] <= 'z'
    {
        result[0] = result[0] - ('a' - 'A')
    }

    return result
}

// Returns the configuration that a module starts with.
private func presetOf(options: *const Options)->Swag.Build.Config
{
    var result: #returntype
    result.safetyGuards = guardsOf(options.configuration)
    let backend = ref result.backend
    backend.inlineMode = .Auto
    backend.debugInfo  = options.hasDebugInfo
    switch options.optimizationLevel()
    {
    case .None: backend.optimLevel = .O0
    case .Fast: backend.optimLevel = .O1
    case .Full: backend.optimLevel = .O2
    }

    if options.configuration == .DevMode
    {
        return result
    }

    result.errorStackTrace    = false
    backend.vectorize         = true
    backend.math.fma          = true
    backend.math.noNaN        = options.configuration == .Release
    backend.math.noInf        = options.configuration == .Release
    backend.math.noSignedZero = true
    return result
}

// Reads the imports of a source from its tokens, whatever the conditions around them.
private struct ImportReader
{
    setup:  *ModuleSetup                  // Receives the imports
    file:   *const SourceFile             // Text to read
    unit:   *const SyntaxUnit             // Its tokens
    loads:  Array!{ModuleImport}          // Paths of `#load`, as they are written
    origin: maybe *const ModuleImport     // The `#load` of the setup that gives this source, or nothing for the setup
    index:  u32     // Token to read
}

private impl ImportReader
{
    mtd read()
    {
        while .kind() != .EndOfFile
        {
            switch .kind()
            {
            case .CompilerImport: discard .readImport()
            case .CompilerLoad:   discard .readLoad()
            default: .index += 1
            }
        }
    }

    // Reads `#load("path")`.
    mtd readLoad()->bool
    {
        let first = .index
        var item: ModuleImport
        .index += 1
        if not .accept(.SymLeftParen) or not .readText(ref item.name) or .kind() != .SymRightParen
        {
            return false
        }

        .setPlace(ref item, first)
        .loads.add(item)
        return true
    }

    // Keeps the range from the token `first` to the next one to read.
    mtd setPlace(item: *ModuleImport, first: u32)
    {
        let tokens = ref .unit.tokens
        item.start  = tokens.items[first].start
        item.length = tokens.items[.index].start + tokens.lengthOf(.index) - item.start
    }

    // Reads `#import("name", location: "place", link: "kind", version: "number")`.
    mtd readImport()->bool
    {
        let first = .index
        var item: ModuleImport
        .index += 1
        if not .accept(.SymLeftParen) or not .readText(ref item.name)
        {
            return false
        }

        while .accept(.SymComma)
        {
            let option = .text()
            var value: String
            if option != "location" and option != "link" and option != "version"
            {
                return false
            }

            .index += 1
            if not .accept(.SymColon) or not .readText(ref value)
            {
                return false
            }

            if option == "location"
            {
                item.location = value
            }
        }

        if .kind() != .SymRightParen
        {
            return false
        }

        .setPlace(ref item, first)
        .setup.imports.add(item)
        return true
    }

    // Reads a string on one line that has no escape.
    mtd readText(value: *String)->bool
    {
        let text = .text()
        if .kind() != .StringLine or text[0] != '"' or Utf8.contains(cast([..] const u8, text), "\\")
        {
            return false
        }

        deref value = String.from(text[1 until text.count - 1])
        .index      += 1
        return true
    }

    mtd kind()->TokenKind => .unit.tokens.items[.index].kind

    mtd text()->string
    {
        let tokens = ref .unit.tokens
        return .file.slice(tokens.items[.index].start, tokens.lengthOf(.index))
    }

    mtd accept(kind: TokenKind)->bool
    {
        if .kind() != kind or kind == .EndOfFile
        {
            return false
        }

        .index += 1
        return true
    }
}
