#global public
#global namespace Doc

using Core

// Path of the style sheet of the pages, unless the settings name one.
internal const DefaultStyleSheet = "style.css"

// Selects how the pages of a module look and what they are called.
//
// The settings of the build configuration of a module are used as they are, whoever reads them.
struct Options
{
    public
    {
        settings:      Swag.Build.GenDoc     // Shape, title and look of the pages
        artifactName:  string = ""           // Name of the module, for the pages that no setting names
        workspaceName: string = ""           // Name of the workspace of the module, if it has one
        version:       string = ""           // Version shown at the bottom of the pages, or nothing for the one of this compiler
    }
}

// Holds one file of a documentation.
struct Page
{
    public name: String     // Name of the file, extension included
    public html: String     // Content of the file
}

// Returns the style sheet that every page needs, to write at the path of [[Swag.Build.GenDoc.css]].
func styleSheet()->String
{
    var result: #returntype
    appendResource(ref result, #include("style.css"))
    return result
}

// Returns the HTML of a text in the Markdown of documentation comments. A reference such as `[[Name]]` stays as it is.
func markdownToHtml(text: string)->String
{
    var result:   #returntype
    var settings: Swag.Build.GenDoc
    var writer = Markdown{html: ref result, settings: ref settings, links: {}}
    writer.write(text)
    return result
}

// Returns the page of one source: a Markdown text, or Swag code with its prose between `/**` and `*/`.
//
// The page has the name of the source. Each source gives its own page, so several can be made at the same time.
func makeSourcePage(source: *const SourceFile, options: *const Options)->Page
{
    let stem  = fileStem(source.path)
    let title = stem == "index" ? options.title() : titleOf(stem)
    var content: PageContent
    content.title        = title
    content.isSinglePage = true

    var writer = Markdown{html: ref content.article, settings: ref options.settings, links: {}}
    if hasExtension(source.path, ".md")
    {
        writer.write(source.text())
    }
    else
    {
        writeExample(ref writer, source.text())
    }

    content.index.addHeadings(content.article)
    return {String.join(stem, ".html"), makeHtml(ref options.settings, ref content, options.generator())}
}

// Returns the page of numbered sources: `002_000_types.swg` is a chapter, and `002_003_arrays.swg` a part of it.
//
// The sources are taken in the order of their names, and those without such a number are left out.
func makeExamplesPage(sources: [..] const (*const SourceFile), options: *const Options)->Page
{
    var sorted: Array!{*const SourceFile}
    for source in sources where isNumbered(fileStem(source.path))
    {
        sorted.add(source)
    }

    sorted.sort(func(left, right)->s32 => compareBytes(fileName(left.path), fileName(right.path)))

    let title = options.title()
    var content: PageContent
    content.title = title
    content.toc.append("<h2>")
    appendEscaped(ref content.toc, options.contentsTitle())
    content.toc.append("</h2>\n<ul>\n")
    content.article.append("<h1>")
    appendEscaped(ref content.article, title)
    content.article.append("</h1>\n")

    var chapters = ChapterList{toc: ref content.toc}
    var writer   = Markdown{html: ref content.article, settings: ref options.settings, links: {}}
    for source in sorted
    {
        writeChapter(ref writer, ref chapters, source)
    }

    chapters.close()
    content.toc.append("</ul>\n")
    content.index.addHeadings(content.article)
    return {options.fileName(), makeHtml(ref options.settings, ref content, options.generator())}
}

impl Options
{
    internal mtd const generator()->String
    {
        return .version.count ? String.from(.version) : Format.toString("%.%.%", CompilerVersion, CompilerRevision, CompilerBuildNum)
    }

    // Returns the title of the page of the module.
    mtd const title()->String
    {
        return .settings.titleContent.count ? String.from(.settings.titleContent) : String.join("Module ", .artifactName)
    }

    // Returns the title of the table of contents.
    mtd const contentsTitle()->string => .settings.titleToc.count ? unwrap .settings.titleToc : "Table of Contents"

    // Returns the name of the file of the page of the module.
    mtd const fileName()->String
    {
        var name: String
        if .settings.outputName.count
        {
            name = .settings.outputName
        }
        else if .workspaceName.count
        {
            name = String.join(.workspaceName, ".", .artifactName)
        }
        else
        {
            name = .artifactName
        }

        for ref c in name.bytes()
        {
            deref c = toLower(deref c)
        }

        name.append(".html")
        return name
    }
}

// Writes the two levels of the table of contents of the numbered sources.
private struct ChapterList
{
    toc:     *String
    chapter: string = ""     // Number of the open chapter
    level:   u32    = 1
    isOpen:  bool     // An item waits for its end
}

private impl ChapterList
{
    // Opens the place of a source, and returns its level. A part without its chapter takes the first one.
    mtd open(number, part: string)->u32
    {
        var level = part == "000" ? 1_u32 : 2
        if level == 1
        {
            .chapter = number
        }
        else if .chapter != number
        {
            level = 1
        }

        if .level < level
        {
            .toc.append("\n<ul>\n")
            .level += 1
        }
        else
        {
            .toc.append(.isOpen ? "</li>\n" : "")
            .leave(level)
        }

        .isOpen = true
        return level
    }

    mtd close()
    {
        .toc.append(.isOpen ? "</li>\n" : "")
        .leave(1)
    }

    mtd leave(level: u32)
    {
        while .level > level
        {
            .toc.append("</ul>\n</li>\n")
            .level -= 1
        }
    }
}

private func writeChapter(writer: *Markdown, chapters: *ChapterList, source: *const SourceFile)
{
    let name  = fileName(source.path)
    let stem  = fileStem(name)
    let title = titleOf(cut(stem, 8))
    let level = chapters.open(cut(stem, 0, 3), cut(stem, 4, 7))
    var anchor: String
    appendAnchor(ref anchor, name)

    chapters.toc.append("<li><a href=\"#")
    chapters.toc.append(anchor)
    chapters.toc.append("\">")
    appendEscaped(chapters.toc, title)
    chapters.toc.append("</a>")

    let html = writer.html
    let tag  = level == 1 ? "h2" : "h3"
    html.append("<")
    html.append(tag)
    html.append(" id=\"")
    html.append(anchor)
    html.append("\">")
    appendEscaped(html, title)
    html.append("</")
    html.append(tag)
    html.append(">\n")

    writer.anchorPrefix = anchor.toString()
    if hasExtension(name, ".md")
    {
        writer.write(source.text(), level + 1)
    }
    else
    {
        writeExample(writer, source.text())
    }
}

private func isNumbered(stem: string)->bool
{
    const Shape = "000_000_"

    if stem.count <= Shape.count
    {
        return false
    }

    for c, i in Shape
    {
        if c == '_' ? stem[i] != '_' : not isDigit(stem[i])
        {
            return false
        }
    }

    return true
}

// Writes a source whose prose is between `/**` and `*/`.
private func writeExample(writer: *Markdown, text: string)
{
    let first = writer.lines.count
    appendLines(ref writer.lines, text)
    let last  = writer.lines.count
    var index = first
    while index < last
    {
        let isStart = index == first
        writer.joined.clear()
        while index < last and not hasAt(trim(writer.lines[index]), 0, "/**")
        {
            writer.joined.append(writer.lines[index])
            writer.joined.append("\n")
            index += 1
        }

        if not isStart or not isPreamble(writer.joined)
        {
            appendCodeBlock(writer.html, writer.joined, ref writer.links)
        }

        index += 1
        let proseFirst = index
        while index < last and not hasAt(trim(writer.lines[index]), 0, "*/")
        {
            index += 1
        }

        if proseFirst < last
        {
            writer.writeRange(proseFirst, index, 2)
        }

        index += 1
    }

    writer.lines.remove(first, writer.lines.count - first)
}

// Returns whether a code holds only the `#global` lines that every source of a module needs.
private func isPreamble(code: string)->bool
{
    var lines: Array!{string}
    appendLines(ref lines, code)
    var hasDirective = false
    for line in lines where trim(line).count
    {
        if not hasAt(trim(line), 0, "#global")
        {
            return false
        }

        hasDirective = true
    }

    return hasDirective
}
