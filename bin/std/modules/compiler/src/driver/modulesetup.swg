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
// The file is Swag code that `swc` runs. This compiler reads it without running it, so it accepts only what has
// one meaning whatever the configuration: `#import` lines, `#static if` on the system, and `#run` blocks that set
// fields of the build configuration to literals. It refuses anything else, because a setting it left out could change the program.
struct ModuleSetup
{
    name:      String         // Name of the directory of the module
    directory: String         // Absolute path of the module
    file:      SourceFile     // Text of `module.swg`
    unit:      SyntaxUnit     // Tokens and syntax of `module.swg`
    imports:   Array!{ModuleImport}
    artifact:  Artifact = .Default     // Kind of file that the module asks for
    output:    String     // Name of that file, or nothing for the name of the module
}

impl ModuleSetup
{
    // Reads the `module.swg` of a directory, and returns whether it is accepted.
    mtd load(directory: string, options: *const Options, writer: *RecordWriter)->bool
    {
        .directory = directory
        .name      = Path.fileName(directory)
        let path = Path.combine(directory, "module.swg")
        .file = catch SourceFile.fromFile(path)
        {
            writer.error("cmd_err_invalid_file", Format.toString("cannot use file '%': path does not exist", displayPath(options.directory, path)))
            return false
        }

        .unit.parse(ref .file)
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

        // The commands that only read the sources need no meaning.
        var reader = SetupReader{setup: me}
        if not reader.read() and not isReadOnly(options.command)
        {
            const Id = "cmd_err_module_setup_not_supported"
            .refuse(options, writer, reader.index, Id, "this module setup is not supported yet by this compiler")
            return false
        }

        return true
    }

    // Reports the imports, which no program can use yet, and returns whether there is none.
    mtd checkImports(options: *const Options, writer: *RecordWriter)->bool
    {
        for ref item in .imports
        {
            var text: String
            let message = Format.toString("cannot import module '%': the declarations of another module are not supported yet by this compiler", item.name)
            appendError(ref text, options.directory, ref .file, item.start, item.length, "cmd_err_module_import_not_supported", message)
            writer.errorCount += 1
            writer.write(text)
        }

        return .imports.isEmpty()
    }

    // Lists the sources of the module: those of `src`, then those of `tests` for the test command.
    //
    // `module.swg` is one of them only when nothing gives it a meaning.
    mtd const sources(options: *const Options, writer: *RecordWriter)->Array!{String}
    {
        var result: #returntype
        if options.command == .Syntax or options.command == .Format
        {
            result.add(Path.combine(.directory, "module.swg"))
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

        if options.command == .Test and Directory.exists(tests)
        {
            appendDirectory(ref result, options, tests, writer)
        }

        return result
    }

    private mtd refuse(options: *const Options, writer: *RecordWriter, token: u32, id, message: string)
    {
        var text: String
        let tokens = ref .unit.tokens
        appendError(ref text, options.directory, ref .file, tokens.items[token].start, tokens.lengthOf(token), id, message)
        writer.errorCount += 1
        writer.write(text)
    }
}

// Returns whether a command reads each source without looking for its meaning in a program.
func isReadOnly(command: Command)->bool => command == .Syntax or command == .Format or command == .Suite

// Reads the tokens of a `module.swg` whose syntax is right.
private struct SetupReader
{
    setup: *ModuleSetup
    index: u32     // Token to read, and the one that is refused when the reading stops
}

private impl SetupReader
{
    mtd read()->bool
    {
        while .kind() != .EndOfFile
        {
            if not .readItem()
            {
                return false
            }
        }

        return true
    }

    mtd readItem()->bool
    {
        var isRead: bool
        switch .kind()
        {
        case TokenKind.CompilerImport: isRead = .readImport()
        case TokenKind.CompilerRun:    isRead = .readRun()
        case TokenKind.CompilerStatic: isRead = .readCondition()
        default: break
        }

        discard .accept(.SymSemiColon)
        return isRead
    }

