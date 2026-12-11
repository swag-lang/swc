#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

alias Style = Code.GenericLexer.Style

struct HighlightSample
{
    language: Code.SourceLanguage
    name:     string
    source:   string
    token:    string
    style:    Style = .Keyword
}

func assertSpan(editor: *RichEditCtrl, token: string, style: Style, sample: string)
{
    let text   = editor.textAndStyles()
    let offset = Utf8.fromUnicode(text.text.toSlice()).indexOf(token)
    Swag.require(offset != Swag.U64.Max, sample)
    for index in offset until offset + token.count
    {
        Swag.require(text.styles[index] == style, Format.toString("%: % at %", sample, token, index))
    }
}

// Every shipped syntax has a representative token. Reconfiguring the same lexer also tests
// that a word from one language does not leak into the next selection.
#test
{
    const Samples: [58] HighlightSample = [
        {.C, "sample.c", "_Generic(value, int: 1)", "_Generic"},
        {.Cpp, "cpp/sample.cpp", "template<class T> concept Value = requires { T{}; };", "requires"},
        {.CSharp, "sample.cs", "public required string Name { get; init; }", "required"},
        {.Java, "sample.java", "record Sample(int reading) {}", "record"},
        {.JavaScript, "sample.mjs", "const type = () => 1;", "type", .Default},
        {.TypeScript, "sample.tsx", "const value = data satisfies Reading;", "satisfies"},
        {.Go, "sample.go", "func read[T comparable](value T) {}", "comparable"},
        {.Rust, "sample.rs", "fn read<'a>(value: &'a str) -> &'a str { value }", "'a", .Default},
        {.Python, "sample.py", "match value:\n    case entry:\n        pass", "match"},
        {.Ruby, "sample.rb", "unless ready\n  yield result\nend", "unless"},
        {.Shell, "sample.sh", "elif test -f file; then echo a#b; fi", "elif"},
        {.PowerShell, "sample.ps1", "FuNcTiOn Read-Item { return $true }", "$true"},
        {.Php, "sample.php", "#[Entry]\nreadonly class Item {} # reading", "# reading", .Comment},
        {.Lua, "sample.lua", "local value = [=[a ] another]=]", "a ] another", .String},
        {.Sql, "sample.sql", "SELECT count(*) OVER (PARTITION BY entry)", "PARTITION"},
        {.Json, "json/sample.json", "{\"enabled\": true}", "\"enabled\"", .Type},
        {.Xml, "sample.xml", "<root value=\"a > b\">text</root>", "a > b", .String},
        {.Css, "sample.css", "@starting-style { body { --tone: red; } }", "@starting-style"},
        {.Yaml, "sample.yaml", "enabled: TRUE # reading", "TRUE"},
        {.Toml, "sample.toml", "enabled = true", "enabled", .Type},
        {.Config, "sample.ini", "; reading\nmode = true", "; reading", .Comment},
        {.Kotlin, "sample.kt", "suspend fun read() = value", "suspend"},
        {.Swift, "sample.swift", "actor Reader { func run() async {} }", "actor"},
        {.Dart, "sample.dart", "sealed class Reading {}", "sealed"},
        {.R, "sample.r", "if (ready) TRUE else NA", "TRUE"},
        {.Perl, "sample.pl", "my $entry = 42;", "my"},
        {.VisualBasic, "sample.vb", "Dim sample As Boolean ' reading", "' reading", .Comment},
        {.Shader, "sample.vert", "layout(location = 0) in vec3 position;", "layout"},
        {.CMake, "CMakeLists.txt", "IF(READY)\nENDIF()", "IF"},
        {.Batch, "sample.cmd", "@ReM reading\nSET name=value", "ReM reading", .Comment},
        {.Html, "sample.html", "<main\n  title=\"a > b\">text</main>", "title", .Keyword},
        {.Assembly, "sample.asm", "MOV eax, ebx ; reading", "MOV"},
        {.Zig, "sample.zig", "const result = comptime read();", "comptime"},
        {.Nim, "sample.nim", "when ready:\n  discard #[ reading ]#", "#[ reading ]#", .Comment},
        {.Haskell, "sample.hs", "value' = 1 {- reading -}", "{- reading -}", .Comment},
        {.Scala, "sample.scala", "given entry: Ordering[Int] = value", "given"},
        {.Groovy, "sample.groovy", "def result = true", "def"},
        {.Elixir, "sample.exs", "defmodule Reader do end", "defmodule"},
        {.Erlang, "sample.erl", "receive ok -> done end % reading", "receive"},
        {.Clojure, "sample.clj", "(if-let [reading value] 'ready)", "if-let"},
        {.Julia, "sample.jl", "#= reading =#\nfunction read() end", "#= reading =#", .Comment},
        {.Fortran, "sample.f90", "PROGRAM READER\nEND PROGRAM", "PROGRAM"},
        {.Pascal, "sample.pas", "BEGIN (* reading *) END", "(* reading *)", .Comment},
        {.D, "sample.d", "module reader; /+ reading +/", "/+ reading +/", .Comment},
        {.ObjectiveC, "sample.mm", "@interface Reader : NSObject", "@interface"},
        {.Matlab, "sample.m", "function value = read() % reading", "function"},
        {.Tcl, "sample.tcl", "set value #literal; # reading", "#literal", .Default},
        {.Awk, "sample.awk", "BEGIN { print 42 }", "BEGIN"},
        {.Vim, "sample.vim", "let reading = \"value\"", "\"value\"", .String},
        {.Latex, "sample.tex", "\\section{Reading}", "\\section"},
        {.Protobuf, "sample.proto", "message Reading { optional int32 value = 1; }", "optional"},
        {.GraphQl, "sample.graphql", "query { readings(active: false) }", "false"},
        {.Gradle, "build.gradle", "def value = 42", "def"},
        {.Makefile, "Makefile", "include common.mk", "include"},
        {.Dockerfile, "Dockerfile", "FROM scratch", "FROM"},
        {.Nix, "sample.nix", "let value = ''reading''; in value", "reading", .String},
        {.Diff, "sample.diff", "@@ -1 +1 @@\n-old\n+new", "+new", .PatchAdded},
        {.PlainText, "sample.txt", "class int type \"literal\"", "class int type \"literal\"", .Default}]

    var host: Testing.HeadlessHost
    host.setup(480, 200)
    let editor = RichEditCtrl.create(ref host.root, {0, 0, 460, 180})
    var lexer:   Code.GenericLexer
    var covered: [Code.SourceLanguage] bool
    editor.setLexer(ref lexer)
    for sample in Samples
    {
        Swag.require(not covered[sample.language], sample.name)
        covered[sample.language] = true
        if sample.language != .PlainText
        {
            Swag.require(Code.detectLanguage(sample.name) == sample.language, sample.name)
        }

        lexer.configure(sample.language)
        editor.setText(sample.source)
        editor.lexAll()
        assertSpan(editor, sample.token, sample.style, sample.name)
    }

    for language in Code.SourceLanguage
    {
        Swag.require(covered[language], Code.displayName(language))
    }
}

