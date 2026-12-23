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
// fields of the build configuration to literals, or to one of two literals after the command. It refuses anything else, because a setting it left out could change the program.
struct ModuleSetup
{
    name:      String         // Name of the directory of the module
    directory: String         // Absolute path of the module
    file:      SourceFile     // Text of `module.swg`
    unit:      SyntaxUnit     // Tokens and syntax of `module.swg`
    imports:   Array!{ModuleImport}
    artifact:  Artifact = .Default     // Kind of file that the module asks for
    output:    String                  // Name of that file, or nothing for the name of the module
    space:     String                  // Namespace that holds the declarations of the module
    address:   String                  // Address of the directory of the module on the web, or nothing
    pages:     Swag.Build.GenDoc       // Documentation to make, whose texts are views of `file`

    guards:       Swag.SafetyWhat     // Checks to make besides those of the configuration
    isUnguarded:  bool                // The checks of the configuration are left out
    isIgnored:    bool                // The commands on the workspace leave the module out
    isExternal:   bool                // Only read because another module needs it
    isScript:     bool                // `directory` is the path of a script, which has its own imports
    dependencies: Array!{u32}         // Modules of its imports in the [[Compiler.Driver.ModuleSet]]
}

impl ModuleSetup
{
    // Reads the imports of the script, and returns whether they are accepted.
    //
    // The compilation of the script reports the errors of its syntax and those of its other declarations.
    mtd loadScript(options: *const Options, writer: *RecordWriter)->bool
    {
        .file = catch SourceFile.fromFile(.directory) { return true }
        .unit.parse(ref .file)
        if .unit.diagnostics.hasErrors()
        {
            return true
        }

        var reader = SetupReader{setup: me, os: options.os, isTest: options.command == .Test}
        let isRead = reader.readImports()
        if not isRead
        {
            .refuse(options, writer, reader.index, "cmd_err_module_setup_not_supported", "this import is not supported yet by this compiler")
        }

        return isRead
    }

    // Reads the `module.swg` of a directory, and returns whether it is accepted.
    mtd load(directory: string, options: *const Options, writer: *RecordWriter)->bool
    {
        .directory = directory
        .name      = Path.fileName(directory)
        .space     = .name
        if .space.length and .space[0] >= 'a' and .space[0] <= 'z'
        {
            .space[0] = .space[0] - ('a' - 'A')
        }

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
        var reader = SetupReader{setup: me, os: options.os, isTest: options.command == .Test}
        if not reader.read() and not isReadOnly(options.command)
        {
            const Id = "cmd_err_module_setup_not_supported"
            .refuse(options, writer, reader.index, Id, "this module setup is not supported yet by this compiler")
            return false
        }

        return true
    }

    // Returns the directory that the locations of the imports start from.
    mtd const place()->string => .isScript ? Path.directoryName(.directory) orelse "" : .directory.toString()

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
    setup:  *ModuleSetup
    os:     Swag.TargetOs     // System that the conditions ask about
    isTest: bool     // The command is the one that the conditions ask about
    index:  u32      // Token to read, and the one that is refused when the reading stops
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

    // Reads the imports, and skips everything else.
    mtd readImports()->bool
    {
        while .kind() != .EndOfFile
        {
            if .kind() != .CompilerImport
            {
                .index += 1
            }
            else if not .readImport()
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
        case TokenKind.CompilerImport:
            isRead = .readImport()

        case TokenKind.CompilerRun:
            isRead = .readRun()

        case TokenKind.CompilerStatic:
            .index += 1
            isRead = .kind() == .KwdIf and .readCondition(null, null)

        default:
            break
        }

        discard .accept(.SymSemiColon)
        return isRead
    }

    // Reads `if #os == Swag.TargetOs.Name { ... } else { ... }`, and only the block of the system.
    //
    // The names are those of the variables of a `#run`, or nothing outside of one.
    mtd readCondition(compiler, config: maybe *String)->bool
    {
        let first = .index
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

        let isTaken = .text() == (.os == .Windows ? "Windows" : "Linux")
        .index += 1
        if not .readBlock(isTaken, compiler, config)
        {
            return false
        }

        return .accept(.KwdElse) ? .readBlock(not isTaken, compiler, config) : true
    }

