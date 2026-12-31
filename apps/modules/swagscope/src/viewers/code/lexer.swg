#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Code

using Core, Pixel, Gui

// Languages the generic lexer knows how to color.
enum SourceLanguage
{
    C
    Cpp
    CSharp
    Java
    JavaScript
    TypeScript
    Go
    Rust
    Python
    Ruby
    Shell
    PowerShell
    Php
    Lua
    Sql
    Json
    Xml
    Css
    Yaml
    Toml
    Config
    Kotlin
    Swift
    Dart
    R
    Perl
    VisualBasic
    Shader
    CMake
    Batch
    Html
    Assembly
    Zig
    Nim
    Haskell
    Scala
    Groovy
    Elixir
    Erlang
    Clojure
    Julia
    Fortran
    Pascal
    D
    ObjectiveC
    Matlab
    Tcl
    Awk
    Vim
    Latex
    Protobuf
    GraphQl
    Gradle
    Makefile
    Dockerfile
    Nix
    PlainText
    Diff
}

// The language an interpreter line names.
struct Shebang
{
    found:    bool     // Whether the source opens with an interpreter line.
    language: SourceLanguage     // Language that line names, meaningful only when `found` is set.
}

// Reads the interpreter named by an extensionless script, from the beginning of its source.
//
// The line is what a script without a suffix uses to name the language it is written in, so it is
// read from the bytes rather than from the file: the classifier has already read them.
func shebang(source: string)->Shebang
{
    if not Utf8.startsWith(source, "#!")
    {
        return {}
    }

    let lines = Tokenize.split(source, '\n'_u8, maxSplit: 1)
    let line  = String.from(lines[0])
    let lower = line.toLower()
    if Utf8.contains(lower, "python")
    {
        return {true, .Python}
    }

    if Utf8.contains(lower, "ruby")
    {
        return {true, .Ruby}
    }

    if Utf8.contains(lower, "perl")
    {
        return {true, .Perl}
    }

    if Utf8.contains(lower, "pwsh") or Utf8.contains(lower, "powershell")
    {
        return {true, .PowerShell}
    }

    if Utf8.contains(lower, "deno")
    {
        return {true, .TypeScript}
    }

    if Utf8.contains(lower, "node") or Utf8.contains(lower, "bun")
    {
        return {true, .JavaScript}
    }

    return {true, .Shell}
}

// Reads the interpreter line of a file without retaining it.
private func fileShebang(fileName: string)->Shebang
{
    var stream = catch File.openReadLive(fileName) { return {} }

    let head = catch stream.readUtf8Chunk(512) { return {} }
    return shebang(head)
}

// Reports whether the head of a `.m` file reads as Objective-C rather than MATLAB.
private func looksLikeObjectiveC(fileName: string)->bool
{
    var stream = catch File.openReadLive(fileName) { return false }

    let head = catch stream.readUtf8Chunk(4 * 1024) { return false }
    const Markers: [5] string = ["#import", "@interface", "@implementation", "@protocol", "@property"]
    for marker in Markers where Utf8.contains(head, marker)
    {
        return true
    }

    return false
}