// Both patch suffixes open the read-only Code viewer, including when a changed line resembles
// a file header. Styling never omits the original lines.
#test
{
    const Lines = ["diff --git a/report.txt b/report.txt", "old mode 100644", "new mode 100755",
                   "--- a/report.txt", "+++ b/report.txt", "@@ -2,2 +2,2 @@ section", " context",
                   "--- item removed", "\\ No newline at end of file", "+++ item added",
                   "--- a/extra.txt", "+++ b/extra.txt", "@@ -0,0 +1 @@", "+note",
                   "Binary files a/figure.png and b/figure.png differ"]
    const Styles = [Style.PatchFile, Style.Comment, Style.Comment, Style.PatchFile, Style.PatchFile,
                    Style.PatchHunk, Style.Default, Style.PatchRemoved, Style.Comment, Style.PatchAdded,
                    Style.PatchFile, Style.PatchFile, Style.PatchHunk, Style.PatchAdded, Style.Comment]
    var source: String
    for line in Lines
    {
        source += line
        source += '\n'
    }

    var host: Testing.HeadlessHost
    host.setup(800, 600)
    defer host.shutdown()
    host.theme.setDark()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    for extension in [".diff", ".patch"]
    {
        if extension == ".patch"
        {
            host.theme.setLight()
        }

        let fileName = Testing.tempFilePath("scope-highlight-patch-", extension)
        defer discard catch File.delete(fileName)
        discard expect File.writeAllText(fileName, source)
        window.openFile(fileName)
        completeQueuedViewerFile(ref host, window)
        Swag.require(window.choices[window.activeChoiceIndex].key == "code")
        let view = assume cast(*Code.Panel, window.currentView)
        Swag.require(view.languageName == "Diff" and view.editor.isReadOnly())
        let ground  = view.editor.themeColors().richEdit_Bk
        let added   = view.editor.styles[cast(u64, Style.PatchAdded)].colFg
        let removed = view.editor.styles[cast(u64, Style.PatchRemoved)].colFg
        Swag.require(added != removed and
                     added.contrastRatio(ground) >= 4.5 and
                     removed.contrastRatio(ground) >= 4.5)
        view.editor.lexAll()
        let visible = view.editor.textAndStyles()
        Swag.require(Utf8.fromUnicode(visible.text.toSlice()) == source)
        for line, index in Lines
        {
            assertSpan(view.editor, line, Styles[index], fileName)
        }
    }
}