    // Reads `#static if #os == Swag.TargetOs.Name { ... } else { ... }`, and only the block of this system.
    mtd readCondition()->bool
    {
        let first = .index
        .index += 1
        if not .accept(.KwdIf) or
           not .accept(.CompilerOs) or
           not .accept(.SymEqualEqual) or
           not .acceptText("Swag") or
           not .accept(.SymDot) or
           not .acceptText("TargetOs") or
           not .accept(.SymDot)
        {
            .index = first
            return false
        }

        let isTaken = .text() == (#os == Swag.TargetOs.Windows ? "Windows" : "Linux")
        .index += 1
        if not .readBlock(isTaken)
        {
            return false
        }

        return .accept(.KwdElse) ? .readBlock(not isTaken) : true
    }

    // Reads a block, or skips it unless `isTaken` is set.
    mtd readBlock(isTaken: bool)->bool
    {
        if not .accept(.SymLeftCurly)
        {
            return false
        }

        var depth = 1_u32
        while depth != 0
        {
            if isTaken and .kind() != .SymRightCurly
            {
                if not .readItem()
                {
                    return false
                }

                continue
            }

            depth  += .kind() == .SymLeftCurly ? 1 : 0
            depth  -= .kind() == .SymRightCurly ? 1 : 0
            .index += 1
        }

        return true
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

        let last = .index
        if not .accept(.SymRightParen)
        {
            return false
        }

        let tokens = ref .setup.unit.tokens
        item.start  = tokens.items[first].start
        item.length = tokens.items[last].start + tokens.lengthOf(last) - item.start
        .setup.imports.add(item)
        return true
    }

    // Reads `#run { let cfg = unwrap Swag.compiler().getBuildCfg() cfg.field = value ... }`.
    mtd readRun()->bool
    {
        var compiler, config: String     // Names of the two variables, when they exist
        .index += 1
        if not .accept(.SymLeftCurly)
        {
            return false
        }

        while not .accept(.SymRightCurly)
        {
            if .accept(.KwdLet)
            {
                if not .readVariable(ref compiler, ref config)
                {
                    return false
                }
            }
            else if not config.length or .text() != config.toString() or not .readSetting()
            {
                return false
            }

            discard .accept(.SymSemiColon)
        }

        return true
    }

    // Reads the rest of `let itf = Swag.compiler()` or of `let cfg = unwrap itf.getBuildCfg()`.
    mtd readVariable(compiler, config: *String)->bool
    {
        let name = .text()
        .index += 1
        if not .accept(.SymEqual)
        {
            return false
        }

        let isConfig = .accept(.KwdUnwrap)
        if compiler.length and .text() == compiler.toString()
        {
            .index += 1
        }
        else if not .acceptText("Swag") or
                not .accept(.SymDot) or
                not .acceptText("compiler") or
                not .acceptCall()
        {
            return false
        }

        if not isConfig
        {
            deref compiler = name
            return true
        }

        deref config = name
        return .accept(.SymDot) and .acceptText("getBuildCfg") and .acceptCall()
    }

    // Reads `cfg.field = value`.
    mtd readSetting()->bool
    {
        // These fields describe the module, or how to link the modules it imports.
        const Descriptions = ["moduleNamespace", "moduleVersion", "moduleRevision", "moduleBuildNum", "repoPath", "publishDependencies", "embeddedImports", "genDoc"]
        .index += 1
        let first = .index + 1
        if not .accept(.SymDot)
        {
            return false
        }

        let field = .text()
        .index += 1
        if field == "genDoc" and (not .accept(.SymDot) or not .accept(.Identifier))
        {
            return false
        }

        if not .accept(.SymEqual)
        {
            return false
        }

        if field == "name"
        {
            return .readText(ref .setup.output)
        }

        if field == "backendKind"
        {
            return .readArtifact()
        }

        if field == "ignoreInWorkspace"
        {
            return .accept(.KwdFalse)
        }

        for known in Descriptions where known == field
        {
            return .readValue()
        }

        .index = first
        return false
    }

    mtd readArtifact()->bool
    {
        if not .accept(.SymDot)
        {
            return false
        }

        switch .text()
        {
        case "Executable":    .setup.artifact = .Executable
        case "SharedLibrary": .setup.artifact = .SharedLibrary
        case "StaticLibrary", "Export": .setup.artifact = .Object
        default: return false
        }

        .index += 1
        return true
    }

    // Skips a value that has no effect here.
    mtd readValue()->bool
    {
        if .accept(.SymDot)
        {
            return .accept(.Identifier)
        }

        let kind = .kind()
        if not kind.isLiteral() and
           kind != .KwdTrue and
           kind != .KwdFalse and
           kind != .CompilerSwcVersion and
           kind != .CompilerSwcRevision and
           kind != .CompilerSwcBuildNum
        {
            return false
        }

        .index += 1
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

    mtd kind()->TokenKind => .setup.unit.tokens.items[.index].kind

    mtd text()->string
    {
        let tokens = ref .setup.unit.tokens
        return .setup.file.slice(tokens.items[.index].start, tokens.lengthOf(.index))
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

    mtd acceptText(text: string)->bool => .text() == text and .accept(.kind())
    mtd acceptCall()->bool => .accept(.SymLeftParen) and .accept(.SymRightParen)
}
