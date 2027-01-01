#global internal
#global namespace Viewers.Pptx

using Core

// A deck keeps at most this much decoded slide content. A slide is read again from its package when
// it returns to the screen, so a long deck costs no more memory than a short one.
const MinDecodedSlidesBytes = 24 * 1024 * 1024_u64
func decodedSlidesByteLimit()->u64 => Hardware.memoryShare(MinDecodedSlidesBytes)

// The slides at the start of a deck that open decoded. A short deck never waits for a slide.
const OpeningSlides = 64_u64

// Every declared slide keeps its title and its place, even when its content is not decoded.
const DeclaredSlidesLimit = 65_536_u64

// Reads the slides of an Open XML package on demand. It never changes once the deck is open, so
// the reading view and the printer share it across threads.
struct SlidePackage
{
    fileName: String
    archive:  Archive.Zip
    paths:    Array!{String}     // The part of each visible slide, in presentation order.
    size:     Math.Point
}

// What the slides of one deck share. A cache serves one thread at a time.
struct SlideCache
{
    backgrounds: ThemeBackgroundCache
}

impl SlidePackage
{
    mtd const decode(index: u64, cache: *SlideCache)->SlidePage fail
    {
        let parts = Package.PartReader{.fileName, ref .archive, texts().err_Invalid, texts().err_TooLarge}
        return try SlidePage.load(ref parts, .paths[index], .size.x, ref cache.backgrounds, .size.y)
    }

    // Reads the title and the visibility of a slide without its pictures, charts, notes or layout.
    func outline(parts: *const Package.PartReader, path: string, pageWidth: f32)->SlidePage fail
    {
        let source = try parts.text(path)
        let theme  = SlideTheme.defaults()
        var images: Package.ImageCatalog
        var page   = try SlidePage.parse(source, ref theme, ref images, pageWidth)
        page.readTitle()
        return page.outline()
    }
}

impl Presentation
{
    // Whether a slide without content can be decoded.
    mtd const hasSlideSource()->bool => .package.hasValue() or .drawing.hasValue()

    // Decodes one slide from the revision that the deck was opened from.
    mtd const decodeSlide(index: u64, cache: *SlideCache)->SlidePage fail
    {
        if let package = .package.get()
        {
            try checkSlideRevision(package.fileName, package.archive.sourceVersion)
            return try package.decode(index, cache)
        }

        let drawing = unwrap .drawing.get()
        try checkSlideRevision(drawing.fileName, drawing.sourceVersion)
        return try drawing.decode(index)
    }
}

private func checkSlideRevision(fileName: string, version: File.Version) fail
{
    let current = try File.version(fileName)
    if not version.sameVersion(current)
    {
        fail Errors.InvalidFormatError{texts().err_Changed}
    }
}