// Streaming can stop inside a tag, quoted text or a comment. Appending the next chunk must
// retain the preceding line's state and resume ordinary tokenization after the delimiter.
#test
{
    struct ChunkSample
    {
        language:   Code.SourceLanguage
        first:      string
        next:       string
        resumed:    string
        style:      Style
        after:      string
        afterStyle: Style
    }

    const Samples: [16] ChunkSample = [
        {.Cpp,        "const auto s = R\"(first line\n", "another \"quote\"\n)\"; return 3;",               "another",                .String,     "return",       .Keyword},
        {.Rust,       "/* outside /* inner\n",           "*/ resumed */ fn read() {}",                      "resumed",                .Comment,    "fn",           .Keyword},
        {.Rust,       "let content = br##\"first\n",     "\"# resumed\"##; let done = true;",               "resumed",                .String,     "done",         .Default},
        {.PowerShell, "<# first\n",                      "resumed #> PaRaM($true)",                         "resumed",                .Comment,    "PaRaM",        .Keyword},
        {.PowerShell, "$s = @'\n",                       "'quote' resumed\n'@\nreturn",                     "resumed",                .String,     "return",       .Keyword},
        {.Python,     "value = '''first\n",              "\"quote\" resumed'''\nelif ready:",               "resumed",                .String,     "elif",         .Keyword},
        {.Lua,        "--[==[ first\n",                  "]=] resumed ]==] local result",                   "resumed",                .Comment,    "local",        .Keyword},
        {.D,          "/+ first /+ inner\n",             "+/ resumed +/ module reader;",                    "resumed",                .Comment,    "module",       .Keyword},
        {.Swift,      "/* first /* inner\n",             "*/ resumed */ actor Reader {}",                   "resumed",                .Comment,    "actor",        .Keyword},
        {.JavaScript, "const value = `first\n",          "resumed`; let after = 1;",                        "resumed",                .String,     "let",          .Keyword},
        {.Go,         "const value = `first\n",          "\\`\nvar sample = 1",                             "\\",                     .String,     "var",          .Keyword},
        {.Nix,        "let value = ''first\n",           "resumed ''; in value",                            "resumed",                .String,     "in",           .Keyword},
        {.Matlab,     "%{\n",                            "still %} inline\n  %} \nfunction value = read()", "inline",                 .Comment,    "function",     .Keyword},
        {.Html,       "<main title=\"first\n",           "resumed > still quoted\">Outside</main>",         "resumed > still quoted", .String,     "Outside",      .Default},
        {.Xml,        "<root><![CDATA[first\n",          "<resumed>]]><child/>",                            "<resumed>",              .String,     "<child/>",     .Keyword},
        {.Diff,       "@@ -1 +1 @@\n--- prior\n",        "+++ resumed\n--- new file",                       "+++ resumed",            .PatchAdded, "--- new file", .PatchFile}]

    var host: Testing.HeadlessHost
    host.setup(480, 200)
    let editor = RichEditCtrl.create(ref host.root, {0, 0, 460, 180})
    var lexer: Code.GenericLexer
    editor.setLexer(ref lexer)
    for sample in Samples
    {
        lexer.configure(sample.language)
        editor.setText(sample.first)
        editor.lexAll()
        editor.addText(sample.next)
        editor.lexAll()
        let name = Code.displayName(sample.language)
        assertSpan(editor, sample.resumed, sample.style, name)
        assertSpan(editor, sample.after, sample.afterStyle, name)
    }
}
