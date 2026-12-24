#global internal
#global namespace Doc

using Core

// Holds what one page shows between its header and its footer.
struct PageContent
{
    title:        string = ""
    toc:          String     // Table of contents, in HTML
    article:      String     // Text of the page, in HTML
    index:        SearchIndex
    isSinglePage: bool     // The page has no table of contents
}

private const DefaultLinks: [?] string = [
    "Home=index.html",
    "Documentation=language.html",
    "Runtime=swag.runtime.html",
    "Std=std.html",
    "YouTube=https://www.youtube.com/channel/UC9dkBu1nNfJDxUML7r7QH1Q",
    "GitHub=https://github.com/swag-lang/swc"]

// Returns the HTML of a page.
func makeHtml(settings: *const Swag.Build.GenDoc, content: *const PageContent, version: string)->String
{
    var html: #returntype
    html.reserve(content.toc.length + content.article.length + content.index.rows.length + 16384)
    appendHead(ref html, settings, content.title)
    appendHeader(ref html, settings)

    html.append(content.isSinglePage ? "<main class=\"container single-page\">\n" : "<main class=\"container\">\n")
    if not content.isSinglePage
    {
        html.append("<aside class=\"left\"><nav class=\"left-page\" aria-label=\"Contents\">\n")
        html.append(content.toc)
        html.append("</nav></aside>\n")
    }

    html.append("<section class=\"right\"><article class=\"right-page\" id=\"content\">\n")
    html.append(content.article)
    html.append("</article>\n")
    appendFooter(ref html, settings, version)
    html.append("</section>\n</main>\n")
    content.index.appendScript(ref html, settings)
    html.append("</body>\n</html>\n")
    return html
}

private func appendHead(html: *String, settings: *const Swag.Build.GenDoc, title: string)
{
    const Themes = ["", " data-theme=\"light\"", " data-theme=\"dark\""]

    html.append("<!DOCTYPE html>\n<html lang=\"en\"")
    html.append(Themes[cast(u64, settings.theme)])
    html.append(" style=\"--swag-code-default: ")
    appendColor(html, settings.syntaxDefaultColor)
    if settings.accentColor
    {
        html.append("; --swag-accent: ")
        appendColor(html, settings.accentColor)
    }

    html.append("\">\n<head>\n<meta charset=\"UTF-8\">\n")
    html.append("<meta name=\"viewport\" content=\"width=device-width, initial-scale=1.0\">\n")
    if title.count
    {
        html.append("<title>")
        appendEscaped(html, title)
        html.append("</title>\n")
    }

    if let icon = settings.icon where icon.count
    {
        html.append("<link rel=\"icon\" type=\"")
        html.append(hasEnd(icon, ".svg") ? "image/svg+xml" : hasEnd(icon, ".png") ? "image/png" : "image/x-icon")
        html.append("\" href=\"")
        appendAttribute(html, icon)
        html.append("\">\n")
    }

    html.append("<link rel=\"stylesheet\" type=\"text/css\" href=\"")
    appendAttribute(html, settings.css.count ? unwrap settings.css : DefaultStyleSheet)
    html.append("\">\n</head>\n<body>\n")
}

private func appendColor(html: *String, color: u32)
{
    const Digits = "0123456789abcdef"

    html.append("#")
    for i in 6
    {
        html.append(Digits[(color >> cast(u32, 20 - i * 4)) & 15])
    }
}

private func appendHeader(html: *String, settings: *const Swag.Build.GenDoc)
{
    html.append("<a class=\"skip-link\" href=\"#content\">Skip to content</a>\n")
    html.append("<header class=\"site-header\">\n<nav class=\"site-nav\" aria-label=\"Main navigation\">\n")
    html.append("<a class=\"site-brand\" href=\"")
    appendAttribute(html, settings.brandUrl.count ? unwrap settings.brandUrl : "index.html")
    html.append("\">")
    appendEscaped(html, settings.brandName.count ? unwrap settings.brandName : "SWAG")
    html.append("</a>\n<div class=\"site-links\">\n")
    if let links = settings.navLinks where links.count
    {
        appendNavigation(html, links)
    }
    else
    {
        for link in DefaultLinks
        {
            appendNavigation(html, link)
        }
    }

    html.append("</div>\n</nav>\n</header>\n")
    if let banner = settings.banner where banner.count
    {
        html.append("<div class=\"site-banner\" role=\"note\">")
        appendEscaped(html, banner)
        html.append("</div>\n")
    }
}

// Appends the links written as `Label=Url` and separated by `;`. A label alone is its own address.
private func appendNavigation(html: *String, links: string)
{
    var start = 0_u64
    while start <= links.count
    {
        let next      = find(links, ";", start)
        let stop      = next == Swag.U64.Max ? links.count : next
        let entry     = trim(cut(links, start, stop))
        let separator = find(entry, "=")
        let label     = separator == Swag.U64.Max ? entry : trim(cut(entry, 0, separator))
        let address   = separator == Swag.U64.Max ? entry : trim(cut(entry, separator + 1))
        if label.count and address.count
        {
            html.append("<a href=\"")
            appendAttribute(html, address)
            html.append("\">")
            appendEscaped(html, label)
            html.append("</a>\n")
        }

        start = stop + 1
    }
}

private func appendFooter(html: *String, settings: *const Swag.Build.GenDoc, version: string)
{
    if not settings.hasSwagWatermark and settings.footer.count == 0
    {
        return
    }

    html.append("<footer class=\"site-footer\">\n")
    if let footer = settings.footer where footer.count
    {
        html.append("<div class=\"swag-footer-note\">")
        appendEscaped(html, footer)
        html.append("</div>\n")
    }

    if settings.hasSwagWatermark
    {
        html.append("<div class=\"swag-watermark\">Generated with <a href=\"https://github.com/swag-lang/swc\">swcs</a> ")
        html.append(version)
        html.append("</div>\n")
    }

    html.append("</footer>\n")
}

private func hasEnd(text, end: string)->bool => text.count >= end.count and hasAt(text, text.count - end.count, end)
