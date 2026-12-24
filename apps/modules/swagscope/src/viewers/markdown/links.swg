#global internal
#global namespace Viewers.MarkdownText

using Core, Gui

impl ZoomButton
{
    // Follows a link of the document. A section scrolls into view, a file or a folder opens in
    // Scope, and any other address is left to the host.
    mtd followLink(url: string)
    {
        let target   = .view.localLinkFile(url)
        let fragment = linkSection(url)
        if Utf8.startsWith(url, "#") or (fragment.count and Path.equals(target, .fileName))
        {
            .followFragment(fragment)
            return
        }

        if target.isEmpty()
        {
            .view.sendCommand!{LinkOptions}(ViewerCommands.OpenLink, {url: url})
            return
        }

        if Directory.exists(target)
        {
            .view.sendCommand!{PathOptions}(ViewerCommands.Explore, {path: target})
        }
        else if File.exists(target)
        {
            sendDocumentLink(.view, target, fragment)
        }
        else
        {
            .reportMissing(texts().ui_LinkMissing, Path.fileName(target) orelse target)
        }
    }

    // Takes the history of a document returned to, and shows the section a followed link asked for.
    mtd arrive()
        where ends any Markdown.View.children
    {
        var arrival = takeLinkArrival(.fileName)
        .history = #move arrival.markdownHistory
        if not arrival.section.isEmpty()
        {
            .followFragment(arrival.section)
        }
    }

    private mtd followFragment(fragment: string)
    {
        if not fragment.count
        {
            .rememberPlace()
            discard .view.revealFileOffset(0, "")
            return
        }

        .linkFragment = fragment
        if .outline!.loaded
        {
            .resolveFragment()
        }
        else
        {
            .outline.startMarkdown()
        }
    }

    // Goes to the awaited section now that the headings are known.
    mtd resolveFragment()
        where ends .history.backVisits
        where ends any Markdown.View.children
    {
        if .linkFragment.isEmpty()
        {
            return
        }

        let fragment = #move .linkFragment
        .linkFragment.clear()
        let offset = Markdown.headingOffset(.outline!.headings.toSlice(), fragment)
        if offset == Swag.U64.Max
        {
            .reportMissing(texts().ui_SectionMissing, Format.toString("#%", fragment))
            return
        }

        // Nothing was read yet in a document opened at a section.
        if .view.readingOffset() != Swag.U64.Max
        {
            .rememberPlace()
        }

        discard .view.revealHeading(offset)
    }

    private mtd reportMissing(message, detail: string)
    {
        if not .linkNotice
        {
            .linkNotice = Toast.create(.view, "scope.markdown.linkNotice")
        }

        .linkNotice.show(message, detail, .Failure)
    }
}