// Returns the language of a source file from its name, reading its head when the name is ambiguous or missing.
func detectLanguage(fileName: string)->SourceLanguage
{
    let baseName = String.toLower(Path.fileName(fileName))
    switch baseName.toString()
    {
    case "makefile", "gnumakefile", "bsdmakefile": return .Makefile
    case "justfile":       return .Makefile
    case "dockerfile", "containerfile": return .Dockerfile
    case "cmakelists.txt": return .CMake
    case "rakefile", "gemfile", "vagrantfile", "podfile", "brewfile": return .Ruby
    case "jenkinsfile":    return .Groovy

    case "meson.build", ".gitignore", ".gitattributes", ".gitmodules", ".editorconfig",
         ".clang-format", ".clang-tidy", ".prettierrc", ".eslintrc", ".npmrc", ".yarnrc", ".env":
        return .Config
    }

    let extension = Path.lowercaseExtension(fileName)
    switch extension.toString()
    {
    case ".c", ".h":                                                   return .C
    case ".cc", ".cpp", ".cxx", ".hh", ".hpp", ".hxx", ".inl", ".ipp": return .Cpp
    case ".cs":                                                        return .CSharp
    case ".java":                                                      return .Java
    case ".js", ".jsx", ".mjs", ".cjs":                                return .JavaScript
    case ".ts", ".tsx", ".mts", ".cts":                                return .TypeScript
    case ".go":                                                        return .Go
    case ".rs":                                                        return .Rust
    case ".py", ".pyw", ".pyi":                                        return .Python
    case ".rb", ".rake", ".gemspec":                                   return .Ruby
    case ".sh", ".bash", ".zsh", ".fish":                              return .Shell
    case ".ps1", ".psm1", ".psd1":                                     return .PowerShell
    case ".php", ".phtml":                                             return .Php
    case ".lua":                                                       return .Lua
    case ".sql":                                                       return .Sql
    case ".json", ".jsonc", ".json5":                                  return .Json
    case ".xml", ".xsd", ".xsl", ".xslt", ".csproj", ".vcxproj", ".props", ".targets": return .Xml
    case ".css", ".scss", ".sass", ".less":                            return .Css
    case ".yaml", ".yml":                                              return .Yaml
    case ".toml":                                                      return .Toml
    case ".ini", ".cfg", ".conf", ".properties":                       return .Config
    case ".kt", ".kts":                                                return .Kotlin
    case ".swift":                                                     return .Swift
    case ".dart":                                                      return .Dart
    case ".r":                                                         return .R
    case ".pl", ".pm":                                                 return .Perl
    case ".vb":                                                        return .VisualBasic
    case ".glsl", ".vert", ".frag", ".geom", ".comp", ".hlsl", ".fx":  return .Shader
    case ".cmake":                                                     return .CMake
    case ".bat", ".cmd":                                               return .Batch
    case ".htm", ".html", ".shtml", ".xht", ".xhtml":                  return .Html
    case ".asm", ".s", ".incasm":                                      return .Assembly
    case ".zig":                                                       return .Zig
    case ".nim", ".nims", ".nimble":                                   return .Nim
    case ".hs", ".lhs":                                                return .Haskell
    case ".scala", ".sc":                                              return .Scala
    case ".groovy", ".gvy", ".gy", ".gsh":                             return .Groovy
    case ".ex", ".exs":                                                return .Elixir
    case ".erl", ".hrl":                                               return .Erlang
    case ".clj", ".cljs", ".cljc", ".edn":                             return .Clojure
    case ".jl":                                                        return .Julia
    case ".f", ".for", ".f77", ".f90", ".f95", ".f03", ".f08":         return .Fortran
    case ".pas", ".pp", ".lpr":                                        return .Pascal
    case ".d", ".di":                                                  return .D
    case ".mm":                                                        return .ObjectiveC
    case ".m":                                                         return looksLikeObjectiveC(fileName) ? .ObjectiveC : .Matlab
    case ".tcl", ".tk":                                                return .Tcl
    case ".awk":                                                       return .Awk
    case ".vim":                                                       return .Vim
    case ".tex", ".sty", ".cls", ".bib":                               return .Latex
    case ".proto":                                                     return .Protobuf
    case ".graphql", ".gql":                                           return .GraphQl
    case ".gradle":                                                    return .Gradle
    case ".mk", ".mak", ".make":                                       return .Makefile
    case ".dockerfile":                                                return .Dockerfile
    case ".nix":                                                       return .Nix
    case ".diff", ".patch":                                            return .Diff
    }

    let shebang = fileShebang(fileName)
    return shebang.found ? shebang.language : .C
}

// Explains which filename clue selected the language shown by `detectLanguage`.
func detectionEvidence(fileName: string)->String
{
    let baseName = String.toLower(Path.fileName(fileName))
    switch baseName.toString()
    {
    case "makefile", "gnumakefile", "bsdmakefile", "justfile", "dockerfile",
         "containerfile", "cmakelists.txt", "rakefile", "gemfile", "vagrantfile",
         "podfile", "brewfile", "jenkinsfile", "meson.build", ".gitignore",
         ".gitattributes", ".gitmodules", ".editorconfig", ".clang-format",
         ".clang-tidy", ".prettierrc", ".eslintrc", ".npmrc", ".yarnrc", ".env":
        return Format.toString(texts().ui_FilenameEvidence, baseName)
    }

    let extension = Path.lowercaseExtension(fileName)
    switch extension.toString()
    {
    case ".c", ".h", ".cc", ".cpp", ".cxx", ".hh", ".hpp", ".hxx", ".inl", ".ipp", ".cs",
         ".java", ".js", ".jsx", ".mjs", ".cjs", ".ts", ".tsx", ".mts", ".cts", ".go", ".rs",
         ".py", ".pyw", ".pyi", ".rb", ".rake", ".gemspec", ".sh", ".bash", ".zsh", ".fish",
         ".ps1", ".psm1", ".psd1", ".php", ".phtml", ".lua", ".sql", ".json", ".jsonc",
         ".json5", ".xml", ".xsd", ".xsl", ".xslt", ".csproj", ".vcxproj", ".props", ".targets",
         ".css", ".scss", ".sass", ".less", ".yaml", ".yml", ".toml", ".ini", ".cfg", ".conf",
         ".properties", ".kt", ".kts", ".swift", ".dart", ".r", ".pl", ".pm", ".vb", ".glsl",
         ".vert", ".frag", ".geom", ".comp", ".hlsl", ".fx", ".cmake", ".bat", ".cmd", ".htm",
         ".html", ".shtml", ".xht", ".xhtml", ".asm", ".s", ".incasm", ".zig", ".nim", ".nims",
         ".nimble", ".hs", ".lhs", ".scala", ".sc", ".groovy", ".gvy", ".gy", ".gsh", ".ex",
         ".exs", ".erl", ".hrl", ".clj", ".cljs", ".cljc", ".edn", ".jl", ".f", ".for", ".f77",
         ".f90", ".f95", ".f03", ".f08", ".pas", ".pp", ".lpr", ".d", ".di", ".mm", ".m",
         ".tcl", ".tk", ".awk", ".vim", ".tex", ".sty", ".cls", ".bib", ".proto", ".graphql",
         ".gql", ".gradle", ".mk", ".mak", ".make", ".dockerfile", ".nix", ".diff", ".patch":
        return Format.toString("extension %", extension)
    }

    let interpreter = fileShebang(fileName)
    if interpreter.found
    {
        return texts().ui_ShebangEvidence
    }

    return texts().ui_DefaultEvidence
}

