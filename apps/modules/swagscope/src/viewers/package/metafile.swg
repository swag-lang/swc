#global internal
#global namespace Viewers.Package

using Core, Pixel

// How the readers of documents name a WMF or an EMF picture. The bytes tell them apart.
const MetafileType = "image/x-metafile"

// The longest side of the pixels that a metafile gives to a place that takes no vector picture.
private const MetafileLongestSide  = 1280.0_f32
private const MetafileShortestSide = 640.0_f32

// The families that hold characters missing from the font of a text.
private const FallbackFamilies: [?] string = ["Segoe UI", "Segoe UI Symbol", "DejaVu Sans", "Noto Sans", "Noto Sans CJK SC", "Arial Unicode MS"]

// Whether the extension of a file is that of a metafile.
func isMetafileName(path: string)->bool
{
    let extension = Path.lowercaseExtension(path)
    return extension == ".wmf" or extension == ".emf"
}

// The faces that the text of a metafile takes: those of its family, or the embedded ones.
private func metafileFace(request: *const Metafile.FaceRequest)->maybe *const TypeFace
{
    let style = request.bold ? (request.italic ? FontFamilyStyle.BoldItalic : .Bold) : (request.italic ? FontFamilyStyle.Italic : .Regular)
    if request.character
    {
        for i in request.attempt until FallbackFamilies.count
        {
            let faces = MarkdownText.systemFaces([FallbackFamilies[i]])
            if let face = faces[0]
            {
                return face
            }
        }

        if request.attempt > FallbackFamilies.count
        {
            return null
        }

        return catch Gui.embeddedTypeFace(false, .Regular) { return null }
    }

    var names: [3] string = [request.family, "", ""]
    var fixed   = request.fixedPitch
    let lowered = String.from(request.family).toLower()
    switch lowered.toString()
    {
    case "arial", "helvetica", "helv", "system", "ms sans serif", "ms shell dlg", "ms shell dlg 2":
        names = [request.family, "Arial", "Liberation Sans"]
        fixed = false

    case "times new roman", "times", "tms rmn", "ms serif":
        names = [request.family, "Times New Roman", "Liberation Serif"]

    case "courier new", "courier", "terminal", "fixedsys":
        names = [request.family, "Courier New", "Liberation Mono"]
        fixed = true

    case "calibri", "calibri light":
        names = [request.family, "Calibri", "Carlito"]

    case "cambria":
        names = ["Cambria", "Caladea", ""]
    }

    let faces = MarkdownText.systemFaces(names)
    if let face = faces[cast(u64, style)]
    {
        return face
    }

    return catch Gui.embeddedTypeFace(fixed, style) { return null }
}

// The text that bytes of a Windows code page stand for.
private func metafileText(bytes: [..] const u8, page: u32)->String
{
    var result:  #returntype
    var decoder: Rtf.Decoder
    decoder.append(ref result, bytes, page)
    return result
}

// Converts a WMF or an EMF picture to a vector drawing, which is empty when the file is damaged before its first
// drawing or draws nothing.
func convertMetafile(bytes: [..] const u8)->Metafile.Conversion
{
    return catch Metafile.convert(bytes, {typeFace: ref metafileFace, decodeText: ref metafileText}) orelse {empty: true}
}

// Paints a converted metafile over a transparent ground. A small drawing gets more pixels than it states, because the
// page that shows it scales it.
func paintMetafile(picture: *const Metafile.Conversion)->Image
{
    if picture.empty
    {
        return {}
    }

    let drawing = catch Svg.Drawing.parse(picture.svg.toString()) { return {} }
    let longest = Math.max(picture.size.x, picture.size.y)
    let scale   = Math.clamp(longest * 3, MetafileShortestSide, MetafileLongestSide) / longest
    return drawing.rasterize(cast(s32, Math.clamp(Math.round(picture.size.x * scale), 2, MetafileLongestSide)),
                             cast(s32, Math.clamp(Math.round(picture.size.y * scale), 2, MetafileLongestSide)))
}
