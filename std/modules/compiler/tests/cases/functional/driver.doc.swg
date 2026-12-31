#global #[Swag.StrictSafety]
#global private

using Core

// Returns a setup that gives a kind of documentation to a module.
private func setupOf(kind, more: string)->String
{
    return Format.toString("#run\n{\n    let itf = Swag.compiler()\n    let cfg = unwrap itf.getBuildCfg()\n    cfg.genDoc.kind = .%\n%}\n", kind, more)
}

// Adds a workspace of two modules that have an API, where the first one needs the second.
private func addLibraries(work: *DriverWorkspace)
{
    work.root = "tree"
    work.add("tree/runtime/r.swg", "#global public\n#global namespace Swag\n// A mark.\nstruct Mark {}\n")
    work.add("w/modules/a/module.swg", Format.toString("%#import(\"b\")\n", setupOf("Api", "    cfg.genDoc.outputName = \"lib.a\"\n    cfg.moduleNamespace = \"Alpha\"\n    cfg.genDoc.css = \"look/a.css\"\n")))
    work.add("w/modules/a/src/a.swg", "// Uses the other module.\npublic func use(value: B.Item) {}\n")
    work.add("w/modules/b/module.swg", setupOf("Api", "    cfg.genDoc.outputName = \"lib.b\"\n    cfg.genDoc.css = \"look/a.css\"\n"))
    work.add("w/modules/b/src/b.swg", "// An item.\npublic struct Item {}\n")
}

// The pages of a module come after those of the modules that it needs, and their links cross the modules.
#test
{
    var work: DriverWorkspace
    addLibraries(ref work)
    work.require("doc -w w -m a --doc-output-dir out",
                 "module ok: b, 2 files, lib.b.html\nmodule ok: a, 3 files, lib.a.html\nworkspace ok: w [a], 2 modules\ncommand ok: doc w [a]\nexit 0\n")
    requirePart(work.text("out/lib.a.html"), "<a href=\"lib.b.html#B_Item\">Item</a>")
    requirePart(work.text("out/lib.a.html"), "Alpha.use")
    requirePart(work.text("out/lib.a.html"), "href=\"look/a.css\"")
    requirePart(work.text("out/swag.runtime.html"), "Swag.Mark")
    Swag.require(work.has("out/look/a.css") and not work.has("w/.output"))
}

// The types that the sources do not state are there too when the imports make the compiler add sources of its own.
#test
{
    var work: DriverWorkspace
    addLibraries(ref work)
    work.add("w/modules/b/src/b.swg", "// An item.\npublic struct Item {}\nvar Half: f64\n#init { Half = Swag.sin(Half) }\npublic func count()->s16 => 4\n")
    work.add("w/modules/a/src/a.swg", "// Uses the other module.\npublic struct Box\n{\n    public size = #run B.count()     // Its size\n}\n")
    discard work.run("doc -w w -m a --doc-output-dir out")
    requirePart(work.text("out/lib.a.html"), "s16")
}

// A command on one module gives the details of its stages, and the default directory is in the module or in the workspace.
#test
{
    var work: DriverWorkspace
    addLibraries(ref work)
    let alone = work.run("doc -mf w/modules/b")
    requirePart(alone, "syntax ok: 2 files, ")
    requirePart(alone, " tokens\ndoc ok: 2 pages\ncommand ok: doc b\nexit 0\n")
    Swag.require(work.has("w/modules/b/.output/doc/lib.b.html"))

    let shared = work.run("doc -w w -m b --css base.css")
    requirePart(shared, "doc ok: 2 pages\nmodule ok: b, 2 files, lib.b.html\nworkspace ok: w [b], 1 module\ncommand ok: doc w [b]\nexit 0\n")
    Swag.require(work.has("w/.output/doc/base.css") and not work.has("w/.output/doc/look"))
    requirePart(work.text("w/.output/doc/lib.b.html"), "href=\"base.css\"")
}

// Nothing is written without output, and the style sheet stays with the pages.
#test
{
    var work: DriverWorkspace
    addLibraries(ref work)
    requirePart(work.run("doc -w w -m b --no-output-doc"), "module ok: b, 2 files, lib.b.html\n")
    Swag.require(not work.has("w/.output"))
    let refused = work.run("doc -w w -m b --css ../x.css --doc-output-dir out")
    requirePart(refused, "error[cmd_err_doc_file_write_failed]: cannot write documentation file 'x.css': the stylesheet path must stay inside the documentation output directory\ndoc error\nmodule error: b, 2 files\nworkspace error: w [b], 0/1 module\ncommand error: doc w [b], 1 error\nexit 5\n")
    Swag.require(not work.has("out") and not work.has("x.css"))
}

