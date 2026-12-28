#global private

using Core, Gui.Print

// The physical print projection retains visible formatting and avoids printing link targets.
#test
{
    const Source = #raw """

        # North Basin

        A **dry** day & clear sky. [Field notes](https://example.invalid/notes)

        - Sample A
        - [x] Sample B

        > A short quote

        | Station | Reading |
        | --- | ---: |
        | Reed bed | 12.5 |

        ```cpp
        if (h < 4) { return 0; }
        ```

        $$a^2+b^2=c^2$$

        """
    let html = expect Markdown.projectForPrint(Source)
    Swag.require(Utf8.contains(html, "<h1>North Basin</h1>"))
    Swag.require(Utf8.contains(html, "<b>dry</b> day &amp; clear sky."))
    Swag.require(Utf8.contains(html, "Field notes") and not Utf8.contains(html, "example.invalid"))
    Swag.require(Utf8.contains(html, "•</span> Sample A") and Utf8.contains(html, "[x]</span> Sample B"))
    Swag.require(Utf8.contains(html, "<blockquote>A short quote</blockquote>"))
    Swag.require(Utf8.contains(html, "<td>Reed bed</td><td>12.5</td>"))
    Swag.require(Utf8.contains(html, "if (h &lt; 4) { return 0; }"))
    Swag.require(Utf8.contains(html, "a^2+b^2=c^2</pre>"))
}

// A narrow sheet spans more than one page of the rendered source, using its printable area.
#test
{
    var source = String.from("# Field notes\n\n")
    for index in 40
    {
        source += Format.toString("Survey record % with observations from the previous morning.\n\n", index + 1)
    }

    var document = Document{kind: .Html, text: expect Markdown.projectForPrint(source)}
    let short    = Sheet{{160, 110}, {0, 0, 160, 110}}
    let tall     = Sheet{{160, 310}, {0, 0, 160, 310}}
    let pages    = expect prepare(ref document, short, {margin: 15})
    let repaged  = expect prepare(ref document, tall, {margin: 15})
    Swag.require(pages.pageCount > repaged.pageCount and repaged.pageCount > 1)
    let last = expect pages.render(pages.pageCount - 1, 144)
    Swag.require(last.width == 320 and last.height == 220)
}

// Oversized lines fail before the Markdown renderer allocates their inline representation.
#test
{
    var source: String
    for _ in 16 * 1024 + 1
    {
        source += "A"
    }

    var limited = false
    catch { discard try Markdown.projectForPrint(source) } as error
    {
        limited = error is Errors.OverflowError
    }

    Swag.require(limited)
}
