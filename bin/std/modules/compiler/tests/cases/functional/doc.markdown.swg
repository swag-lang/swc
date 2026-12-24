#global private

using Core

// Blocks: headings, tables, quotes, code with and without a language, and an empty block that writes nothing.
#test
{
    const Text = #raw """# Heading

                         | Name | Meaning |
                         |:---|---:|
                         | value | A value |

                         > NOTE: Read this.

                         ```swag

                         #[Swag.Inline]
                         const value = 1
                         Swag.assert(value)

                         ```

                         ```

                         plain payload

                         ```

                         ```
                         ```
                         """

    let html = Doc.markdownToHtml(Text)
    requirePart(html, "<h1 id=\"Heading\">Heading</h1>")
    requirePart(html, "<table class=\"table-markdown\">")
    requirePart(html, "<thead>\n<tr><th class=\"align-left\">Name</th><th class=\"align-right\">Meaning</th></tr>")
    requirePart(html, "<tbody>\n<tr><td class=\"align-left\">value</td><td class=\"align-right\">A value</td></tr>")
    requirePart(html, "blockquote-note")
    requirePart(html, "<span class=\"SAtr\">#[</span><span class=\"SNsp\">Swag</span>.<span class=\"SAtr\">Inline]</span>")
    requirePart(html, "<span class=\"SNsp\">Swag</span>.<span class=\"SFct\">assert</span>")
    requirePart(html, "<div class=\"code-block\"><span class=\"SCde\">plain payload</span></div>\n")
    requireNoPart(html, "<span class=\"SCde\"></span>")
}

// Lists: continued lines, nesting, numbers, code in an item, and descriptions.
#test
{
    const Text = #raw """- A list item that continues
                           on the following source line.
                         - A parent item:
                           - A nested item that also
                                   continues with aligned prose.
                           - Another nested item.
                         - A final item.

                         1. A numbered item that continues
                            on the following source line.
                         2. Another numbered item.

                         - A code parent:
                           - A nested code item:
                             ```
                             payload
                             ```

                         + 'fmt'
                             Selects the output format.
                         """

    let html = Doc.markdownToHtml(Text)
    requirePart(html, "<li>A list item that continues on the following source line.</li>")
    requirePart(html, "<li>A parent item:\n<ul>\n<li>A nested item that also continues with aligned prose.</li>\n<li>Another nested item.</li>\n</ul>\n</li>")
    requirePart(html, "<ol>\n<li>A numbered item that continues on the following source line.</li>\n<li>Another numbered item.</li>\n</ol>")
    requirePart(html, "A nested code item:\n<div class=\"code-block\"><span class=\"SCde\">payload</span></div>\n</li>")
    requirePart(html, "<div class=\"description-list-title\"><p><span class=\"code-inline\">fmt</span></p></div>")
    requirePart(html, "<div class=\"description-list-block\">\n<p>Selects the output format.</p>\n</div>")
}

// Rows without a line of dashes are a table without a header.
#test
{
    const Text = #raw """| pix   | address of the pixel
                         | index | the pixel index

                         Swag **does not require `break`** at the end of each case, and see https://swag-lang.org/index.php for more.
                         """

    let html = Doc.markdownToHtml(Text)
    requirePart(html, "<table class=\"table-markdown\">")
    requireNoPart(html, "<thead>")
    requireNoPart(html, "<p>|")
    requirePart(html, "<tr><td>pix</td><td>address of the pixel</td></tr>")
    requirePart(html, "<b>does not require <span class=\"code-inline\">break</span></b>")
    requirePart(html, "<a href=\"https://swag-lang.org/index.php\">https://swag-lang.org/index.php</a>")
}

// The code of a block comment keeps its indentation, with or without a star on each line.
#test
{
    const Plain = #raw """/*
                              Summary.

                              ```
                              zero
                                  four
                              ```
                              */"""
    const Star = #raw """/**
                          * ```
                          * zero
                          *     four
                          * ```
                          */"""
    const Expected = "<div class=\"code-block\"><span class=\"SCde\">zero\n    four</span></div>"
    for comment in [Plain, Star]
    {
        var html:     String
        var lines:    Array!{string}
        var settings: Swag.Build.GenDoc
        Doc.appendComment(ref lines, comment, 0)
        var writer = Doc.Markdown{html: ref html, settings: ref settings, links: {}}
        writer.write(lines.toSlice())
        requirePart(html, Expected)
    }
}

// The summary of a symbol in the search index is plain text, and leaves the code as it is.
#test
{
    Swag.require(Doc.summarize("Uses `CF_DIB`, `*u8`, and `a_b`.") == "Uses CF_DIB, *u8, and a_b.")
    Swag.require(Doc.summarize("`[name](path)` and [[Core.String]].") == "[name](path) and Core.String.")
    Swag.require(Doc.summarize("CF_DIB and **bold** and *italics*.") == "CF_DIB and bold and italics.")
    Swag.require(Doc.summarize("An unmatched `code_name") == "An unmatched `code_name")
    Swag.require(Doc.summarize("Un caract\u00E8re.") == "Un caract\u00E8re.")
}

// The words of a signature link to the declarations they are known to name, whatever has the same spelling.
#test
{
    const Code = "func accept(label: string = \"<&>\", first: Pixel.Image, second: Image, mode: Kind = .Image)"
    var html:       String
    var local:      Doc.LinkTable
    var external:   Doc.LinkTable
    var references: Array!{Doc.CodeReference}
    local.add("Image", {name: "Wrong.Image"})
    local.add("Owner.Kind.Image", {name: "Owner.Kind.Image"})
    external.add("Pixel.Image", {page: "std.pixel.html", name: "Pixel.Image"})
    var at = 0_u32
    for name in ["Pixel.Image", "Pixel.Image", "Owner.Kind.Image"]
    {
        at += cast(u32, Slice.findSubslice(cast([..] const u8, Code)[at to], cast([..] const u8, "Image")))
        references.add({at, 5, name})
        at += 5
    }

    var links = Doc.LinkScope{local: ref local, external: ref external}
    Doc.appendSignature(ref html, Code, ref links, references.toSlice())
    Swag.require(countParts(html, "href=\"std.pixel.html#Pixel_Image\">Image</a>") == 2)
    Swag.require(countParts(html, "href=\"#Owner_Kind_Image\">Image</a>") == 1)
    requireNoPart(html, "Wrong_Image")
    requirePart(html, "&lt;&amp;&gt;")
}

// A name of a sample leads to the declaration of the owner that it follows, whatever has the same short name.
#test
{
    var html:     String
    var local:    Doc.LinkTable
    var external: Doc.LinkTable
    local.addNames({name: "Prism.Pack.Source"}, .TopLevel)
    local.addNames({name: "Prism.Shader.Source"}, .TopLevel)
    external.addNames({page: "std.gui.html", name: "Gui.Markdown.Source"}, .TopLevel)
    external.addNames({page: "std.core.html", name: "Core.Math.Rectangle"}, .TopLevel)
    let links = Doc.LinkScope{local: ref local, external: ref external}
    Doc.appendCodeBlock(ref html, "let a = Prism.Shader.Source{}\nlet b = Math.Rectangle{}\nlet c = area.Rectangle\nlet d = Source{}", ref links)
    requirePart(html, "href=\"#Prism_Shader_Source\">Source</a>")
    Swag.require(countParts(html, "href=\"std.core.html#Core_Math_Rectangle\">Rectangle</a>") == 2)
    requireNoPart(html, "Markdown")
}

// The names of the fields and of the parameters of a type are not links.
#test
{
    const Type = "{transform: {color: color}, color \t: [Count] Foreign.Matrix, callback: func(transform: Foreign.Matrix)->color}"
    var html:     String
    var local:    Doc.LinkTable
    var external: Doc.LinkTable
    local.add("color", {name: "LocalColor"})
    local.add("Count", {name: "LocalCount"})
    external.add("transform", {page: "foreign.html", name: "Other.transform"})
    external.add("Foreign.Matrix", {page: "foreign.html", name: "Matrix"})
    let links = Doc.LinkScope{local: ref local, external: ref external}
    links.appendTypeName(ref html, Type)
    requireNoPart(html, "Other_transform")
    requirePart(html, "{transform: {color: <a href=\"#LocalColor\">color</a>}")
    requirePart(html, "color \t: [<a href=\"#LocalCount\">Count</a>]")
    requirePart(html, "func(transform: <a href=\"foreign.html#Matrix\">Foreign.Matrix</a>)-&gt;<a href=\"#LocalColor\">color</a>")
}

// No text makes the writer read past its end, wherever it is cut.
#test
{
    const Text = #raw """# T `a` **b** \* <b>

                         | a | b |
                         |:--|--:|
                         | `c` | [d](e) |

                         > TIP: x
                         > - y
                         >   1. z

                         ```swag
                         /* c */ #"raw"# "s\n" 0x1p-3 #[Swag.A("]")] 'c'
                         ```
                         + 'k'
                             v [[N|t]] ![i](j) https://a.b/c.
                         <div>
                         \"""

    for length in 0 to Text.count
    {
        var options: Doc.Options
        let part   = String.from(cast(string, cast([..] const u8, Text)[0 until length]))
        let html   = Doc.markdownToHtml(part)
        let source = SourceFile.fromText("cut.swg", part)
        let page   = Doc.makeSourcePage(ref source, ref options)
        discard Doc.summarize(part)
        Swag.require(countParts(html, "<table") == countParts(html, "</table>"))
        requirePart(page.html, "</html>")
    }
}

// The colors keep the encoding of the text, in a comment as in a string.
#test
{
    let html = Doc.markdownToHtml("```swag\nlet é = \"é→\" // 我\n```\n")
    requirePart(html, "let</span> é = <span class=\"SStr\">\"é→\"</span> <span class=\"SCmt\">// 我</span>")
}

// A byte that is not a character does not hide the rest of the code.
#test
{
    var text = String.from("```swag\nlet a = ")
    text.append(0xFF_u8)
    text.append(0_u8)
    text.append(" + 1\n```\n")
    let html = Doc.markdownToHtml(text)
    requirePart(html, " + <span class=\"SNum\">1</span>")
}

// A character literal has the color of a string, also when it holds a quote, and an apostrophe has none.
#test
{
    let html = Doc.markdownToHtml("```swag\nlet a = '\"' + '\\'' + '\\u00E9' + '我'_u32\nit's one's\n```\n")
    requirePart(html, "= <span class=\"SStr\">'\"'</span> + <span class=\"SStr\">'\\''</span> + <span class=\"SStr\">'\\u00E9'</span> + <span class=\"SStr\">'我'</span>_u32\n")
    requirePart(html, "it's one's")
}

// A number ends before the dots of a range.
#test
{
    let html = Doc.markdownToHtml("```swag\n1..2 1.5 1.\n```\n")
    requirePart(html, "<span class=\"SNum\">1</span>..<span class=\"SNum\">2</span> <span class=\"SNum\">1.5</span> <span class=\"SNum\">1.</span>")
}

// A backslash makes a bar a part of a cell, in its code too.
#test
{
    let html = Doc.markdownToHtml("| a \\| b | `c \\| d` |\n|---|---|\n| e | f \\|\n| | g |\n")
    requirePart(html, "<th>a | b</th><th><span class=\"code-inline\">c | d</span></th>")
    requirePart(html, "<td>e</td><td>f |</td></tr>\n<tr><td></td><td>g</td>")
}
