#global internal
#global namespace Viewers.Epub

using Core, Net

// One spoken passage tied to a fragment in a chapter.
struct MediaOverlayCue
{
    fragment:  String
    audioPath: String
    clipBegin: f64
    clipEnd:   f64
}

// The SMIL reading order associated with one EPUB chapter.
struct MediaOverlay
{
    cues:    Array!{MediaOverlayCue}
    failure: String
}

private const MediaOverlayCueLimit   = 65_536_u64
private const MediaOverlayDepthLimit = 64_u64

private func readClipClock(value: string)->f64
{
    let text = Latin1.trim(value)
    if not Utf8.contains(text, ":")
    {
        let units: [4] struct {suffix: string, seconds: f64} = [
            {"min", 60}, {"ms", 0.001}, {"h", 3600}, {"s", 1}]
        for unit in units where Utf8.endsWith(text, unit.suffix)
        {
            let number = text[until text.count - unit.suffix.count]
            let limit  = Swag.F64.Max / Math.max(unit.seconds, 1)
            let amount = Viewer.parseTimeAddress(number, 0, limit)
            return amount < 0 ? -1 : amount * unit.seconds
        }
    }

    return Viewer.parseTimeAddress(text, 0, Swag.F64.Max)
}

private struct MediaOverlayReader
{
    overlay:     MediaOverlay
    elements:    Array!{String}
    basePath:    string
    chapterPath: string
    textSource:  String
    audioSource: String
    clipBegin:   String
    clipEnd:     String
    parDepth:    u64
    depth:       u64
}

private impl MediaOverlayReader
{
    mtd addCue() fail
    {
        if not .textSource.count or not .audioSource.count
        {
            return
        }

        let text  = NavigationEntry.resolve(.basePath, .textSource.toString())
        let audio = NavigationEntry.resolve(.basePath, .audioSource.toString())
        if text.path != .chapterPath or not text.fragment.count or not audio.path.count
        {
            return
        }

        let begin = .clipBegin.count ? readClipClock(.clipBegin) : 0
        let end   = readClipClock(.clipEnd)
        if begin < 0 or end <= begin
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        if .overlay.cues.count >= MediaOverlayCueLimit
        {
            fail Errors.UnsupportedFormatError{texts().err_ContentsTooLarge}
        }

        .overlay.cues.add(MediaOverlayCue{text.fragment, audio.path, begin, end})
    }

    mtd start(token: *const Package.Token) fail
    {
        if .depth >= MediaOverlayDepthLimit
        {
            fail Errors.UnsupportedFormatError{texts().err_ContentsTooLarge}
        }

        .depth += 1
        .elements.add(token.name)
        if token.isElement("par") and not .parDepth
        {
            .parDepth = .depth
            .textSource.clear()
            .audioSource.clear()
            .clipBegin.clear()
            .clipEnd.clear()
        }
        else if .parDepth and .depth == .parDepth + 1 and token.isElement("text")
        {
            .textSource = token.attribute("src") orelse ""
        }
        else if .parDepth and .depth == .parDepth + 1 and token.isElement("audio")
        {
            .audioSource = token.attribute("src") orelse ""
            .clipBegin   = token.attribute("clipBegin") orelse ""
            .clipEnd     = token.attribute("clipEnd") orelse ""
        }
    }

    mtd end(token: *const Package.Token) fail
    {
        if not .depth or .elements.back() != token.name
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        if .depth == .parDepth and token.isElement("par")
        {
            try .addCue()
            .parDepth = 0
        }

        discard .elements.popBack()
        .depth -= 1
    }
}

impl MediaOverlay
{
    // Reads a bounded SMIL document, keeping only audio cues for `chapterPath`.
    func parse(source, basePath, chapterPath: string)->MediaOverlay fail
    {
        var reader = MediaOverlayReader{basePath: basePath, chapterPath: chapterPath}
        var scan   = Package.Scanner.create(source)
        var token: Package.Token
        while scan.next(ref token)
        {
            switch token.kind
            {
            case .Start:
                try reader.start(ref token)
                if token.empty
                {
                    try reader.end(ref token)
                }

            case .End:
                try reader.end(ref token)

            case .Text:
                continue
            }
        }

        if scan.damaged or reader.depth
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        return #move reader.overlay
    }
}