// Returns the name a language is known by.
func displayName(language: SourceLanguage)->string
{
    switch #complete language
    {
    case .C:           return "C"
    case .Cpp:         return "C++"
    case .CSharp:      return "C#"
    case .Java:        return "Java"
    case .JavaScript:  return "JavaScript"
    case .TypeScript:  return "TypeScript"
    case .Go:          return "Go"
    case .Rust:        return "Rust"
    case .Python:      return "Python"
    case .Ruby:        return "Ruby"
    case .Shell:       return "Shell"
    case .PowerShell:  return "PowerShell"
    case .Php:         return "PHP"
    case .Lua:         return "Lua"
    case .Sql:         return "SQL"
    case .Json:        return "JSON"
    case .Xml:         return "XML"
    case .Css:         return "CSS"
    case .Yaml:        return "YAML"
    case .Toml:        return "TOML"
    case .Config:      return "Configuration"
    case .Kotlin:      return "Kotlin"
    case .Swift:       return "Swift"
    case .Dart:        return "Dart"
    case .R:           return "R"
    case .Perl:        return "Perl"
    case .VisualBasic: return "Visual Basic"
    case .Shader:      return "Shader"
    case .CMake:       return "CMake"
    case .Batch:       return "Batch"
    case .Html:        return "HTML"
    case .Assembly:    return "Assembly"
    case .Zig:         return "Zig"
    case .Nim:         return "Nim"
    case .Haskell:     return "Haskell"
    case .Scala:       return "Scala"
    case .Groovy:      return "Groovy"
    case .Elixir:      return "Elixir"
    case .Erlang:      return "Erlang"
    case .Clojure:     return "Clojure"
    case .Julia:       return "Julia"
    case .Fortran:     return "Fortran"
    case .Pascal:      return "Pascal"
    case .D:           return "D"
    case .ObjectiveC:  return "Objective-C"
    case .Matlab:      return "MATLAB"
    case .Tcl:         return "Tcl"
    case .Awk:         return "Awk"
    case .Vim:         return "Vim script"
    case .Latex:       return "LaTeX"
    case .Protobuf:    return "Protocol Buffers"
    case .GraphQl:     return "GraphQL"
    case .Gradle:      return "Gradle"
    case .Makefile:    return "Makefile"
    case .Dockerfile:  return "Dockerfile"
    case .Nix:         return "Nix"
    case .PlainText:   return texts().ui_PlainText
    case .Diff:        return "Diff"
    }
}

// A line lexer for the languages Swag Scope has no dedicated lexer for: comments, strings,
// numbers, and the keywords and types of the language the file name or head selected.
struct GenericLexer
{
    // The editor style of each kind of token, in the order the viewer registers them.
    enum Style: RichEditStyleRef
    {
        Default
        Comment
        Keyword
        Type
        String
        Number
        Function
        Preprocessor
        PatchFile
        PatchHunk
        PatchAdded
        PatchRemoved
    }

    // The construct a line ends inside, which the next line starts in.
    #[Swag.Incomplete]
    enum State: s32
    {
        Default
        BlockComment
        AlternateBlockComment
        MarkupComment
        MarkupCdata
        MarkupTag
        MarkupSingleQuote
        MarkupDoubleQuote
        TripleSingleQuote
        TripleDoubleQuote
        BacktickString
        CppRawString
        RustRawString
        LuaLongComment
        LuaLongString
        NixIndentedString
        PowerShellHereSingle
        PowerShellHereDouble
    }

    language: SourceLanguage
    keywords: HashTable!{string, bool}
}

private impl GenericLexer
{
    mtd addWords(words: [..] const string)
    {
        for word in words
        {
            .keywords.add(word, true)
        }
    }