    // Reads a block, or skips it unless `isTaken` is set.
    mtd readBlock(isTaken: bool, compiler, config: maybe *String)->bool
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
                let isRead = compiler and config ? .readStatement(compiler, config) : .readItem()
                if not isRead
                {
                    return false
                }

                continue
            }

            if .kind() == .EndOfFile
            {
                return false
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
            if not .readStatement(ref compiler, ref config)
            {
                return false
            }
        }

        return true
    }

    // Reads one statement of a `#run`.
    mtd readStatement(compiler, config: *String)->bool
    {
        var isRead: bool
        if .accept(.KwdLet)
        {
            isRead = .readVariable(compiler, config)
        }
        else if .kind() == .KwdIf
        {
            isRead = .readCondition(compiler, config)
        }
        else if config.length and .text() == config.toString()
        {
            isRead = .readSetting()
        }

        discard .accept(.SymSemiColon)
        return isRead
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
        //
        // The last one is about the windows of a program for Windows, which nothing makes yet.
        const Descriptions = ["moduleVersion", "moduleRevision", "moduleBuildNum", "publishDependencies", "embeddedImports", "backendSubKind"]
        .index += 1
        let first = .index + 1
        if not .accept(.SymDot)
        {
            return false
        }

        let field = .text()
        .index += 1
        var page = ""
        if field == "genDoc"
        {
            if not .accept(.SymDot)
            {
                return false
            }

            page   = .text()
            .index += 1
        }

        if field == "safetyGuards"
        {
            return .readGuards()
        }

        if not .accept(.SymEqual)
        {
            return false
        }

        switch field
        {
        case "name":            return .readText(ref .setup.output)
        case "moduleNamespace": return .readText(ref .setup.space)
        case "repoPath":        return .readText(ref .setup.address)
        case "genDoc":          return .readPageSetting(page)
        default:                break
        }

        if field == "backendKind"
        {
            return .readArtifactChoice()
        }

        if field == "ignoreInWorkspace"
        {
            .setup.isIgnored = .kind() == .KwdTrue
            return .accept(.KwdTrue) or .accept(.KwdFalse)
        }

        for known in Descriptions where known == field
        {
            return .readValue()
        }

        .index = first
        return false
    }

    // Reads the value of a field of the documentation.
    mtd readPageSetting(field: string)->bool
    {
        let pages = ref .setup.pages
        switch field
        {
        case "kind":                return .readPageKind()
        case "theme":               return .readPageTheme()
        case "outputName":          return .readView(ref pages.outputName)
        case "titleToc":            return .readView(ref pages.titleToc)
        case "titleContent":        return .readView(ref pages.titleContent)
        case "css":                 return .readView(ref pages.css)
        case "icon":                return .readView(ref pages.icon)
        case "morePages":           return .readView(ref pages.morePages)
        case "quoteIconNote":       return .readView(ref pages.quoteIconNote)
        case "quoteIconTip":        return .readView(ref pages.quoteIconTip)
        case "quoteIconWarning":    return .readView(ref pages.quoteIconWarning)
        case "quoteIconAttention":  return .readView(ref pages.quoteIconAttention)
        case "quoteIconExample":    return .readView(ref pages.quoteIconExample)
        case "quoteTitleNote":      return .readView(ref pages.quoteTitleNote)
        case "quoteTitleTip":       return .readView(ref pages.quoteTitleTip)
        case "quoteTitleWarning":   return .readView(ref pages.quoteTitleWarning)
        case "quoteTitleAttention": return .readView(ref pages.quoteTitleAttention)
        case "quoteTitleExample":   return .readView(ref pages.quoteTitleExample)
        case "brandName":           return .readView(ref pages.brandName)
        case "brandUrl":            return .readView(ref pages.brandUrl)
        case "navLinks":            return .readView(ref pages.navLinks)
        case "footer":              return .readView(ref pages.footer)
        case "banner":              return .readView(ref pages.banner)
        case "hasSwagWatermark":    return .readFlag(ref pages.hasSwagWatermark)
        case "hasSymbolIndex":      return .readFlag(ref pages.hasSymbolIndex)
        case "hasSearch":           return .readFlag(ref pages.hasSearch)
        case "syntaxDefaultColor":  return .readColor(ref pages.syntaxDefaultColor)
        case "accentColor":         return .readColor(ref pages.accentColor)
        case "syntaxColorLum":      return .readValue()
        default:                    return false
        }
    }

    mtd readPageKind()->bool
    {
        if not .accept(.SymDot)
        {
            return false
        }

        switch .text()
        {
        case "None":     .setup.pages.kind = .None
        case "Api":      .setup.pages.kind = .Api
        case "Examples": .setup.pages.kind = .Examples
        case "Pages":    .setup.pages.kind = .Pages
        default:         return false
        }

        .index += 1
        return true
    }

    mtd readPageTheme()->bool
    {
        if not .accept(.SymDot)
        {
            return false
        }

        switch .text()
        {
        case "Auto":  .setup.pages.theme = .Auto
        case "Light": .setup.pages.theme = .Light
        case "Dark":  .setup.pages.theme = .Dark
        default:      return false
        }

        .index += 1
        return true
    }

    mtd readView(value: *(maybe string))->bool
    {
        let text = .text()
        if .kind() != .StringLine or text[0] != '"' or Utf8.contains(cast([..] const u8, text), "\\")
        {
            return false
        }

        deref value = text[1 until text.count - 1]
        .index      += 1
        return true
    }

    mtd readFlag(value: *bool)->bool
    {
        deref value = .kind() == .KwdTrue
        return .accept(.KwdTrue) or .accept(.KwdFalse)
    }

    // Reads a color in hexadecimal.
    mtd readColor(value: *u32)->bool
    {
        let text = .text()
        if .kind() != .NumberHex
        {
            return false
        }

        var color = 0_u32
        for c in text[2 until text.count]
        {
            let digit = c >= '0' and c <= '9' ? c - '0' : c >= 'a' and c <= 'f' ? c - 'a' + 10 : c >= 'A' and c <= 'F' ? c - 'A' + 10 : 16_u8
            if digit < 16
            {
                color = (color << 4) | digit
            }
            else if c != '_'
            {
                return false
            }
        }

        deref value = color
        .index      += 1
        return true
    }

    // Reads `= .Name` or `|= .Name`.
    mtd readGuards()->bool
    {
        if .kind() == .SymEqual
        {
            .setup.isUnguarded = true
            .setup.guards      = .None
        }
        else if .kind() != .SymPipeEqual
        {
            return false
        }

        .index += 1
        if not .accept(.SymDot)
        {
            return false
        }

        let layout = #typeof(Swag.SafetyWhat)
        for ref value in layout.values where value.name == .text()
        {
            .setup.guards |= deref cast(*const Swag.SafetyWhat, unwrap value.value)
            .index        += 1
            return true
        }

        return false
    }

    // Reads a kind of file, or `#command == Swag.CompilerCommand.Test ? kind : kind`.
    mtd readArtifactChoice()->bool
    {
        if .kind() != .CompilerCommand
        {
            return .readArtifact()
        }

        .index += 1
        let isCondition = .accept(.SymEqualEqual) and
                          .acceptText("Swag") and
                          .accept(.SymDot) and
                          .acceptText("CompilerCommand") and
                          .accept(.SymDot) and
                          .acceptText("Test") and
                          .accept(.SymQuestion)
        if not isCondition
        {
            return false
        }

        // The value that does not count is read first, so that the other one replaces it.
        let first = .index
        if not .readArtifact() or not .accept(.SymColon) or not .readArtifact()
        {
            return false
        }

        let last = .index
        .index = first
        let isRead = not .isTest or .readArtifact()
        .index = last
        return isRead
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