// Only the sources and the imports of the asked system count.
#test
{
    var work: DriverWorkspace
    work.root = "tree"
    work.add("tree/runtime/r.swg", "#global public\n#global namespace Swag\nenum TargetOs\n{\n    Windows\n    Linux\n}\n")
    work.add("m/module.swg", setupOf("Api", "    if #os == Swag.TargetOs.Windows { cfg.genDoc.titleContent = \"Glass\" } else { cfg.genDoc.titleContent = \"Bird\" }\n"))
    work.add("m/src/a.windows.swg", "#global if #os == Swag.TargetOs.Windows\npublic func pane() {}\n")
    work.add("m/src/a.linux.swg", "#global if #os == Swag.TargetOs.Linux\npublic func wing() {}\n")
    discard work.run("doc -mf m --os windows --doc-output-dir win")
    discard work.run("doc -mf m --os linux --doc-output-dir lin")
    requirePart(work.text("win/m.html"), "Glass")
    requirePart(work.text("win/m.html"), "M.pane")
    requireNoPart(work.text("win/m.html"), "M.wing")
    requirePart(work.text("lin/m.html"), "Bird")
    requirePart(work.text("lin/m.html"), "M.wing")
}

// A module of texts has a page for each one, with those that its setup adds.
#test
{
    var work: DriverWorkspace
    work.add("m/module.swg", setupOf("Pages", "    cfg.genDoc.morePages = \"../more.md\"\n"))
    work.add("m/src/b.md", "# Second\n")
    work.add("m/src/a.md", "# First\n")
    work.add("more.md", "# Third\n")
    requirePart(work.run("doc -mf m --doc-output-dir out"), "doc ok: 3 pages\n")
    requirePart(work.text("out/a.html"), "First")
    requirePart(work.text("out/more.html"), "Third")

    work.add("m/module.swg", setupOf("Pages", "    cfg.genDoc.morePages = \"none.md\"\n"))
    requirePart(work.run("doc -mf m --doc-output-dir out"), "error[cmd_err_invalid_file]: cannot use file 'm/none.md': path does not exist\n")
}

// A source that cannot be read leaves no page, and a module that the workspace ignores cannot be asked for.
#test
{
    var work: DriverWorkspace
    work.add("w/modules/a/module.swg", setupOf("Api", ""))
    work.add("w/modules/a/src/a.swg", "public func {\n")
    let wrong = work.run("doc -w w --doc-output-dir out")
    requirePart(wrong, "w/modules/a/src/a.swg:1:")
    requirePart(wrong, "module error: a, 1 file\nworkspace error: w, 0/1 module\n")
    Swag.require(not work.has("out"))

    work.add("w/modules/a/module.swg", setupOf("Api", "    cfg.ignoreInWorkspace = true\n"))
    requirePart(work.run("doc -w w -m a"), "error[cmd_err_workspace_requested_module_ignored]: requested workspace module 'a' is marked 'ignoreInWorkspace'\n")
}

// What the text of the sources does not say comes from a compilation of the module.
private const ComputedApi =
    """
        #global public
        enum Level { Low, High }
        struct Settings { level: Level }
        impl Settings
        {
        mtd setLevel(value: Level) { .level = value }
        mtd setLevel(value: s32) { .level = value > 0 ? Level.High : .Low }
        }
        struct Box!{T} { value: T }
        impl Box
        {
        mtd put(value: T) { .value = value }
        }
        #[Swag.ConstExpr]
        func isWide()->bool => #sizeof(Settings) > 0
        #[Swag.ConstExpr]
        func makeLevel()->Level => .High
        const Best: Settings = #run
        {
        var settings: Settings
        var box: Box!{s32}
        box.put(2)
        settings.setLevel(.High)
        return settings
        }
        struct Shape { public level = makeLevel() }
        #static if isWide() { func wide() {} } else { func narrow() {} }

        """

#test
{
    var work: DriverWorkspace
    work.root = "tree"
    work.add("tree/runtime/r.swg", "#global public\n#global namespace Swag\nstruct Mark {}\n")
    work.add("m/module.swg", setupOf("Api", ""))
    work.add("m/src/a.swg", ComputedApi)
    requirePart(work.run("doc -mf m --doc-output-dir out"), "doc ok: 2 pages\ncommand ok: doc m\nexit 0\n")
    let page = work.text("out/m.html")
    requirePart(page, "href=\"#M_Settings_setLevel\">setLevel</a></span>(.<span class=\"SCst\"><a href=\"#M_Level_High\">High</a>")
    requirePart(page, "href=\"#M_Box_put\">put</a>")
    requirePart(page, "<td id=\"M_Shape_level\" class=\"code-type\">level</td><td class=\"code-type\"><a href=\"#M_Level\">M.Level</a></td>")
    requirePart(page, "id=\"M_wide\"")
    requireNoPart(page, "M_narrow")

    // A wrong function does not keep the page from being made, and hides nothing of the rest.
    work.add("m/src/b.swg", "#global public\nfunc wrong()->s32 => nothing\n")
    requirePart(work.run("doc -mf m --doc-output-dir out"), "command ok: doc m\nexit 0\n")
    requirePart(work.text("out/m.html"), "href=\"#M_Settings_setLevel\">setLevel</a>")
}
