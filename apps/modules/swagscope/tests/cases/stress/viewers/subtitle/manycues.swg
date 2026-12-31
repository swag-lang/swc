#global #[Swag.StrictSafety]
#global private

using Core, Pixel, Gui, Viewers

// Search and reveal the last cue in a subtitle track much larger than the visible sheet.
#[Swag.TestTag("stress")]
#test
{
    let file = Testing.tempFilePath("scope-many-cues-", ".srt")
    defer discard catch File.delete(file)
    var source: String
    for index in 12_000
    {
        source += Format.toString("%\n00:00:00,000 --> 00:00:01,000\nCue % has a needle.\n\n", index + 1, index + 1)
    }

    expect File.writeAllText(file, source)

    var host: Testing.HeadlessHost
    host.setup(820, 520)
    var session = openTestViewer(Captions.viewerPlugin(), ref host.root, file, infoParent: ref host.root)
    Swag.require(session.view != null and session.collectMatches != null and session.revealMatch != null)
    let view = assume cast(*Captions.Panel, session.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    Swag.require(view.track!.cueCount() == 12_000)
    view.dockStyle = .Center
    host.root.applyLayout()
    Swag.require(view.sheet.rows.count == 12_000)

    var matches: Array!{Viewer.SearchMatch}
    collectViewerMatches(session.collectMatches, "needle", ref matches)
    Swag.require(matches.count == 12_000)
    Swag.require(session.revealMatch(matches[matches.count - 1], "needle"))
    Swag.require(view.currentCue == 11_999)
    var image = host.render(ref host.root)
    Swag.require(image.isValid())

    // Only the rows brought into view had their words measured.
    func settledRows(sheet: *Captions.CueSheet)->u64
    {
        var count: u64
        for ref row in sheet.rows where row.settled
        {
            count += 1
        }

        return count
    }

    Swag.require(view.sheet.rows[11_999].settled and settledRows(view.sheet) < 100)
    let last = ref view.sheet.rows[11_999]
    Swag.require(view.scroll.scrollSize.y == last.top + last.height + Captions.CueSheet.BottomRoom)

    // A narrow view wraps the words, and the rows judged from their characters take the same place
    // as rows that were measured.
    var judged = last.top
    for width in [420_f32, 300]
    {
        host.root.resize(width, 520)
        host.root.applyLayout()
        discard host.render(ref host.root)
        judged = last.top
        for index in 12_000
        {
            view.sheet.settle(index)
        }

        Swag.require(Math.abs(last.top - judged) <= judged * 0.02, Format.toString("% judged %", last.top, judged))
    }
}
