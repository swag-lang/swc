#global private

using Core, Gui, Pixel, Viewers

#test
{
    let source   = expect File.readAllText(scopeTestFixturePath("ipynb/field-notes.ipynb"))
    let document = expect Notebook.parseNotebook(source)
    Swag.require(document.nbformat == 4 and document.cells.count == 3)
    Swag.require(document.cells[0].cellType == "markdown" and
                 Utf8.contains(Notebook.joinLines(document.cells[0].source).toString(), "north marsh"))
    Swag.require(document.cells[1].cellType == "code" and document.cells[1].outputs.count == 3)
    Swag.require(document.cells[1].executionCount == "4")
    Swag.require(document.metadata.kernelspec.displayName == "Python 3" and
                 document.metadata.kernelspec.name == "python3")
    Swag.require(Notebook.joinLines(document.cells[1].outputs[0].text).toString() == "site,ph,temperature_c\nnorth-marsh,6.8,14.2\n")
    Swag.require(document.cells[1].outputs[2].errorName == "ValueError")
}

#test
{
    let source   = expect File.readAllText(scopeTestFixturePath("ipynb/field-notes.ipynb"))
    let document = expect Notebook.parseNotebook(source)
    let reading  = Notebook.renderMarkdown(ref document)
    let rendered = reading.toString()
    Swag.require(Utf8.startsWith(rendered, "# Wetland survey") and
                 Utf8.contains(rendered, "## Code cell 2 · In [4]") and
                 Utf8.contains(rendered, "Kernel: Python 3") and
                 Utf8.contains(rendered, "north-marsh,6.8,14.2") and
                 Utf8.contains(rendered, "ValueError"),
                 rendered)
    Swag.require(Utf8.contains(rendered, "Rich output omitted") and
                 Utf8.contains(rendered, "inspect unavailable MIME representations"))
    Swag.require(not Utf8.contains(rendered, "<img") and
                 not Utf8.contains(rendered, "![map]") and
                 not Utf8.contains(rendered, "[external]"))
}