    // Selects the `language` to highlight and registers its keywords. XML and HTML register none.
    internal mtd configure(language: SourceLanguage)
        where ends .keywords
    {
        .language = language
        .keywords.clear()
        switch language
        {
        case .C, .Cpp, .Shader, .ObjectiveC:
            .addWords([
                "auto", "break", "case", "char", "const", "continue", "default", "do", "double",
                "else", "enum", "extern", "float", "for", "goto", "if", "inline", "int", "long",
                "register", "restrict", "return", "short", "signed", "sizeof", "static", "struct",
                "switch", "typedef", "union", "unsigned", "void", "volatile", "while", "bool"])

            switch language
            {
            case .C, .ObjectiveC:
                .addWords(["_Alignas", "_Alignof", "_Atomic", "_BitInt", "_Bool", "_Complex", "_Generic",
                           "_Imaginary", "_Noreturn", "_Static_assert", "_Thread_local", "alignas", "alignof",
                           "constexpr", "false", "nullptr", "static_assert", "thread_local", "true", "typeof", "typeof_unqual"])
                if language == .ObjectiveC
                {
                    .addWords(["@autoreleasepool", "@catch", "@class", "@dynamic", "@encode", "@end", "@finally",
                               "@implementation", "@interface", "@optional", "@package", "@private", "@property",
                               "@protected", "@protocol", "@public", "@required", "@selector", "@synchronized",
                               "@synthesize", "@throw", "@try", "YES", "NO", "nil", "self", "super"])
                }

            case .Cpp:
                .addWords(["alignas", "alignof", "and", "and_eq", "asm", "bitand", "bitor", "catch", "char8_t",
                           "char16_t", "char32_t", "class", "compl", "concept", "const_cast", "consteval", "constexpr",
                           "constinit", "co_await", "co_return", "co_yield", "decltype", "delete", "dynamic_cast",
                           "explicit", "export", "false", "final", "friend", "import", "module", "mutable", "namespace",
                           "new", "noexcept", "not", "not_eq", "nullptr", "operator", "or", "or_eq", "override", "private",
                           "protected", "public", "reinterpret_cast", "requires", "static_assert", "static_cast", "template",
                           "this", "thread_local", "throw", "true", "try", "typeid", "typename", "using", "virtual", "wchar_t",
                           "xor", "xor_eq"])

            case .Shader:
                .addWords(["attribute", "buffer", "cbuffer", "discard", "flat", "half", "highp", "in", "inout", "layout",
                           "lowp", "mat2", "mat3", "mat4", "mediump", "out", "precision", "sampler2D", "smooth", "uniform",
                           "varying", "vec2", "vec3", "vec4", "float2", "float3", "float4", "true", "false"])

            default:
                unreachable
            }

        case .CSharp:
            .addWords([
                "byte", "char", "double", "dynamic", "float", "int", "long", "object", "sbyte", "short", "uint", "ulong", "ushort",
                "abstract", "as", "async", "await", "base", "bool", "break", "case", "catch",
                "class", "const", "continue", "decimal", "default", "delegate", "do", "else",
                "enum", "event", "explicit", "extern", "false", "finally", "fixed", "for",
                "foreach", "get", "if", "implicit", "in", "interface", "internal", "is", "lock",
                "namespace", "new", "null", "operator", "out", "override", "params", "private",
                "protected", "public", "readonly", "record", "ref", "return", "sealed", "set",
                "static", "string", "struct", "switch", "this", "throw", "true", "try", "typeof",
                "using", "var", "virtual", "void", "while", "yield", "file", "global", "init", "nameof", "nint", "nuint",
                "required", "scoped", "unmanaged", "when", "where", "with"])

        case .Java:
            .addWords([
                "abstract", "assert", "boolean", "break", "byte", "case", "catch", "char", "class",
                "const", "continue", "default", "do", "double", "else", "enum", "extends", "false",
                "final", "finally", "float", "for", "goto", "if", "implements", "import",
                "instanceof", "int", "interface", "long", "native", "new", "null", "package", "private", "protected", "public", "return",
                "sealed", "short", "static", "super", "synchronized", "this", "throw", "throws",
                "transient", "true", "try", "var", "void", "volatile", "while", "module", "permits", "record", "yield"])

        case .Kotlin:
            .addWords([
                "abstract", "actual", "as", "break", "by", "catch", "class", "companion", "const", "constructor", "continue",
                "data", "do", "else", "enum", "expect", "false", "final", "finally", "for", "fun", "get", "if", "import", "in",
                "infix", "init", "inline", "inner", "interface", "internal", "is", "lateinit", "null", "object", "open", "operator",
                "out", "override", "package", "private", "protected", "public", "reified", "return", "sealed", "set", "super",
                "suspend", "tailrec", "this", "throw", "true", "try", "typealias", "val", "value", "var", "when", "where", "while"])

        case .JavaScript, .TypeScript:
            .addWords([
                "async", "await", "break", "case", "catch", "class", "const", "continue",
                "debugger", "default", "delete", "do", "else", "export", "extends", "false",
                "finally", "for", "from", "function", "get", "if", "import", "in",
                "instanceof", "let", "new", "null", "of", "return", "set", "static", "super", "switch", "this", "throw", "true",
                "try", "typeof", "undefined", "var", "void", "while", "with", "yield"])
            if language == .TypeScript
            {
                .addWords(["abstract", "as", "asserts", "declare", "enum", "implements", "infer", "interface", "is", "keyof",
                           "namespace", "never", "override", "private", "protected", "public", "readonly", "satisfies", "type", "unique", "unknown",
                           "any", "bigint", "boolean", "number", "object", "string", "symbol"])
            }

        case .Go:
            .addWords([
                "break", "case", "chan", "const", "continue", "default", "defer", "else",
                "fallthrough", "false", "for", "func", "go", "goto", "if", "import", "interface",
                "map", "nil", "package", "range", "return", "select", "struct", "switch", "true", "any", "comparable", "iota",
                "type", "var"])

        case .Rust:
            .addWords([
                "as", "async", "await", "break", "const", "continue", "crate", "dyn", "else",
                "enum", "extern", "false", "fn", "for", "if", "impl", "in", "let", "loop", "match",
                "mod", "move", "mut", "pub", "ref", "return", "self", "Self", "static", "struct",
                "super", "trait", "true", "type", "unsafe", "use", "where", "while", "union", "gen", "macro", "try"])

        case .Python:
            .addWords([
                "and", "as", "assert", "async", "await", "break", "class", "continue", "def", "del",
                "elif", "else", "except", "False", "finally", "for", "from", "global", "if",
                "import", "in", "is", "lambda", "None", "nonlocal", "not", "or", "pass", "raise",
                "return", "True", "try", "while", "with", "yield", "match", "case", "type"])

        case .Ruby:
            .addWords([
                "alias", "and", "begin", "break", "case", "class", "def", "defined", "do", "else",
                "elsif", "end", "ensure", "false", "for", "if", "in", "module", "next", "nil",
                "not", "or", "redo", "rescue", "retry", "return", "self", "super", "then", "true",
                "undef", "unless", "until", "when", "while", "yield"])

        case .Shell:
            .addWords([
                "begin", "break", "case", "continue", "coproc", "declare", "do", "done", "elif", "else", "end", "esac", "exit",
                "export", "fi", "for", "foreach", "function", "if", "in", "local", "readonly", "return", "select", "set", "switch",
                "then", "trap", "typeset", "unset", "until", "while"])

        case .PowerShell:
            .addWords([
                "begin", "break", "catch", "class", "continue", "data", "do", "dynamicparam", "else", "elseif", "end", "enum",
                "exit", "filter", "finally", "for", "foreach", "from", "function", "if", "in", "param", "process", "return",
                "switch", "throw", "trap", "try", "until", "using", "var", "while", "workflow", "$false", "$null", "$true"])

        case .Batch:
            .addWords([
                "call", "choice", "defined", "do", "echo", "else", "endlocal", "errorlevel", "exist", "exit", "for", "goto",
                "if", "in", "not", "pause", "set", "setlocal", "shift", "start"])

        case .Php:
            .addWords([
                "abstract", "and", "array", "as", "break", "callable", "case", "catch", "class",
                "clone", "const", "continue", "declare", "default", "do", "echo", "else", "elseif",
                "empty", "endfor", "endforeach", "endif", "endswitch", "endwhile", "enum",
                "extends", "false", "final", "finally", "fn", "for", "foreach", "function",
                "global", "if", "implements", "include", "instanceof", "interface", "match",
                "namespace", "new", "null", "private", "protected", "public", "readonly", "require",
                "return", "static", "throw", "trait", "true", "try", "use", "var", "while", "yield"])

        case .Lua:
            .addWords([
                "and", "break", "do", "else", "elseif", "end", "false", "for", "function", "goto",
                "if", "in", "local", "nil", "not", "or", "repeat", "return", "then", "true",
                "until", "while"])

        case .Sql:
            .addWords([
                "add", "alter", "and", "as", "asc", "begin", "between", "by", "case", "column",
                "commit", "constraint", "create", "database", "default", "delete", "desc",
                "distinct", "drop", "else", "end", "exists", "false", "foreign", "from", "full",
                "group", "having", "in", "index", "inner", "insert", "into", "is", "join", "key",
                "left", "like", "limit", "not", "null", "on", "or", "order", "outer", "primary",
                "references", "right", "rollback", "select", "set", "table", "then", "true",
                "union", "unique", "update", "values", "view", "when", "where", "with", "fetch", "filter", "merge", "offset",
                "over", "partition", "recursive", "returning", "window", "bigint", "boolean", "char", "date", "decimal", "integer",
                "numeric", "smallint", "text", "time", "timestamp", "varchar"])

        case .Json:
            .addWords(["false", "null", "true"])

        case .Css:
            .addWords([
                "@charset", "@container", "@font-face", "@import", "@keyframes", "@layer", "@media",
                "@namespace", "@page", "@scope", "@starting-style", "@supports", "important"])

        case .Yaml, .Config:
            .addWords([
                "false", "inf", "nan", "null", "off", "on", "true", "yes", "no"])

        case .Toml:
            .addWords(["false", "inf", "nan", "true"])

        case .Swift:
            .addWords([
                "as", "associatedtype", "break", "case", "catch", "class", "continue", "default",
                "defer", "deinit", "do", "else", "enum", "extension", "fallthrough", "false",
                "fileprivate", "for", "func", "guard", "if", "import", "in", "init", "inout",
                "internal", "is", "let", "nil", "open", "operator", "private", "protocol", "public",
                "repeat", "rethrows", "return", "self", "static", "struct", "subscript", "super",
                "switch", "throw", "throws", "true", "try", "typealias", "var", "where", "while", "actor", "any", "async", "await",
                "borrowing", "consuming", "distributed", "isolated", "macro", "nonisolated", "some"])

        case .Dart:
            .addWords([
                "abstract", "as", "assert", "async", "await", "break", "case", "catch", "class",
                "const", "continue", "default", "deferred", "do", "dynamic", "else", "enum",
                "export", "extends", "extension", "external", "factory", "false", "final",
                "finally", "for", "function", "get", "hide", "if", "implements", "import", "in",
                "interface", "is", "late", "library", "mixin", "new", "null", "on", "operator",
                "part", "required", "return", "set", "show", "static", "super", "switch", "sync",
                "this", "throw", "true", "try", "typedef", "var", "void", "while", "with", "yield", "base", "sealed", "when"])

        case .R:
            .addWords([
                "break", "else", "FALSE", "for", "function", "if", "Inf", "NA", "NaN", "next",
                "NULL", "repeat", "return", "TRUE", "while", "NA_character_", "NA_complex_", "NA_integer_", "NA_real_"])

        case .Perl:
            .addWords([
                "continue", "do", "else", "elsif", "for", "foreach", "given", "goto", "if", "last",
                "local", "my", "next", "no", "package", "redo", "require", "return", "state", "sub",
                "unless", "until", "use", "when", "while"])

        case .VisualBasic:
            .addWords([
                "as", "async", "await", "boolean", "byref", "byval", "case", "catch", "class",
                "const", "continue", "dim", "do", "each", "else", "elseif", "end", "enum", "false",
                "finally", "for", "function", "get", "handles", "if", "implements", "imports", "in",
                "inherits", "interface", "module", "new", "nothing", "of", "private", "property",
                "protected", "public", "return", "select", "set", "shared", "static", "structure",
                "sub", "then", "throw", "true", "try", "while", "with"])

        case .CMake:
            .addWords([
                "break", "cmake_minimum_required", "continue", "else", "elseif", "endforeach",
                "endfunction", "endif", "endmacro", "endwhile", "find_package", "foreach",
                "function", "if", "include", "macro", "project", "return", "set",
                "target_compile_definitions", "target_include_directories", "target_link_libraries",
                "while"])

        case .Assembly:
            .addWords([
                "section", "segment", "global", "extern", "align", "bits", "byte", "word", "dword",
                "qword", "db", "dw", "dd", "dq", "mov", "lea", "push", "pop", "call", "ret", "jmp",
                "cmp", "test", "add", "sub", "mul", "imul", "div", "idiv", "and", "or", "xor",
                "not", "shl", "shr", "sal", "sar", "inc", "dec", "nop"])

        case .Zig:
            .addWords([
                "addrspace", "align", "allowzero", "and", "anyframe", "anytype", "asm", "async",
                "await", "break", "callconv", "catch", "comptime", "const", "continue", "defer",
                "else", "enum", "errdefer", "error", "export", "extern", "false", "fn", "for", "if",
                "inline", "linksection", "noalias", "nosuspend", "null", "opaque", "or", "orelse",
                "packed", "pub", "resume", "return", "struct", "suspend", "switch", "test",
                "threadlocal", "true", "try", "union", "unreachable", "usingnamespace", "var",
                "volatile", "while"])

        case .Nim:
            .addWords([
                "addr", "and", "as", "asm", "bind", "block", "break", "case", "cast", "concept",
                "const", "continue", "converter", "defer", "discard", "distinct", "div", "do",
                "elif", "else", "end", "enum", "except", "export", "finally", "for", "from", "func",
                "if", "import", "in", "include", "interface", "is", "isnot", "iterator", "let",
                "macro", "method", "mixin", "mod", "nil", "not", "notin", "object", "of", "or",
                "out", "proc", "ptr", "raise", "ref", "return", "shl", "shr", "static", "template",
                "try", "tuple", "type", "using", "var", "when", "while", "with", "without", "xor",
                "yield"])

        case .Haskell:
            .addWords([
                "as", "case", "class", "data", "default", "deriving", "do", "else", "family",
                "foreign", "hiding", "if", "import", "in", "infix", "infixl", "infixr", "instance",
                "let", "module", "newtype", "of", "pattern", "qualified", "role", "then", "type",
                "where"])

        case .Scala:
            .addWords([
                "abstract", "case", "catch", "class", "def", "do", "else", "enum", "export",
                "extends", "false", "final", "finally", "for", "forSome", "given", "if", "implicit",
                "import", "inline", "lazy", "match", "new", "null", "object", "opaque", "open",
                "override", "package", "private", "protected", "return", "sealed", "super", "then",
                "this", "throw", "trait", "transparent", "true", "try", "type", "using", "val",
                "var", "while", "with", "yield"])

        case .Groovy, .Gradle:
            .addWords([
                "as", "assert", "break", "case", "catch", "class", "const", "continue", "def",
                "default", "do", "else", "enum", "extends", "false", "finally", "for", "goto", "if",
                "implements", "import", "in", "instanceof", "interface", "native", "new",
                "non-sealed", "null", "package", "permits", "private", "protected", "public",
                "record", "return", "sealed", "static", "strictfp", "super", "switch",
                "synchronized", "this", "throw", "throws", "trait", "transient", "true", "try",
                "var", "void", "volatile", "while"])

        case .Elixir:
            .addWords([
                "after", "alias", "and", "case", "catch", "cond", "def", "defdelegate",
                "defexception", "defguard", "defimpl", "defmacro", "defmodule", "defp",
                "defprotocol", "defstruct", "do", "else", "end", "false", "fn", "for", "if",
                "import", "in", "nil", "not", "or", "quote", "raise", "receive", "require",
                "rescue", "super", "throw", "true", "try", "unless", "unquote", "use", "when",
                "with"])

        case .Erlang:
            .addWords([
                "after", "and", "andalso", "band", "begin", "bnot", "bor", "bsl", "bsr", "bxor",
                "case", "catch", "cond", "div", "end", "fun", "if", "let", "not", "of", "or",
                "orelse", "receive", "rem", "try", "when", "xor"])

        case .Clojure:
            .addWords([
                "def", "defn", "defmacro", "defmethod", "defmulti", "defonce", "defprotocol",
                "defrecord", "deftype", "do", "doseq", "dotimes", "fn", "for", "if", "if-let",
                "if-not", "let", "letfn", "loop", "ns", "quote", "recur", "throw", "try", "var",
                "when", "when-let", "when-not", "while"])

        case .Julia:
            .addWords([
                "baremodule", "begin", "break", "catch", "const", "continue", "do", "else",
                "elseif", "end", "export", "false", "finally", "for", "function", "global", "if",
                "import", "let", "local", "macro", "module", "quote", "return", "struct", "true",
                "try", "using", "while"])

        case .Fortran:
            .addWords([
                "allocate", "assign", "associate", "backspace", "block", "call", "case", "class",
                "close", "common", "contains", "continue", "cycle", "data", "deallocate",
                "dimension", "do", "else", "elseif", "end", "enddo", "endif", "entry",
                "equivalence", "exit", "external", "forall", "format", "function", "goto", "if",
                "implicit", "import", "include", "inquire", "interface", "intrinsic", "module",
                "namelist", "none", "nullify", "only", "open", "operator", "optional", "parameter",
                "pause", "pointer", "print", "private", "procedure", "program", "public", "pure",
                "read", "recursive", "return", "rewind", "save", "select", "stop", "subroutine",
                "target", "then", "type", "use", "where", "while", "write"])

        case .Pascal:
            .addWords([
                "and", "array", "as", "asm", "begin", "case", "class", "const", "constructor",
                "destructor", "div", "do", "downto", "else", "end", "except", "exports", "file",
                "finalization", "finally", "for", "function", "goto", "if", "implementation", "in",
                "inherited", "initialization", "inline", "interface", "is", "label", "library",
                "mod", "nil", "not", "object", "of", "operator", "or", "out", "packed", "procedure",
                "program", "property", "raise", "record", "repeat", "resourcestring", "set", "shl",
                "shr", "then", "threadvar", "to", "try", "type", "unit", "until", "uses", "var",
                "while", "with", "xor"])

        case .D:
            .addWords([
                "abstract", "alias", "align", "asm", "assert", "auto", "body", "bool", "break",
                "byte", "case", "cast", "catch", "class", "const", "continue", "debug", "default",
                "delegate", "delete", "deprecated", "do", "else", "enum", "export", "extern",
                "false", "final", "finally", "for", "foreach", "foreach_reverse", "function",
                "goto", "if", "immutable", "import", "in", "inout", "interface", "invariant", "is",
                "lazy", "mixin", "module", "new", "nothrow", "null", "out", "override", "package",
                "pragma", "private", "protected", "public", "pure", "ref", "return", "scope",
                "shared", "static", "struct", "super", "switch", "synchronized", "template", "this",
                "throw", "traits", "true", "try", "typedef", "typeid", "typeof", "union",
                "unittest", "version", "void", "while", "with"])

        case .Matlab:
            .addWords([
                "break", "case", "catch", "classdef", "continue", "else", "elseif", "end",
                "enumeration", "events", "for", "function", "global", "if", "methods", "otherwise",
                "parfor", "persistent", "properties", "return", "spmd", "switch", "try", "while"])

        case .Tcl:
            .addWords([
                "after", "append", "apply", "array", "break", "catch", "concat", "continue", "dict",
                "else", "elseif", "error", "eval", "expr", "for", "foreach", "format", "global",
                "if", "incr", "info", "lappend", "lassign", "lindex", "linsert", "list", "llength",
                "lmap", "proc", "rename", "return", "set", "source", "string", "switch", "unset",
                "upvar", "variable", "while"])

        case .Awk:
            .addWords([
                "BEGIN", "END", "break", "continue", "delete", "do", "else", "exit", "for",
                "function", "getline", "if", "in", "next", "nextfile", "print", "printf", "return",
                "while"])

        case .Vim:
            .addWords([
                "autocmd", "break", "call", "catch", "command", "const", "continue", "def", "else", "elseif", "enddef", "export", "import",
                "endfor", "endfunction", "endif", "endtry", "endwhile", "execute", "finish", "for",
                "function", "if", "let", "return", "set", "silent", "throw", "try", "var", "vim9script", "while"])

        case .Latex:
            .addWords([
                "\\begin", "\\chapter", "\\documentclass", "\\else", "\\end", "\\fi", "\\if",
                "\\include", "\\input", "\\label", "\\newcommand", "\\paragraph", "\\ref",
                "\\renewcommand", "\\section", "\\subsection", "\\subsubsection", "\\usepackage"])

        case .Protobuf:
            .addWords([
                "bool", "bytes", "double", "enum", "extend", "extensions", "fixed32", "fixed64",
                "float", "group", "import", "int32", "int64", "map", "message", "oneof", "option",
                "optional", "package", "public", "repeated", "required", "reserved", "returns",
                "rpc", "service", "sfixed32", "sfixed64", "sint32", "sint64", "stream", "string",
                "syntax", "to", "uint32", "uint64", "weak"])

        case .GraphQl:
            .addWords([
                "directive", "enum", "extend", "false", "fragment", "implements", "input", "interface",
                "mutation", "null", "on", "query", "repeatable", "scalar", "schema", "subscription",
                "true", "type", "union"])

        case .Makefile:
            .addWords([
                "define", "else", "endef", "endif", "export", "if", "ifdef", "ifeq", "ifndef",
                "ifneq", "include", "override", "private", "sinclude", "undefine", "unexport",
                "vpath"])

        case .Dockerfile:
            .addWords([
                "add", "arg", "cmd", "copy", "entrypoint", "env", "expose", "from", "healthcheck",
                "label", "maintainer", "onbuild", "run", "shell", "stopsignal", "user", "volume",
                "workdir"])

        case .Nix:
            .addWords([
                "assert", "else", "false", "if", "in", "inherit", "let", "null", "or", "rec",
                "then", "true", "with"])

        case .Xml, .Html, .PlainText, .Diff:
            return
        }
    }
}

