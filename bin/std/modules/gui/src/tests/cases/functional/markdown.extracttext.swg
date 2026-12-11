#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// The Markdown syntax supplies visible prose, labels, fenced code and table cells in order.
#test
{
    var source: String = "---\ndraft: private metadata\n---\n"
    source += """
        # Field *notes*

        [Open the map](https://example.invalid/ignored) and ![survey photograph](photo.png).

        ```python
        print("<b>literal</b>")
        ```

        | Site | Condition |
        | --- | --- |
        | A | **Dry** |
        """
    let text     = Markdown.extractText(source.toString())
    let expected = "Field notes\nOpen the map and survey photograph.\nPYTHON\nprint(\"<b>literal</b>\")\nSite Condition\nA Dry"
    Swag.require(text == expected, text)
}

// Embedded HTML follows its own reading projection inside a Markdown document.
#test
{
    let text = Markdown.extractText("""
        <div><p>Visible <b>HTML</b> text</p><script>hiddenSource()</script></div>

        The following *Markdown* paragraph.
        """)
    Swag.require(Utf8.contains(text, "Visible HTML text") and Utf8.contains(text, "The following Markdown paragraph."))
    Swag.require(not Utf8.contains(text, "hiddenSource"))
    Swag.require(Markdown.extractText("---\ndraft: true\n---\n").isEmpty())
}
