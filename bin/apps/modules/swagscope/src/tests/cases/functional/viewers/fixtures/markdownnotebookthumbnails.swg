#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// Markdown previews use the displayed label and the literal text of a fenced language.
#test
{
    let path = Testing.tempFilePath("scope-markdown-thumbnail-", ".md")
    defer discard catch File.delete(path)
    var source: String = "---\ndraft: private metadata\n---\n"
    source += """
        # Field *notes*

        [Visible label](https://example.invalid/hidden)

        ```python
        print("<tag>")
        ```
        """
    discard expect File.writeAllText(path, source.toString())
    let text = expect MarkdownText.loadPreviewText(path)
    Swag.require(text == "Field notes\nVisible label\nPYTHON\nprint(\"<tag>\")", text)
    let thumbnail = unwrap MarkdownText.viewerPlugin().thumbnail
    let image     = expect thumbnail(path, 96)
    Swag.require(image.isValid() and image.height == 96 and image.width < image.height)
}

// A producer notebook previews its first source cell instead of JSON metadata or a later cell.
#test
{
    let path = scopeTestFixturePath("ipynb/field-notes.ipynb")
    let text = expect Notebook.loadPreviewText(path)
    Swag.require(Utf8.contains(text, "Wetland survey") and Utf8.contains(text, "The north marsh was sampled after rain."))
    Swag.require(not Utf8.contains(text, "Python 3") and not Utf8.contains(text, "measurements ="))
    Swag.require(not Utf8.contains(text, "<img"), text)
    let thumbnail = unwrap Notebook.viewerPlugin().thumbnail
    let image     = expect thumbnail(path, 96)
    Swag.require(image.isValid() and image.height == 96 and image.width < image.height)
}

// A nested C++ fence inside a Markdown notebook cell preserves its own code as text.
#test
{
    let path = Testing.tempFilePath("scope-notebook-language-preview-", ".ipynb")
    defer discard catch File.delete(path)
    let json = #raw """
        {"nbformat":4,"cells":[{"cell_type":"markdown","source":["\n"]},
        {"cell_type":"markdown","source":"# Started\n\n```cpp\nstd::cout << \"<b>literal</b>\";\n```"},
        {"cell_type":"code","source":"later_code = 42","outputs":[]}]}
        """
    discard expect File.writeAllText(path, json)
    let text = expect Notebook.loadPreviewText(path)
    Swag.require(text == "Started\nCPP\nstd::cout << \"<b>literal</b>\";", text)
}

// Metadata-only Markdown and damaged or oversized notebooks leave the existing fallback.
#test
{
    let markdown  = Testing.tempFilePath("scope-empty-markdown-preview-", ".md")
    let damaged   = Testing.tempFilePath("scope-damaged-notebook-preview-", ".ipynb")
    let oversized = Testing.tempFilePath("scope-oversize-notebook-preview-", ".ipynb")
    defer discard catch File.delete(markdown)
    defer discard catch File.delete(damaged)
    defer discard catch File.delete(oversized)
    discard expect File.writeAllText(markdown, "---\ndraft: true\n---\n")
    discard expect File.writeAllText(damaged, """{"nbformat": 4, "cells": [""")
    var file = expect File.openWrite(oversized)
    expect file.resize(Notebook.PreviewFileLimit + 1)
    file.close()

    let markdownThumbnail = unwrap MarkdownText.viewerPlugin().thumbnail
    let notebookThumbnail = unwrap Notebook.viewerPlugin().thumbnail
    let markdownImage     = expect markdownThumbnail(markdown, 96)
    let damagedImage      = expect notebookThumbnail(damaged, 96)
    let oversizedImage    = expect notebookThumbnail(oversized, 96)
    Swag.require(not markdownImage.isValid() and not damagedImage.isValid() and not oversizedImage.isValid())
}
