#global #[Swag.StrictSafety]
#global private

using Core

// A chapter of the examples holds its parts in the table of contents, and each has its own anchors.
#test
{
    const Text = "/**\n## Shared heading\n*/\n"
    let chapter = SourceFile.fromText("001_000_chapter.swg", Text)
    let first   = SourceFile.fromText("001_001_first_topic.swg", Text)
    let second  = SourceFile.fromText("001_002_second_topic.swg", Text)
    let module  = SourceFile.fromText("module.swg", "")
    let options = Doc.Options{artifactName: "examples"}
    let page    = Doc.makeExamplesPage([ref second, ref module, ref chapter, ref first], ref options)
    Swag.require(page.name == "examples.html")
    requirePart(page.html, "<li><a href=\"#_001_000_chapter_swg\">Chapter</a>\n<ul>\n<li><a href=\"#_001_001_first_topic_swg\">First Topic</a></li>\n<li><a href=\"#_001_002_second_topic_swg\">Second Topic</a></li>\n</ul>\n</li>")
    requirePart(page.html, "id=\"_001_000_chapter_swg_Shared_heading\"")
    requirePart(page.html, "id=\"_001_001_first_topic_swg_Shared_heading\"")
    requirePart(page.html, "id=\"_001_002_second_topic_swg_Shared_heading\"")
    requireNoPart(page.html, "id=\"Shared_heading\"")
}

// A part without its chapter is at the root.
#test
{
    let part    = SourceFile.fromText("008_005_memory_and_atomic_intrinsics.swg", "/**\n## Example heading\n*/\n")
    let options = Doc.Options{artifactName: "examples"}
    let page    = Doc.makeExamplesPage([ref part], ref options)
    let item    = partBetween(page.html, "<li><a href=\"#_008_005_memory_and_atomic_intrinsics_swg\">", "</li>")
    requireNoPart(item, "<ul>")
    requirePart(page.html, "<h2 id=\"_008_005_memory_and_atomic_intrinsics_swg\">Memory and Atomic Intrinsics</h2>")
}

// The style sheet gives the measures that the pages count on.
#test
{
    let style = Doc.styleSheet()
    for part in [".site-header", ".code-block", ".search-panel", "--swag-measure: 120ch;", "width: min(100%, var(--swag-measure));", "border-radius: 4px;",
                 ".api-member-details", "clip-path: polygon(0 0, calc(100% - 18px)", "--swag-rail-width: 328px;", "--swag-rail-width: 272px;",
                 "overflow-x: hidden;", "text-overflow: ellipsis;",
                 ".right p {\n    width: 100%;\n    max-width: 100%;\n    text-wrap: pretty;",
                 ".container table,\n.code-block,\n.blockquote {\n    width: 100%;\n    max-width: 100%;"]
    {
        requirePart(style, part)
    }

    requireNoPart(style, "scroll-behavior: smooth")
}

// The search index has the characters of a heading, not their entities, after a quote too.
#test
{
    var text = String.from("# Page\n## Don't use < or &lt;\n")
    for i in 10     // A small page has no index.
    {
        text.appendFormat("## Part %\n", i)
    }

    let source  = SourceFile.fromText("m.md", text)
    let options = Doc.Options{}
    let page    = Doc.makeSourcePage(ref source, ref options)
    requirePart(page.html, "\"h|Don't use \\u003C or &lt;|")
}