// Returns the base syntax colors shared by the code viewer and Markdown fences.
func genericSyntaxColors()->[GenericLexer.Style.count] Color
{
    return [Color{}, Color.fromArgb(0xFF6A9955), Color.fromArgb(0xFF569CD6), Color.fromArgb(0xFF4EC9B0),
            Color.fromArgb(0xFFCE9178), Color.fromArgb(0xFFB5CEA8), Color.fromArgb(0xFFDCDCAA), Color.fromArgb(0xFFC586C0),
            Color.fromArgb(0xFF569CD6), Color.fromArgb(0xFFC586C0), Color{}, Color{}]
}

func sourceSyntaxColors(theme: *const ThemeColors)->[GenericLexer.Style.count] Color
{
    var colors = genericSyntaxColors()
    colors[cast(u64, GenericLexer.Style.Default)]      = theme.richEdit_Text
    colors[cast(u64, GenericLexer.Style.PatchAdded)]   = theme.added
    colors[cast(u64, GenericLexer.Style.PatchRemoved)] = theme.removed
    for ref color, style in colors where style != cast(u64, GenericLexer.Style.Default)
    {
        color.ensureContrast(theme.richEdit_Bk, 4.5)
    }

    return colors
}

impl IRichEditLexer for GenericLexer
{
    mtd impl setup(_: *RichEditCtrl) {}

    mtd impl setupTheme(ed: *RichEditCtrl)
    {
        let colors = sourceSyntaxColors(ed.themeColors())
        for color, style in colors where style != cast(u64, Style.Default)
        {
            ed.styles[style].colFg = color
        }
    }

    mtd impl insertRune(_: *RichEditCtrl, _: rune)->bool => false

    mtd impl compute(linePrev: maybe *RichEditLine, line: *RichEditLine, lineNext: maybe *RichEditLine)
    {
        let previous = linePrev ? linePrev.lexerState() : 0
        let state    = .computeLine(line, previous)
        if line.setLexerState(state) and lineNext
        {
            lineNext.markStyleDirty()
        }
    }
}