// Jupyter toolbar icons have fixed passive text, while code and unknown markup keep their source.
#test
{
    const Input = #raw """

        {"nbformat":4,"cells":[{"cell_type":"markdown","source":[
        "Use `Shift-Enter` or the <button title='unused' onclick='unused'><i class='icon-step-forward fa fa-play' style='unused'></i></button> button.\n",
        "Then <button><i class='icon-stop fa fa-stop'></i></button> and <button><i class='fa fa-repeat icon-repeat'></i></button>.\n\n",
        "Example: ``<button><i class='fa-play'></i></button>``.\n\n",
        "~~~html\n<button><i class='fa-stop'></i></button>\n~~~\n\n",
        "Unknown: <button><i class='fa-playful'></i></button> and <img src='figure.png'>.\n",
        "Incomplete: <button><i class='fa-repeat'></i>."
        ]}]}
        """
    let document = expect Notebook.parseNotebook(Input)
    let reading  = Notebook.renderMarkdown(ref document)
    let rendered = reading.toString()
    Swag.require(Utf8.contains(rendered, "Use `Shift-Enter` or the “Run” button.") and
                 Utf8.contains(rendered, "Then “Stop” and “Restart”."))
    Swag.require(not Utf8.contains(rendered, "unused") and not Utf8.contains(rendered, "<img "))
    Swag.require(Utf8.contains(rendered, "``<button><i class='fa-play'></i></button>``") and
                 Utf8.contains(rendered, "~~~html\n<button><i class='fa-stop'></i></button>\n~~~"))
    Swag.require(Utf8.contains(rendered, "&lt;i class='fa-playful'&gt;") and
                 Utf8.contains(rendered, "&lt;i class='fa-repeat'&gt;"))
}

// Notebook metadata is a bounded inert reading; strings that resemble markup remain in a text fence.
#test
{
    let document = expect Notebook.parseNotebook("{\"cells\":[],\"metadata\":{\"kernelspec\":{\"display_name\":\"<script>alert(1)</script>\",\"name\":\"py```\",\"language\":\"python\"},\"language_info\":{\"name\":\"Python\",\"version\":\"3.13\"}},\"nbformat\":4}")
    let reading  = Notebook.renderMarkdown(ref document)
    let rendered = reading.toString()
    Swag.require(Utf8.contains(rendered, "Kernel: <script>alert(1)</script>") and
                 Utf8.contains(rendered, "Kernel identifier: py```") and
                 Utf8.contains(rendered, "````text") and
                 Utf8.contains(rendered, "Language version: 3.13"))
    Swag.require(not Utf8.contains(rendered, "<script>alert(1)</script>\n\n"))
}

#test
{
    var large: String
    for _ in 70 * 1024
    {
        large += 'x'
    }

    let bounded = Notebook.boundedText(large.toString())
    let expected = Format.toString("truncated at % KiB", Notebook.cellTextLimit() / 1024)
    Swag.require(bounded.count < large.count and Utf8.contains(bounded, expected.toString()))
}

#test
{
    let document = expect Notebook.parseNotebook("{\"cells\":[{\"cell_type\":\"markdown\",\"source\":\"# Scalar source\\nbody\"}],\"nbformat\":4}")
    Swag.require(document.cells.count == 1 and
                 Notebook.joinLines(document.cells[0].source).toString() == "# Scalar source\nbody")
}

#test
{
    let document = expect Notebook.parseNotebook("{\"cells\":[{\"cell_type\":\"code\",\"source\":[\"snippet = ```\\n<script>alert(1)</script>\"]}],\"nbformat\":4}")
    let reading  = Notebook.renderMarkdown(ref document)
    let rendered = reading.toString()
    Swag.require(Utf8.contains(rendered, "````text") and Utf8.contains(rendered, "<script>alert(1)</script>"))
}

// Standard display_data text/plain remains readable while sibling HTML/SVG MIME payloads stay inert.
#test
{
    let source   = expect File.readAllText(scopeTestFixturePath("ipynb/field-display.ipynb"))
    let document = expect Notebook.parseNotebook(source)
    let output   = document.cells[1].outputs[0]
    Swag.require(output.data.textPlain.count == 3 and
                 Notebook.joinLines(output.data.textPlain).toString() == "station  readings  median_ph\nnorth    3         6.9\nsouth    2         7.1\n")

    let reading  = Notebook.renderMarkdown(ref document)
    let rendered = reading.toString()
    Swag.require(Utf8.contains(rendered, "north    3         6.9") and
                 Utf8.contains(rendered, "Rich output omitted") and
                 Utf8.contains(rendered, "inspect unavailable MIME representations"))
    Swag.require(not Utf8.contains(rendered, "<table>") and
                 not Utf8.contains(rendered, "<svg>") and
                 not Utf8.contains(rendered, "active content"))
}

// Jupyter producers may store one plain MIME value as a scalar instead of an array.
#test
{
    let document = expect Notebook.parseNotebook("{\"cells\":[{\"cell_type\":\"code\",\"execution_count\":null,\"source\":[],\"outputs\":[{\"output_type\":\"display_data\",\"data\":{\"text/plain\":\"single result\"}}]}],\"nbformat\":4}")
    Swag.require(Notebook.joinLines(document.cells[0].outputs[0].data.textPlain).toString() == "single result")
    let rendered = Notebook.renderMarkdown(ref document)
    Swag.require(document.cells[0].executionCount == "null" and
                 Utf8.contains(rendered, "## Code cell 1 · In [ ]") and
                 not Utf8.contains(rendered, "Rich output omitted"))
}

#test
{
    const Input = #raw """

        {"cells":[{"cell_type":"code","source":[],"outputs":[
        {"output_type":"execute_result","data":{"text\u002fplain":"16512"}},
        {"output_type":"display_data","data":{"text/plain":[]}},
        {"output_type":"display_data","data":{}},
        {"output_type":"display_data","data":{"application/vnd.example+json":{"text/plain":"nested","execution_count":1.25}}}
        ]}],"nbformat":4}
        """
    let document = expect Notebook.parseNotebook(Input)
    let reading  = Notebook.renderMarkdown(ref document)
    let rendered = reading.toString()
    let notice   = Utf8.indexOf(rendered, "Rich output omitted")
    Swag.require(Utf8.contains(rendered, "16512") and not Utf8.contains(rendered, "nested"))
    Swag.require(notice < rendered.count and
                 not Utf8.contains(rendered[notice + 1 to], "Rich output omitted"))
}

// Saved images retain their original bytes, and malformed MIME falls back to readable text.
#test
{
    let red       = Image.create(1, 1, .RGBA8, [0xFF_u8, 0, 0, 0xFF])
    let bytes     = expect Png.encodeToBytes(red)
    let png       = Base64.encode(bytes.toSlice())
    let jpegBytes = (expect ImageCodecs.jpgEncoder().encode(ref red)).toArray()
    let jpeg      = Base64.encode(jpegBytes.toSlice())
    let half      = png.count / 2
    let input     = Format.toString(#raw """

        {"cells":[{"cell_type":"code","source":[],"outputs":[
        {"output_type":"display_data","data":{"image/png":"%","text/plain":"first alternative"}},
        {"output_type":"execute_result","data":{"image/png":["%","%"],"text/plain":"second alternative"}},
        {"output_type":"display_data","data":{"image/png":"unusable","image/jpeg":"%","text/plain":"JPEG alternative"}},
        {"output_type":"display_data","data":{"image/png":{"invalid":[true]},"text/plain":"readable fallback"}}
        ]}],"nbformat":4}

        """, png, png.toString()[until half], png.toString()[half to], jpeg)
    let document  = expect Notebook.parseNotebook(input)
    let rendered  = Notebook.renderMarkdown(ref document)
    let markup    = Format.toString("![Saved image](data:image/png;base64,%)", png)
    let first     = Utf8.indexOf(rendered, markup)
    Swag.require(first < rendered.count)
    let second = Utf8.indexOf(rendered.toString()[first + markup.count to], markup)
    let notice = Utf8.indexOf(rendered, "Rich output omitted")
    Swag.require(second < rendered.count and first + markup.count + second < notice)
    let jpegMarkup = Format.toString("![Saved image](data:image/jpeg;base64,%)", jpeg)
    Swag.require(Utf8.contains(rendered.toString(), jpegMarkup.toString()))
    Swag.require(Utf8.contains(rendered, "readable fallback"))
    Swag.require(not Utf8.contains(rendered, "first alternative") and not Utf8.contains(rendered, "second alternative"))
}

// Markdown images use the named bundle in their own cell while fenced examples and external URLs remain inert.
#test
{
    let red       = Image.create(1, 1, .RGBA8, [0xFF_u8, 0, 0, 0xFF])
    let pngBytes  = expect Png.encodeToBytes(red)
    let png       = Base64.encode(pngBytes.toSlice())
    let jpegBytes = (expect ImageCodecs.jpgEncoder().encode(ref red)).toArray()
    let jpeg      = Base64.encode(jpegBytes.toSlice())
    let input     = Format.toString(#raw """

        {"cells":[
        {"cell_type":"markdown","source":["Before ![Figure](attachment:plot.png) after.\n",
        "`![Literal](attachment:plot.png)`\n", "![Outside](https://example.org/image.png)\n",
        "![Active](attachment:plot.svg)\n"],"attachments":{
        "plot.png":{"image/png":"%"},"plot.svg":{"image/svg+xml":"<svg/>"}}},
        {"cell_type":"markdown","source":"![Missing](attachment:plot.png)"},
        {"cell_type":"markdown","source":"![Second](attachment:plot.png)",
        "attachments":{"plot.png":{"image/png":"invalid","image/jpeg":"%"}}}
        ],"nbformat":4}

        """, png, jpeg)
    let document  = expect Notebook.parseNotebook(input)
    let rendered  = Notebook.renderMarkdown(ref document)
    let markup    = Format.toString("Before ![Figure](data:image/png;base64,%) after.", png)
    let next      = Format.toString("![Second](data:image/jpeg;base64,%)", jpeg)
    Swag.require(Utf8.contains(rendered.toString(), markup.toString()))
    Swag.require(Utf8.contains(rendered.toString(), next.toString()))
    Swag.require(Utf8.contains(rendered, "](attachment:plot.png)"))
    Swag.require(Utf8.contains(rendered, "Notebook attachment unavailable"))
    Swag.require(not Utf8.contains(rendered, "![Missing](data:") and
                 not Utf8.contains(rendered, "![Literal](data:") and
                 not Utf8.contains(rendered, "![Outside](https:") and
                 not Utf8.contains(rendered, "data:image/svg+xml"))
}

// A flat saved table becomes readable Markdown, while an unsupported HTML alternative uses text.
#test
{
    const Input = #raw """

        {"cells":[{"cell_type":"code","source":[],"outputs":[
        {"output_type":"execute_result","data":{"text/html":["<div><style scoped>td { color: red; }</style>",
        "<table><thead><tr><th></th><th>A</th><th>B</th></tr></thead>",
        "<tbody><tr><th>1</th><td>A1</td><td>B1</td></tr></tbody></table></div>"],"text/plain":"flat alternative"}},
        {"output_type":"display_data","data":{"text/html":"<table><tr><th colspan='2'>Merged</th></tr></table>",
        "text/plain":"merged fallback"}}
        ]}],"nbformat":4}

        """
    let document = expect Notebook.parseNotebook(Input)
    let reading  = Notebook.renderMarkdown(ref document)
    Swag.require(Utf8.contains(reading, "|  | A | B |\n| --- | --- | --- |\n| 1 | A1 | B1 |"))
    Swag.require(Utf8.contains(reading, "merged fallback") and Utf8.contains(reading, "Rich output omitted"))
    Swag.require(not Utf8.contains(reading, "flat alternative") and not Utf8.contains(reading, "<style"))
}

#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    let fileName = scopeTestFixturePath("ipynb/field-notes.ipynb")
    let result   = openTestViewer(Notebook.viewerPlugin(), ref host.root, fileName, commandParent: ref host.root)
    Swag.require(result.view != null and result.view is Notebook.Panel)
    let panel = assume cast(*Notebook.Panel, result.view)
    settleNotebook(ref host, panel)
    Swag.require(panel.countText() == "3 cells")
    Swag.require(not panel.markdown!.hasUnloadedSource())
}

// Delivers the parsed notebook, then lays out what the view wants of it.
func settleNotebook(host: *Testing.HeadlessHost, panel: *Notebook.Panel)
{
    panel.load.task.wait()
    Threading.waitUntil("the notebook to settle", func|host, panel|()->bool
    {
        Swag.drainWork()
        host.pump()
        if not panel.load.isPending() and panel.markdown and not panel.markdown.isLoading()
        {
            return true
        }

        host.fireTimers()
        discard host.render(ref host.surfaceWnd)
        return false
    })
}

func windowCount(wnd: *Wnd)->u64
{
    var result = 1_u64
    for child in wnd.children
    {
        result += windowCount(child)
    }

    return result
}

// A long notebook only holds windows for the cells around the reading position. The outline
// reaches the others, and the whole document can be copied from any of them.
#[Swag.TestTag("stress")]
#test
{
    const Cells = 3_000_u64
    var source = String.from(#raw """{"nbformat":4,"cells":[""")
    for index in Cells
    {
        if index
        {
            source += ","
        }

        source += Format.toString(#raw """

            {"cell_type":"markdown","source":"# Station %\n\nReading number % of the survey."},
            {"cell_type":"code","source":"measure(%)","outputs":[{"output_type":"stream","text":"value %"}]}

            """, index, index, index, index)
    }

    source += "]}"
    let fileName = Testing.tempFilePath("scope-long-notebook-", ".ipynb")
    discard expect File.writeAllText(fileName, source.toString())
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    let window  = framedViewerWindow(ref host, fileName, false)
    let panel   = assume cast(*Notebook.Panel, window.currentView)
    let outline = panel.outline
    settleNotebook(ref host, panel)
    let view = unwrap panel.markdown
    Swag.require(panel.cellCount == Cells * 2 and outline.headings.count == Cells * 2 + 1)
    Swag.require(windowCount(view) < 1_000, Format.toString("% windows", windowCount(view)))

    for row in [Cells * 2 - 40, Cells, 0]
    {
        let offset = outline.headings[row].sourceOffset
        outline.sigSelected.call(outline, offset)
        settleNotebook(ref host, panel)
        Swag.require(view.readingOffset() == offset, Format.toString("heading %", row))
        Swag.require(windowCount(view) < 1_000, Format.toString("% windows", windowCount(view)))
    }

    view.selectAll()
    let text = view.selectedText()
    Swag.require(Utf8.startsWith(text, "Station 0\nReading number 0 of the survey."), text.toString()[until 80])
    Swag.require(Utf8.contains(text.toString(), Format.toString("Reading number % of the survey.", Cells - 1).toString()))
    view.clearSelection()
    Swag.require(not view.hasSelection() and view.selectedText().isEmpty())
}

// Saved images stay out of the text, which names them by index.
#test
{
    let red      = Image.create(1, 1, .RGBA8, [0xFF_u8, 0, 0, 0xFF])
    let bytes    = expect Png.encodeToBytes(red)
    let png      = Base64.encode(bytes.toSlice())
    let input    = Format.toString(#raw """

        {"cells":[{"cell_type":"code","source":[],"outputs":[
        {"output_type":"display_data","data":{"image/png":"%"}}]}],"nbformat":4}

        """, png)
    let document = expect Notebook.parseNotebook(input)
    var images: Array!{String}
    let text     = Notebook.renderMarkdown(ref document, ref images)
    Swag.require(images.count == 1 and images[0] == Format.toString("data:image/png;base64,%", png))
    Swag.require(Utf8.contains(text, "![Saved image](data:0)") and not Utf8.contains(text.toString(), png.toString()))
}

// Notebook Markdown headings from both authored cells and the rendered cell labels navigate to
// their exact source positions, without resolving offsets against the original JSON file.
#test
{
    var host: Testing.HeadlessHost
    let window  = framedViewerWindow(ref host, scopeTestFixturePath("ipynb/field-notes.ipynb"), false)
    let panel   = assume cast(*Notebook.Panel, window.currentView)
    let view    = unwrap panel.markdown
    let outline = assume cast(*DocumentOutline, window.currentSidePanelHost!.children[0].children[0])
    Swag.require(outline.rows.count >= 4 and outline.rowTitles[0].toString() == "Wetland survey")
    outline.toggle.setChecked(true)
    outline.toggle.sigCheckedChanged.call(outline.toggle)

    outline.list.selectLine(1)     // The code cell heading is an outline destination too.
    let codeCell = outline.headings[1].sourceOffset
    Swag.require(view.readingOffset() == codeCell)
    outline.list.selectLine(0)     // An authored Markdown heading remains navigable after sanitization.
    Swag.require(view.readingOffset() == outline.headings[0].sourceOffset)

    registerAppStrings(ref host.app.resources)
    defer expect host.app.setLanguage(ReferenceLanguage)
    outline.list.selectLine(1)
    expect host.app.setLanguage("fr")
    settleNotebook(ref host, panel)
    Swag.require(window.currentView == panel)
    Swag.require(outline.rowTitles[0].toString() == "Wetland survey")
    Swag.require(Utf8.startsWith(outline.rowTitles[1], "Cellule de code"))
    Swag.require(window.instances[window.activeChoiceIndex].details == "3 cellules")
    Swag.require(panel.markdown.readingOffset() == outline.headings[1].sourceOffset)
}

#test
{
    var errorOutcome: Swag.Error
    discard catch Notebook.parseNotebook("{\"cells\": [\"unfinished\"]") into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

// Code reaches the reader byte for byte and a quote stays a quote, while prose stays inert, even
// where a backtick cannot be paired the way it looks.
#test
{
    const Input = #raw """

        {"nbformat":4,"cells":[
        {"cell_type":"markdown","source":"Read `a[0] -> !x` first.\n\n> A quoted <b>note</b>, see [there](https://example.org)\n\n```c\nif (a[0] > 1) p->x = !y;\n```\n\n[start](x) of a line"},
        {"cell_type":"markdown","source":"An unpaired ` mark\nthen `<img src=1>` here.\n\n*open `<img src=2>*` span\n\n| `a | <img src=3>` |\n\n> ```\n> <img src=4>\n\n$$\n```\n$$\n<img src=5>\n\n~~~\nunended"}
        ]}
        """
    let document = expect Notebook.parseNotebook(Input)
    let reading  = Notebook.renderMarkdown(ref document)
    let rendered = reading.toString()
    Swag.require(Utf8.contains(rendered, "Read `a[0] -> !x` first.") and
                 Utf8.contains(rendered, "if (a[0] > 1) p->x = !y;"), rendered)
    Swag.require(Utf8.contains(rendered, "\n> A quoted &lt;b&gt;note&lt;/b&gt;, see &#91;there\\](https://example.org)") and
                 Utf8.contains(rendered, "&#91;start\\](x) of a line"), rendered)
    Swag.require(not Utf8.contains(rendered, "<img") and Utf8.contains(rendered, "unended\n~~~"), rendered)
}
