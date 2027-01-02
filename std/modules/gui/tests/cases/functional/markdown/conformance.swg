#global #[Swag.StrictSafety]
#global private

using Swag, Core

// A leading `---` is a thematic break unless a closed envelope of metadata follows it.
#test
{
    let rule = Markdown.parseBlocks("---\n\n# Title\n\nBody.\n\n---\n")
    Swag.require(rule.count == 4 and rule[0].kind == .Rule and rule[1].kind == .Heading1)

    let prose = Markdown.parseBlocks("---\nPlain words.\n\n---\n")
    Swag.require(prose[0].kind == .Rule)

    let metadata = Markdown.parseBlocks("---\n# comment\ntitle: Notes\ntags:\n  - a\n\nlayout: page\n---\nBody.\n")
    Swag.require(metadata.count == 2 and metadata[0].kind == .Metadata and metadata[1].kind == .Paragraph)

    let unclosed = Markdown.parseBlocks("---\ntitle: Notes\n\n# Title\n")
    Swag.require(unclosed[0].kind == .Rule and unclosed[unclosed.count - 1].kind == .Heading1)
}

// Metadata longer than a file-read chunk keeps its blank lines and stays one block.
#test
{
    let fileName = Testing.tempFilePath("markdown-long-metadata-", ".md")
    defer discard catch File.delete(fileName)
    var source = String.from("---\ntitle: Notes\n")
    for index in 600
    {
        source += Format.toString("key_%: a value long enough to cross the read boundary\n\n", index)
    }

    source += "---\n\nAfter the metadata."
    discard expect File.writeAllBytes(fileName, cast([..] const u8, source.toString()))

    var host: Testing.HeadlessHost
    host.setup(720, 480)
    let view = Markdown.View.createFile(ref host.root, fileName)
    view.resize(720, 480)
    view.applyLayout()
    view.jumpToEnd = true
    for _ in 128 where view.hasUnloadedSource()
    {
        view.streamStep()
    }

    Swag.require(not view.hasUnloadedSource() and view.blocks.count == 2)
    Swag.require(view.blocks[0].kind == .Metadata and view.blocks[1].searchText.toString() == "After the metadata.")
}

// Display math that never closes stays literal up to the next blank line, heading or fence.
#test
{
    let blank = Markdown.parseBlocks("$$\nE = mc^2\n\nProse follows.\n\n## Next\n")
    Swag.require(blank.count == 3 and blank[0].kind == .Code)
    Swag.require(blank[0].text.toString() == "$$\nE = mc^2\n")
    Swag.require(blank[1].kind == .Paragraph and blank[2].kind == .Heading2)

    let heading = Markdown.parseBlocks("\\[\nx\n## Next\n")
    Swag.require(heading.count == 2 and heading[0].kind == .Code and heading[1].kind == .Heading2)

    let closed = Markdown.parseBlocks("$$\na\n+ b\n$$\n")
    Swag.require(closed.count == 1 and closed[0].kind == .Math)
}

// Every HTML5 name and every number decodes, and each one needs its semicolon.
#test
{
    let blocks = Markdown.parseBlocks("&frac34; &larr; &alpha; &notin; &lt; &#0; &#x41; &copy &nosuch; &#12345678;\n")
    var inline = Markdown.parseBlocks("x")
    Swag.require(blocks.count == 1 and inline.count == 1)
    Swag.require(blocks[0].text.toString() == "¾ ← α ∉ << \uFFFD A &copy &nosuch; &#12345678;")
}
