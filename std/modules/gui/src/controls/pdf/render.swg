#global public
#global namespace Pdf

using Core, Pixel

// Controls page rasterization.
struct RenderOptions
{
    public
    {
        scale:            f32    = 1              // Output pixels per PDF point.
        background:       Color  = Color.fromArgb(Argb.White)     // Ground painted before page content.
        maxDimension:     s32    = 16_384         // Largest accepted output width or height in pixels.
        maxPixels:        u64    = 67_108_864     // Largest accepted output pixel count.
        fallbackFontFile: string = ""             // Optional TrueType font used when a PDF font cannot be decoded or safely addressed.

        // Page region to rasterize, in PDF points from the page's top-left corner. An empty
        // rectangle renders the complete page. A viewer zooming into one part of a page renders
        // that part alone, so the cost of a deep zoom is the visible region, never the page.
        sourceRect: Math.Rectangle

        // [[Gui.Pdf.Reader.renderPage]] may decode suitable JPEG 2000 images at the smallest
        // native level that supplies the requested raster scale. The result can differ from
        // sampling the full-resolution image. [[Gui.Pdf.Page.render]] uses its owned pixels.
        reduceJpeg2000Images = false
    }
}

using Core.Math

// Faces a page falls back to, grouped by the shape of the font the document asked for.
//
// A substitute that ignores the requested shape is what makes a rendered page read as the
// wrong document: a serif paper set in a sans face changes every line of it. Each row is
// tried in order, so a machine missing the first name still gets the closest match it has.
// A machine offering none of them, like every test run, draws with the faces compiled into
// this module, so a page never fails for want of an installed font.
private const SubstituteSerif: [4] string = ["Times New Roman", "DejaVu Serif", "Liberation Serif", "Georgia"]
private const SubstituteSans:  [4] string = ["Arial", "Segoe UI", "DejaVu Sans", "Liberation Sans"]
private const SubstituteMono:  [4] string = ["Courier New", "Consolas", "DejaVu Sans Mono", "Liberation Mono"]

// Faces that may hold the characters of the Symbol and ZapfDingbats standard fonts.
private const SubstituteSymbols: [6] string = ["Segoe UI Symbol", "DejaVu Sans", "Noto Sans Symbols2", "Noto Sans Symbols", "OpenSymbol", "Arial Unicode MS"]

// Returns the face standing in for a font whose program cannot be drawn.
internal func substituteTypeface(fallbackFontFile: string, resource: maybe *const FontResource)->*const TypeFace fail
    where result from nothing
{
    // A symbol font needs a face with its characters: the caller's fallback when it has
    // them, else an installed symbol face. Without either, the ordinary choice draws the
    // missing-glyph box rather than another character.
    if resource and resource.hasStandard and resource.standard.isSymbolic()
    {
        let probe = resource.standard == .Symbol ? '\u2200' : '\u2714'
        if fallbackFontFile.count
        {
            let face = try TypeFace.load(fallbackFontFile)
            if face.hasRune(probe)
            {
                return face
            }
        }

        for candidate in SubstituteSymbols
        {
            let installed = FontFamily.findSystemFont(candidate)
            if let face = catch FontFamily.createTypeFace(installed, FontFamilyStyleValues[0]) orelse null
            {
                if face.hasRune(probe)
                {
                    return face
                }
            }
        }
    }

    if fallbackFontFile.count
    {
        return try TypeFace.load(fallbackFontFile)
    }

    var serif      = false
    var fixedPitch = false
    var style      = 0_u64
    if resource
    {
        serif      = resource.serif
        fixedPitch = resource.fixedPitch
        if resource.bold
        {
            style |= 1
        }

        if resource.italic
        {
            style |= 2
        }
    }

    var family = SubstituteSans
    if fixedPitch
    {
        family = SubstituteMono
    }
    else if serif
    {
        family = SubstituteSerif
    }

    // Resolve owned installed-family descriptors: font files may live in nested directories
    // or collections, and a missing style can be synthesized by the shared font loader.
    for candidate in family
    {
        let installed = FontFamily.findSystemFont(candidate)
        if let face = catch FontFamily.createTypeFace(installed, FontFamilyStyleValues[style]) orelse null
        {
            return face
        }
    }

    for candidate in SubstituteSans
    {
        let installed = FontFamily.findSystemFont(candidate)
        if let face = catch FontFamily.createTypeFace(installed, FontFamilyStyleValues[style]) orelse null
        {
            return face
        }
    }

    return try embeddedTypeFace(fixedPitch, FontFamilyStyleValues[style])
}

// How far a substituted run may be condensed or expanded to fit the widths the document
// declared. Beyond this the substitute is so far from the requested face that distorting it
// further would read worse than letting it overflow.
private const MinSubstituteCondense = 0.5_f32
private const MaxSubstituteCondense = 2.0_f32

// Glyph quad bounds in the local coordinates used for a text draw.
internal struct TextPaintBounds
{
    rect:            Math.Rectangle
    snapOrigin:      Math.Point
    horizontalScale: f32 = 1
    known:           bool
}

internal enum TextBoundsMode
{
    Uncached     // One raster pass has no later draw to reuse the geometry.
    Record       // Keep the vector frame's normal submission order while learning its glyph bounds.
    Measure      // Reject offscreen runs before recording the first tile at a new scale.
}

impl TextPaintBounds
{
    mtd const placement(base: Transform2)->Transform2
    {
        var transform = Transform2.createScale(.horizontalScale, 1, 0, 0)
        transform.multiply(base)
        return transform
    }

    private mtd set(rect: Math.Rectangle, transform: Transform2, horizontalScale: f32)
    {
        .rect            = rect
        .snapOrigin      = {transform.tx, transform.ty}
        .horizontalScale = horizontalScale
        .known           = Math.isFinite(rect.x) and
                           Math.isFinite(rect.y) and
                           Math.isFinite(rect.width) and
                           Math.isFinite(rect.height)
    }

    private mtd record(commands: [..] const Command, transform: Transform2, horizontalScale: f32)
    {
        // The text painter already bounds its triangle batches as it emits the glyph quads.
        var low  = Math.Vector2.Max
        var high = Math.Vector2.Min
        for ref command in commands where command.op is .DrawTriangles
        {
            low  = Math.Vector2.min(low, command.drawTriangles.bbMin)
            high = Math.Vector2.max(high, command.drawTriangles.bbMax)
        }

        let rect = low.x <= high.x ? Math.Rectangle{low.x, low.y, high.x - low.x, high.y - low.y} : Math.Rectangle{}
        .set(rect, transform, horizontalScale)
    }
}

// Resolves embedded and substitute faces once per page and keeps the text geometry used
// to reject offscreen runs in subsequent paints of the same view scale.
#[Swag.Opaque]
internal struct RenderFontCache
{
    embedded:              Array!{maybe *const TypeFace}     // Per page font index, once resolution was attempted.
    embeddedResolved:      Array!{bool}
    simpleGlyphs:          Array!{Array!{u32}}         // Per-font glyph indices for single-byte codes.
    substitute:            Array!{maybe *const TypeFace}     // Page fonts, followed by the standard faces for authored text.
    substituteResolved:    Array!{bool}
    rasterizeAtDeviceSize: bool
    scanText:              bool
    glyphOutlines:         HashTable!{u64, LinePathList}
    substituteAdvances:    HashTable!{u64, f32}
    outlineOrder:          Array!{u64}
    textBounds:            Array!{TextPaintBounds}
    textBoundsScale:       f32
    textBoundsDensity:     f32
}

internal impl RenderFontCache
{
    mtd prepare(count: u64)
    {
        .embedded.resize(count)
        .embeddedResolved.resize(count)
        .simpleGlyphs.resize(count)
        .substitute.resize(count + StandardFont.count)
        .substituteResolved.resize(count + StandardFont.count)
    }

    // Forgets every resolution, then sizes the cache for a page's font table.
    //
    // The typefaces themselves live in the process-wide table and are not owned here, so
    // dropping the views is enough when the displayed page changes.
    mtd reset(count: u64)
        where ends .glyphOutlines
        where ends .simpleGlyphs
    {
        .glyphOutlines.clear()
        .substituteAdvances.clear()
        .embedded.clear()
        .embeddedResolved.clear()
        .simpleGlyphs.clear()
        .substitute.clear()
        .substituteResolved.clear()
        .textBounds.clear()
        .prepare(count)
    }

    // Returns the face built from an embedded font program, or nothing when it cannot be read.
    mtd embeddedFace(index: u32, resource: *const FontResource)->maybe *const TypeFace
    {
        if index >= .embedded.count
        {
            return null
        }

        if not .embeddedResolved[index]
        {
            .embeddedResolved[index] = true
            if resource.programBytes().count
            {
                catch { .embedded[index] = try TypeFace.create(resource.programKey(), resource.programBytes()) }
            }
        }

        return .embedded[index]
    }

    // The mapping depends on the PDF font resource and the face, so it survives a change of
    // zoom or rasterization mode. Composite fonts keep their existing direct CID mapping.
    mtd embeddedGlyph(index: u32, resource: *const FontResource, font: *Font, code: u32)->struct {index: u32, found: bool}
        where ends any TrueType.Face
    {
        const ByteCodeCount = 256
        if resource.codeBytes != 1 or code >= ByteCodeCount
        {
            return resource.glyphFor(font, code)
        }

        let glyphs = ref .simpleGlyphs[index]
        if glyphs.isEmpty()
        {
            glyphs.resize(ByteCodeCount)
        }

        // A simple font never resolves a code to glyph zero. Use zero for an untouched
        // slot and keep missing glyphs cached as well as successful lookups.
        const MissingGlyph = Swag.U32.Max
        var glyph = glyphs[code]
        if glyph == 0
        {
            let mapped = resource.glyphFor(font, code)
            glyph        = mapped.found ? mapped.index : MissingGlyph
            glyphs[code] = glyph
        }

        return glyph == MissingGlyph ? {index: 0, found: false} : {index: glyph, found: true}
    }

    // Returns the face standing in for a font whose program cannot be drawn.
    mtd substituteFace(fallbackFontFile: string, index: u32, resource: *const FontResource)->*const TypeFace fail
    {
        if not .substituteResolved[index]
        {
            .substitute[index]         = try substituteTypeface(fallbackFontFile, resource)
            .substituteResolved[index] = true
        }

        return unwrap .substitute[index]
    }
}

// One PDF character code and the glyphs a substitute face spells it with.
private struct SubstitutedGroup
{
    first:    u64     // Index of the code's first glyph in the run.
    count:    u64     // Glyphs the code expanded into.
    declared: f32     // Advance the document gave the code.
    natural:  f32     // Advance the substitute's own glyphs would take.
}

// Reuses the glyph and fitting buffers across a replay. A measured run keeps its shape
// here until it is drawn or the next item takes its place.
private struct TextRunScratch
{
    shaped:    ShapedRun
    groups:    Array!{SubstitutedGroup}
    #[Swag.View]
    font:      maybe *Font
    transform: Transform2
    color:     Color
}

private struct TextPlacement
{
    transform:     Transform2
    deviceScale:   f32
    #[Swag.View]
    late run:      *TextRunScratch
    #[Swag.View]
    measureBounds: maybe *TextPaintBounds
    #[Swag.View]
    recorded:      maybe *TextPaintBounds
}

// Returns the local vertical offset that puts a run on the baseline the page declares.
//
// A decoded text item places its origin one em above the baseline, because that is where a
// run drawn from its top-left corner has to start. How far below the top the baseline
// actually falls is a property of the face, not of the size, so a run drawn at zero would
// sit wherever the chosen face happens to put its ascender — and two runs of one line drawn
// with different faces would not share a baseline at all.
private func baselineOffset(item: *const Item, font: *Font)->f32 => item.fontSize - font.ascent

private func drawTextRun(painter: *Painter, item: *const Item, font: *Font, color: Color, placement: TextPlacement, horizontalScale = 1.0_f32)
{
    let top = baselineOffset(item, font)
    let run = placement.run
    if let bounds = placement.measureBounds
    {
        let transform = placement.transform
        let rect      = painter.measureShapedPaintBounds(0, top, ref run.shaped, font, transform)
        bounds.set(rect, transform, horizontalScale)
        run.font      = font
        run.transform = transform
        run.color     = color
        return
    }

    let first = painter.commandBuffer.count
    painter.drawShapedRun(0, top, ref run.shaped, font, Brush.createSolid(color))
    if let recorded = placement.recorded
    {
        recorded.record(painter.commandBuffer.toSlice()[first until painter.commandBuffer.count], placement.transform, horizontalScale)
    }
}

// Draws a run through the embedded font program, addressed the way the document keys it.
//
// The PDF advances stay authoritative rather than the font's own: they are what the writer
// laid the line out with, so honouring them is what makes a justified paragraph meet its
// right margin and a run split across `TJ` entries join without a seam.
//
// Returns false when any code fails to reach a glyph, which leaves the whole run to the
// substitute face rather than drawing a line with holes in it.
private func drawEmbeddedRun!{Vertical: bool}(painter: *Painter, fonts: *RenderFontCache, item: *const Item, resource: *const FontResource, font: *Font, placement: TextPlacement)->bool
{
    if item.textCodes.isEmpty() or item.textCodes.count != item.textAdvances.count
    {
        return false
    }

    let info   = Painter.computeTextDrawInfo(font, 1, placement.deviceScale)
    let shaped = ref placement.run.shaped
    shaped.glyphs.clear()
    shaped.font = info.drawFont
    shaped.glyphs.reserve(item.textCodes.count)
    for code, index in item.textCodes
    {
        let mapped = fonts.embeddedGlyph(item.fontIndex, resource, info.drawFont, code)
        if not mapped.found
        {
            return false
        }

        var glyph: ShapedGlyph
        glyph.desc       = info.drawFont.getGlyphDescByIndex(mapped.index)
        glyph.glyphIndex = mapped.index
        glyph.cluster    = index
        #static if Vertical
        {
            let offset = item.verticalOffsets.toSlice()[index]
            glyph.offsetX = offset.x / info.scale
            glyph.offsetY = offset.y / info.scale

            // Painter applies the offset to a running pen. Return it to the column origin.
            glyph.advanceX = -glyph.offsetX
        }
        else
        {
            glyph.advanceX = item.textAdvances[index] / info.scale
        }

        shaped.glyphs.add(glyph)
    }

    let color = item.hasFill or item.textStrokeFallback ? item.fillColor : item.strokeColor
    drawTextRun(painter, item, font, color, placement)
    return true
}

private const OutlineReferenceSize = 64

private func cacheGlyphOutline(fonts: *RenderFontCache, key: u64, face: *const TypeFace, glyph: u32)->bool
{
    const MaxOutlines = 4096
    if fonts.glyphOutlines.tryFind(key)
    {
        return true
    }

    if fonts.glyphOutlines.count >= MaxOutlines
    {
        return false
    }

    var result:  struct {outline: LinePathList, advance: f32}
    var outcome: Swag.Error
    catch { result = try face.buildGlyphOutline(glyph, OutlineReferenceSize) } into outcome
    if not outcome.isEmpty()
    {
        return false
    }

    discard fonts.glyphOutlines.add(key, #move result.outline)
    return true
}

private func referenceSubstituteAdvance(fonts: *RenderFontCache, font: *Font, fontIndex, glyphIndex: u32)->f32
{
    let key = (cast(u64, fontIndex) << 32) | glyphIndex
    if let hit = fonts.substituteAdvances.tryFind(key)
    {
        return hit.value
    }

    var advance: f32
    var outcome: Swag.Error
    catch { advance = try font.referenceGlyphAdvance(glyphIndex) } into outcome
    if not outcome.isEmpty()
    {
        return font.getGlyphDescByIndex(glyphIndex).advanceX
    }

    if fonts.substituteAdvances.count < 4096
    {
        fonts.substituteAdvances.add(key, advance)
    }

    return advance
}

// Keep the substitute's fitted advance and baseline while scan converting its glyphs.
private func paintTextOutline(painter: *Painter, item: *const Item, outline: *LinePathList, devicePerPoint, outlineScale: f32)
{
    if item.hasFill or item.textStrokeFallback
    {
        painter.fillPath(outline, item.fillColor, .NonZero)
    }

    if item.hasStroke and not item.textStrokeFallback
    {
        // The contour is in 1000-unit font space. Undo that local font scaling for
        // the pen so PDF's line width remains in text/user space.
        let pen = pathPen(item, devicePerPoint * outlineScale, outlineScale)
        painter.drawPath(outline, pen, .Separate)
    }
}

private func drawSubstituteOutlines(painter: *Painter, fonts: *RenderFontCache, item: *const Item, face: *const TypeFace, font: *Font, index: u32, shaped: *const ShapedRun, info: TextDrawInfo, transform: Transform2, devicePerPoint: f32)->bool
{
    let prefix = 0x8000_0000_0000_0000_u64 | (cast(u64, index) << 32)
    for glyph in shaped.glyphs
    {
        if not cacheGlyphOutline(fonts, prefix | glyph.glyphIndex, face, glyph.glyphIndex)
        {
            return false
        }
    }

    let scale         = cast(f32, font.size) / OutlineReferenceSize
    let previousScale = painter.flattenScale()
    painter.setFlattenScale(Math.max(painter.textTransformScale() * scale, 1.0_f32 / 64))
    defer painter.setFlattenScale(previousScale)
    var position: f32
    for glyph in shaped.glyphs
    {
        let step = Painter.advanceTextX(position, glyph.offsetX, glyph.advanceX, info)
        position = step.rightX
        let outline = ref fonts.glyphOutlines.tryFind(prefix | glyph.glyphIndex)!.value
        if not outline.count()
        {
            continue
        }

        var placed = Transform2{scale, 0, 0, scale, step.glyphX, item.fontSize}
        placed.multiply(transform)
        painter.setTransform(placed)
        paintTextOutline(painter, item, outline, devicePerPoint, scale)
    }

    return true
}

// Keeps the vertical positions while the substitute supplies upright glyphs.
private func drawVerticalSubstitute(painter: *Painter, item: *const Item, resource: *const FontResource, font: *Font, placement: TextPlacement)
{
    let info   = Painter.computeTextDrawInfo(font, 1, placement.deviceScale)
    let shaped = ref placement.run.shaped
    shaped.glyphs.clear()
    shaped.font = info.drawFont
    shaped.glyphs.reserve(item.textCodes.count)
    for code, index in item.textCodes
    {
        let offset = item.verticalOffsets.toSlice()[index]
        let text   = resource.codeText(code)
        var x      = offset.x / info.scale
        Utf8.visitRunes(text.toString())
        {
            let glyphIndex = info.drawFont.glyphIndex(c)
            let glyph      = ShapedGlyph{glyphIndex: glyphIndex, cluster: index,
                                         desc: info.drawFont.getGlyphDescByIndex(glyphIndex),
                                         offsetX: x, offsetY: offset.y / info.scale, advanceX: -x}
            shaped.glyphs.add(glyph)
            x += glyph.desc.advanceX
        }
    }

    let color = item.hasFill or item.textStrokeFallback ? item.fillColor : item.strokeColor
    drawTextRun(painter, item, font, color, placement)
}

// Draws a run with a substitute face, keeping every character on the position the document
// gave it.
//
// The substitute has metrics of its own, and letting them drive the run is what collapses
// the spaces between words and walks the line off its margin. Each code is drawn inside the
// advance the PDF declared for it instead: one character usually, several when the code
// stands for a ligature the substitute spells out, and their widths are scaled to fill
// exactly that advance.
private func drawSubstitutedRun(painter: *Painter, fonts: *RenderFontCache, item: *const Item, placement: TextPlacement, resource: *const FontResource, face: *const TypeFace, font: *Font, fontSlot: u32, preferOutline: bool, devicePerPoint: f32)
{
    let info = Painter.computeTextDrawInfo(font, 1, placement.deviceScale)

    // Pixel snapping only stabilizes filled glyphs. Text that carries a PDF stroke needs its
    // scalable contour even when the ordinary fill path would snap to the pixel grid.
    let useOutlines = preferOutline and
                      (item.hasStroke or not info.snapPixels) and
                      not font.forceBold and
                      not font.forceItalic

    // Authored or edited runs have no encoded codes yet. Their standard PDF metrics must
    // already govern the preview, just as they will after encoding and decoding the page.
    let standardRun = item.textCodes.isEmpty() or item.textCodes.count != item.textAdvances.count
    var characters: Array!{rune}
    if standardRun
    {
        characters = item.text.toRuneArray()
    }

    let count = standardRun ? characters.count : item.textCodes.count

    // What each code contributed, so the run can be fitted once its full width is known.
    let groups = ref placement.run.groups
    let shaped = ref placement.run.shaped
    groups.clear()
    shaped.glyphs.clear()
    shaped.font = info.drawFont
    shaped.glyphs.reserve(count)
    groups.reserve(count)

    var declaredTotal = 0.0_f32
    var naturalTotal  = 0.0_f32
    for index in count
    {
        var text:     String
        var declared: f32
        if standardRun
        {
            text.append(characters[index])
            declared = item.standardFont.glyphWidth(characters[index]) * item.fontSize
        }
        else
        {
            text     = resource.codeText(item.textCodes[index])
            declared = item.textAdvances[index]
        }

        var group: SubstitutedGroup
        group.first    = shaped.glyphs.count
        group.declared = declared / info.scale

        Utf8.visitRunes(text.toString())
        {
            let glyphIndex = info.drawFont.glyphIndex(c)
            var glyph: ShapedGlyph
            glyph.glyphIndex = glyphIndex
            glyph.cluster    = index
            if useOutlines
            {
                glyph.advanceX = referenceSubstituteAdvance(fonts, info.drawFont, fontSlot, glyphIndex)
            }
            else
            {
                glyph.desc     = info.drawFont.getGlyphDescByIndex(glyphIndex)
                glyph.advanceX = glyph.desc.advanceX
            }

            group.natural += glyph.advanceX
            shaped.glyphs.add(glyph)
        }

        if shaped.glyphs.count == group.first
        {
            // A code with no character at all still separates what surrounds it.
            var blank: ShapedGlyph
            if not useOutlines
            {
                blank.desc = info.drawFont.getGlyphDescByIndex(0)
            }

            blank.cluster  = index
            blank.advanceX = group.declared
            shaped.glyphs.add(blank)
        }

        group.count   = shaped.glyphs.count - group.first
        declaredTotal += group.declared
        naturalTotal  += group.natural
        groups.add(group)
    }

    // A substitute is only ever approximately the face the document asked for, and its
    // letters are usually the wider ones. Placing each code at the position the PDF gave it
    // is not enough on its own: a letter wider than the space reserved for it runs into the
    // next one, which is what turns a diagram label into a smudge. Condensing the whole run
    // by the ratio of the two widths makes the glyphs fit the room the writer left them,
    // and leaves a well-matched substitute untouched.
    var condense = 1.0_f32
    if naturalTotal > 0 and declaredTotal > 0
    {
        condense = Math.clamp(declaredTotal / naturalTotal, MinSubstituteCondense, MaxSubstituteCondense)
    }

    for group in deref groups
    {
        // Spread the declared advance over the characters the code expanded into, in
        // proportion to their own widths so a ligature still reads as one shape.
        let target = group.declared / condense
        if group.natural > 0
        {
            let ratio = target / group.natural
            for i in group.first until group.first + group.count
            {
                shaped.glyphs[i].advanceX *= ratio
            }
        }
        else if group.count
        {
            shaped.glyphs[group.first].advanceX = target
        }
    }

    let base      = placement.transform
    var transform = Transform2.createScale(condense, 1, 0, 0)
    transform.multiply(base)
    if not placement.measureBounds
    {
        painter.setTransform(transform)
    }

    if useOutlines
    {
        let fitted = Painter.computeTextDrawInfo(font, 1, painter.textTransformScale())
        if fitted.drawFont == info.drawFont and drawSubstituteOutlines(painter, fonts, item, face, font, fontSlot, shaped, fitted, transform, devicePerPoint)
        {
            painter.setTransform(base)
            return
        }

        for ref glyph in shaped.glyphs
        {
            glyph.desc = info.drawFont.getGlyphDescByIndex(glyph.glyphIndex)
        }
    }

    if item.hasFill or item.hasStroke
    {
        let color  = item.hasFill or item.textStrokeFallback ? item.fillColor : item.strokeColor
        var fitted = placement
        fitted.transform = transform
        drawTextRun(painter, item, font, color, fitted, condense)
    }

    if not placement.measureBounds
    {
        painter.setTransform(base)
    }
}

// Scan converted outlines preserve the PDF baseline, code mapping, and per-glyph advances.
private func drawEmbeddedOutlines(painter: *Painter, fonts: *RenderFontCache, item: *const Item, resource: *const FontResource, face: *const TypeFace, font: *Font, base: Transform2, devicePerPoint: f32)->bool
{
    let prefix = cast(u64, item.fontIndex) << 32
    fonts.outlineOrder.clear()
    fonts.outlineOrder.reserve(item.textCodes.count)
    for code in item.textCodes
    {
        let mapped = fonts.embeddedGlyph(item.fontIndex, resource, font, code)
        if not mapped.found
        {
            return false
        }

        let key = prefix | mapped.index
        if not cacheGlyphOutline(fonts, key, face, mapped.index)
        {
            return false
        }

        fonts.outlineOrder.add(key)
    }

    let scale         = cast(f32, font.size) / OutlineReferenceSize
    let previousScale = painter.flattenScale()
    painter.setFlattenScale(Math.max(painter.textTransformScale() * scale, 1.0_f32 / 64))
    defer
    {
        painter.setFlattenScale(previousScale)
        painter.setTransform(base)
    }

    var position: f32
    for key, index in fonts.outlineOrder
    {
        let outline   = ref fonts.glyphOutlines.tryFind(key)!.value
        var transform = Transform2{scale, 0, 0, scale, position, item.fontSize}
        transform.multiply(base)
        painter.setTransform(transform)
        paintTextOutline(painter, item, outline, devicePerPoint, scale)
        position += item.textAdvances[index]
    }

    return true
}

// Draws one text item, preferring the embedded program and falling back to a matching face.
private func drawTextItem(painter: *Painter, fonts: *RenderFontCache, cache: *FontCache, page: *const Page, item: *const Item, base: Transform2, devicePerPoint: f32, fallbackFontFile: string, run: *TextRunScratch, measureBounds: maybe *TextPaintBounds = null, recorded: maybe *TextPaintBounds = null) fail
{
    let fontSize  = cast(u32, Math.clamp(Math.round(item.fontSize), 1, Swag.U16.Max))
    let axes      = base.axisScale()
    let placement = TextPlacement{base, Math.max(axes.x, axes.y) * painter.contentScale(), run, measureBounds, recorded}

    // A bitmap export has one destination size. Rasterize ordinary horizontal glyphs at
    // that size, then composite their cached coverage directly. Keep the scalable font for
    // skewed, rotated or very large draws, where a bitmap loses quality or costs too much.
    let effectiveSize = cast(f32, fontSize) * placement.deviceScale
    let upright       = base.m12 == 0 and base.m21 == 0 and base.m11 > 0 and base.m22 > 0
    let bitmap        = fonts.rasterizeAtDeviceSize and
                        upright and
                        fontSize <= 256 and
                        effectiveSize <= 256
    let mode     = bitmap ? FontRenderMode.Bitmap : FontRenderMode.Auto
    var resource = item.fontIndex < page.fonts.count ? ref page.fonts[item.fontIndex] : null
    var index    = item.fontIndex
    var standard: FontResource
    if not resource or item.textCodes.isEmpty() or item.textCodes.count != item.textAdvances.count
    {
        let face = cast(u32, item.standardFont)
        standard.standard   = item.standardFont
        if item.standardFont.isSymbolic()
        {
            standard.hasStandard = true
        }
        else
        {
            standard.serif      = face / 4 == 1
            standard.fixedPitch = face / 4 == 2
            standard.bold       = (face & 1) != 0
            standard.italic     = (face & 2) != 0
        }
        resource            = ref standard
        index               = cast(u32, page.fonts.count) + face
    }

    // Large or transformed glyphs can draw their contours directly on the CPU.
    let vertical             = item.verticalOffsets.hasValues()
    let preserveTextFallback = item.hasStroke and item.textStrokeFallback
    let preferOutline        = not measureBounds and
                               not preserveTextFallback and
                               (item.hasStroke or
                                (fonts.scanText and
                                 not vertical and
                                 item.blend == .Alpha and
                                 not item.hasMask and
                                 (upright ? effectiveSize > 256 : effectiveSize >= 12 and effectiveSize <= 512)))

    if resource.programBytes().count
    {
        let embedded = fonts.embeddedFace(item.fontIndex, resource)
        if embedded
        {
            let font = cache.createFont(embedded, fontSize, mode)
            if preferOutline and
               not font.forceBold and
               not font.forceItalic and
               drawEmbeddedOutlines(painter, fonts, item, resource, embedded, font, base, devicePerPoint)
            {
                return
            }

            let drawn = vertical ? drawEmbeddedRun!{true}(painter, fonts, item, resource, font, placement) :
                        drawEmbeddedRun!{false}(painter, fonts, item, resource, font, placement)
            if drawn
            {
                return
            }
        }
    }

    let substitute = try fonts.substituteFace(fallbackFontFile, index, resource)
    let font       = cache.createFont(substitute, fontSize, mode)
    if vertical
    {
        drawVerticalSubstitute(painter, item, resource, font, placement)
        return
    }

    drawSubstitutedRun(painter, fonts, item, placement, resource, substitute, font, index, preferOutline, devicePerPoint)
}

private func pathPen(item: *const Item, scale: f32, widthScale = 1.0_f32)->Pen
{
    let strokeWidth         = item.strokeWidth ? item.strokeWidth / widthScale : 1 / scale
    var result: #returntype = Pen.createSolid(item.strokeColor, strokeWidth)
    switch item.strokeStyle.cap
    {
    case .Butt:
        result.begCapStyle     = .None
        result.endCapStyle     = .None
        result.dashBegCapStyle = .None
        result.dashEndCapStyle = .None

    case .Round:
        result.begCapStyle     = .Round
        result.endCapStyle     = .Round
        result.dashBegCapStyle = .Round
        result.dashEndCapStyle = .Round

    case .Square:
        result.begCapStyle     = .Square
        result.endCapStyle     = .Square
        result.dashBegCapStyle = .Square
        result.dashEndCapStyle = .Square
    }

    switch item.strokeStyle.join
    {
    case .Miter: result.joinStyle = .MiterBevel
    case .Round: result.joinStyle = .Round
    case .Bevel: result.joinStyle = .Bevel
    }

    result.joinMiterLimit = item.strokeStyle.miterLimit
    result.dashOffset     = item.strokeStyle.dashPhase / widthScale
    if item.strokeStyle.dashPattern.count
    {
        result.dashStyle        = .Pattern
        result.dashFitPerimeter = false
        result.pattern.reserve(item.strokeStyle.dashPattern.count)
        for length in item.strokeStyle.dashPattern
        {
            // The painter multiplies these stroke-width ratios by pen.size. That keeps
            // PDF dash lengths proportional to the transformed pen width in font space.
            result.pattern.add(length / strokeWidth)
        }
    }

    return result
}

// Returns how many page points the longer side of an image's unit square spans.
internal func unitSquareScale(transform: Transform2)->f32
{
    let scale = transform.axisScale()
    return Math.max(scale.x, scale.y)
}

// Writes one clip shape into the painter's clipping region, in page coordinates.
//
// The region carries coverage, so the shape is filled the way any shape is: its antialiased
// edge becomes the edge of every mark cut by it.
private func writeClipRegion(painter: *Painter, page: *Page, index: u32, pageToSurface: Transform2, scanClips: bool, paths: *Array!{ClippingPath})
{
    if painter.transform() != pageToSurface
    {
        painter.setTransform(pageToSurface)
    }

    let leaf = unwrap page.clipPaths[index]
    if scanClips and leaf.parent != InvalidClipPath
    {
        paths.clear()
        var next = index
        while next != InvalidClipPath
        {
            let clip = unwrap page.clipPaths[next]
            paths.add(ClippingPath{ref clip.path, clip.evenOdd ? PathFillRule.EvenOdd : PathFillRule.NonZero})
            next = clip.parent
        }

        if painter.trySetClippingPathIntersection(paths.toSlice())
        {
            return
        }
    }

    let clip = page.resolveClipPath(index)
    painter.startClippingRegion(.Set)
    painter.fillPath(clip.path, Color.fromArgb(Argb.White), clip.rule)
    painter.endClippingRegion()
}

// Returns the placement of an axis-aligned image widened to the device pixels it touches.
//
// The span runs from the pixel holding the first edge to the one after the pixel holding the last,
// so an edge that falls on a pixel boundary still covers the pixel beyond it. A turned image keeps
// its placement.
private func snapToDevicePixels(placement: Transform2, scale: f32)->Transform2
{
    if placement.m12 != 0 or placement.m21 != 0 or not placement.m11 or not placement.m22 or not scale
    {
        return placement
    }

    let x0     = Math.min(placement.tx, placement.tx + placement.m11) * scale
    let x1     = Math.max(placement.tx, placement.tx + placement.m11) * scale
    let y0     = Math.min(placement.ty, placement.ty + placement.m22) * scale
    let y1     = Math.max(placement.ty, placement.ty + placement.m22) * scale
    let left   = Math.floor(x0)
    let top    = Math.floor(y0)
    let width  = Math.floor(x1) + 1 - left
    let height = Math.floor(y1) + 1 - top
    if not Math.isFinite(width) or not Math.isFinite(height)
    {
        return placement
    }

    var result = placement
    result.m11 = placement.m11 < 0 ? -width / scale : width / scale
    result.m22 = placement.m22 < 0 ? -height / scale : height / scale
    result.tx  = (placement.m11 < 0 ? left + width : left) / scale
    result.ty  = (placement.m22 < 0 ? top + height : top) / scale
    return result
}

// Paints a small, enlarged, axis-aligned image texel by texel as device-pixel rectangles.
//
// The reference rasterizer replicates each source pixel over `floor(n * size / count)` onward, so
// the extra pixel of an uneven ratio lands on the last texels. Sampling a texture cannot place it
// there, which is why a small image is painted as the rectangles themselves. Returns false when
// the image is turned, mirrored or too large for that, and leaves the painter's transform changed.
private func drawReplicatedImage(painter: *Painter, item: *const Item, snapped: Transform2, scale: f32)->bool
{
    const MaxTexels = 65_536_u64
    let image = unwrap item.imageValue()
    if snapped.m12 != 0 or
       snapped.m21 != 0 or
       snapped.m11 <= 0 or
       snapped.m22 <= 0 or
       cast(u64, image.width) * cast(u64, image.height) > MaxTexels
    {
        return false
    }

    let width  = Math.round(snapped.m11 * scale)
    let height = Math.round(snapped.m22 * scale)
    let tint   = item.fillColor
    painter.setTransform(Transform2.Identity)
    for y in image.height
    {
        let top    = Math.floor(cast(f32, y) * height / cast(f32, image.height))
        let bottom = Math.floor(cast(f32, y + 1) * height / cast(f32, image.height))
        for x in image.width
        {
            let left  = Math.floor(cast(f32, x) * width / cast(f32, image.width))
            let right = Math.floor(cast(f32, x + 1) * width / cast(f32, image.width))
            let texel = image.pixelColor(x, y)
            let color = Color.fromArgb(cast(u8, cast(u32, texel.a) * cast(u32, tint.a) / 255),
                                       cast(u8, cast(u32, texel.r) * cast(u32, tint.r) / 255),
                                       cast(u8, cast(u32, texel.g) * cast(u32, tint.g) / 255),
                                       cast(u8, cast(u32, texel.b) * cast(u32, tint.b) / 255))
            painter.fillRect(snapped.tx + left / scale, snapped.ty + top / scale, (right - left) / scale, (bottom - top) / scale, color)
        }
    }

    return true
}

// Returns the device size an upright image shrinks to, or zero when it is not reduced.
//
// The size is the one [[snapToDevicePixels]] gives the image's placement, and only an image that
// gets smaller along both sides is averaged: a mixed case keeps its smooth sampling.
private func reducedImageSize(item: *const Item, image: *const Image, region: Math.Rectangle, scale: f32)->struct {width, height: s32}
{
    var result: #returntype
    if image.pixelFormat != .RGB8 and
       image.pixelFormat != .BGR8 and
       image.pixelFormat != .Gray8 and
       image.pixelFormat != .RGBA8 and
       image.pixelFormat != .BGRA8
    {
        return result
    }

    var placed = item.transform
    placed.multiply(Transform2.createTranslation(-region.x, -region.y))
    if placed.m12 != 0 or placed.m21 != 0 or placed.m11 <= 0 or placed.m22 <= 0
    {
        return result
    }

    let snapped = snapToDevicePixels(placed, scale)
    let width   = Math.round(snapped.m11 * scale)
    let height  = Math.round(snapped.m22 * scale)
    if Math.isFinite(width) and
       Math.isFinite(height) and
       width >= 1 and
       height >= 1 and
       width < image.width and
       height < image.height
    {
        result.width  = cast(s32, width)
        result.height = cast(s32, height)
    }

    return result
}

// Tells whether an image is drawn by replicating its pixels, as a reference rasterizer does.
//
// An image grown to four times its width or height is not smoothed unless it asks to be, and a
// stencil mask is replicated at any enlargement. The sizes are the rounded-up device lengths of
// the image's two sides, so a turned image is judged by its sides rather than its bounding box.
private func permitsPointMagnification(item: *const Item, transform: Transform2, scale: f32)->bool
{
    if not item.image.permitsPointMagnification() or
       item.blend != .Alpha or
       item.hasMask
    {
        return false
    }

    let image  = unwrap item.imageValue()
    let width  = Math.ceil(Math.sqrt(transform.m11 * transform.m11 + transform.m12 * transform.m12) * scale)
    let height = Math.ceil(Math.sqrt(transform.m21 * transform.m21 + transform.m22 * transform.m22) * scale)
    if not Math.isFinite(width) or
       not Math.isFinite(height) or
       width > 16_777_216.0 or
       height > 16_777_216.0 or
       width < 1 or
       height < 1
    {
        return false
    }

    if item.image.isStencil()
    {
        return width > image.width and height > image.height
    }

    return width >= image.width * 4.0 or height >= image.height * 4.0
}

// Returns the device size an upright image grows to when it is sampled smoothly, or zero.
//
// A reference rasterizer smooths an image that grows along both sides unless it is replicated
// (see [[permitsPointMagnification]]), and samples the source at `i * source / device` with no
// half-pixel offset, so its first and last device pixels hold the first and last source pixels
// exactly. A texture sampler centers its samples, which is why the CPU path builds this
// copy itself. The size is the one [[snapToDevicePixels]] gives the placement.
private func smoothedImageSize(item: *const Item, image: *const Image, placed: Transform2, scale: f32)->struct {width, height: s32}
{
    const MaxPixels = 4_194_304.0
    var result: #returntype
    if item.kind != .Image or
       item.clipPath != InvalidClipPath or
       item.blend != .Alpha or
       item.hasMask or
       item.image.isStencil() or
       (image.pixelFormat != .RGB8 and
        image.pixelFormat != .BGR8 and
        image.pixelFormat != .Gray8 and
        image.pixelFormat != .RGBA8 and
        image.pixelFormat != .BGRA8)
    {
        return result
    }

    if placed.m12 != 0 or
       placed.m21 != 0 or
       placed.m11 <= 0 or
       placed.m22 <= 0 or
       permitsPointMagnification(item, placed, scale)
    {
        return result
    }

    let snapped = snapToDevicePixels(placed, scale)
    let width   = Math.round(snapped.m11 * scale)
    let height  = Math.round(snapped.m22 * scale)
    if Math.isFinite(width) and
       Math.isFinite(height) and
       width > image.width and
       height > image.height and
       width * height <= MaxPixels
    {
        result.width  = cast(s32, width)
        result.height = cast(s32, height)
    }

    return result
}

// Resamples an image to a device size with the reference rasterizer's bilinear phase.
//
// Device pixel `i` reads the source at `i * source / device`, blending it with the next source
// pixel, and the last pixels keep the final source pixel.
private func smoothedImage(image: *const Image, width, height: s32)->Image
{
    var result = Image.create(width, height, .RGBA8)
    var columns: Array!{s32}
    var weights: Array!{f32}
    columns.resize(cast(u64, width))
    weights.resize(cast(u64, width))
    for x in width
    {
        let position = cast(f32, x) * cast(f32, image.width) / cast(f32, width)
        let left     = Math.min(cast(s32, Math.floor(position)), image.width - 1)
        columns[x] = left
        weights[x] = Math.min(position - cast(f32, left), 1.0)
    }

    let stride = cast(u64, result.rowStride)
    let bytes  = cast([*] u8, result.pixels.storage())
    for y in height
    {
        let position = cast(f32, y) * cast(f32, image.height) / cast(f32, height)
        let top      = Math.min(cast(s32, Math.floor(position)), image.height - 1)
        let bottom   = Math.min(top + 1, image.height - 1)
        let fy       = Math.min(position - cast(f32, top), 1.0)

        // The pixel buffer stores the bottom row first.
        var out = bytes + cast(u64, height - 1 - y) * stride
        for x in width
        {
            let left  = columns[x]
            let right = Math.min(left + 1, image.width - 1)
            let fx    = weights[x]
            let a     = image.pixelColor(left, top)
            let b     = image.pixelColor(right, top)
            let c     = image.pixelColor(left, bottom)
            let d     = image.pixelColor(right, bottom)

            let wa = (1 - fx) * (1 - fy)
            let wb = fx * (1 - fy)
            let wc = (1 - fx) * fy
            let wd = fx * fy
            out[0] = cast(u8, cast(f32, a.r) * wa + cast(f32, b.r) * wb + cast(f32, c.r) * wc + cast(f32, d.r) * wd + 0.5)
            out[1] = cast(u8, cast(f32, a.g) * wa + cast(f32, b.g) * wb + cast(f32, c.g) * wc + cast(f32, d.g) * wd + 0.5)
            out[2] = cast(u8, cast(f32, a.b) * wa + cast(f32, b.b) * wb + cast(f32, c.b) * wc + cast(f32, d.b) * wd + 0.5)
            out[3] = cast(u8, cast(f32, a.a) * wa + cast(f32, b.a) * wb + cast(f32, c.a) * wc + cast(f32, d.a) * wd + 0.5)
            out    += 4
        }
    }

    return #move result
}

// Returns the device pixels a turned image covers, or a zero width when it is painted otherwise.
//
// A reference rasterizer paints a turned image that is not shrunk pixel by pixel: each device pixel
// whose center falls inside the image takes one source pixel, so the edge is hard instead of
// antialiased and the pixels are not blended with the ground. The area is the bounding box of the
// image's corners, and is limited to what a copy of it can hold.
private func turnedImageBounds(item: *const Item, image: *const Image, placed: Transform2, scale: f32)->struct {left, top, width, height: s32}
{
    const MaxPixels = 4_194_304.0
    var result: #returntype
    if item.kind != .Image or
       item.clipPath != InvalidClipPath or
       item.blend != .Alpha or
       item.hasMask or
       item.image.isStencil() or
       (image.pixelFormat != .RGB8 and
        image.pixelFormat != .BGR8 and
        image.pixelFormat != .Gray8 and
        image.pixelFormat != .RGBA8 and
        image.pixelFormat != .BGRA8)
    {
        return result
    }

    if placed.m12 == 0 and placed.m21 == 0
    {
        return result
    }

    let sideX = Math.sqrt(placed.m11 * placed.m11 + placed.m12 * placed.m12) * scale
    let sideY = Math.sqrt(placed.m21 * placed.m21 + placed.m22 * placed.m22) * scale
    if not Math.isFinite(sideX) or
       not Math.isFinite(sideY) or
       sideX < image.width or
       sideY < image.height
    {
        return result
    }

    let corners: [4] Vector2 = [
        placed.transformPoint({0, 0}),
        placed.transformPoint({1, 0}),
        placed.transformPoint({1, 1}),
        placed.transformPoint({0, 1})]
    var minX = corners[0].x
    var minY = corners[0].y
    var maxX = corners[0].x
    var maxY = corners[0].y
    for corner in corners
    {
        minX = Math.min(minX, corner.x)
        minY = Math.min(minY, corner.y)
        maxX = Math.max(maxX, corner.x)
        maxY = Math.max(maxY, corner.y)
    }

    let left   = Math.floor(minX * scale)
    let top    = Math.floor(minY * scale)
    let width  = Math.floor(maxX * scale) + 1 - left
    let height = Math.floor(maxY * scale) + 1 - top
    if Math.isFinite(width) and
       Math.isFinite(height) and
       Math.abs(left) < 1e7 and
       Math.abs(top) < 1e7 and
       width * height <= MaxPixels
    {
        result.left   = cast(s32, left)
        result.top    = cast(s32, top)
        result.width  = cast(s32, width)
        result.height = cast(s32, height)
    }

    return result
}

// Paints a turned image into the device pixels of its bounds, leaving the others transparent.
//
// An image that asks for smooth sampling is first resampled to the length of its sides with the
// phase of [[smoothedImage]], as the reference rasterizer does before it turns it.
private func turnedImage(item: *const Item, image: *const Image, placed: Transform2, scale: f32, bounds: struct {left, top, width, height: s32})->Image
{
    var result = Image.create(bounds.width, bounds.height, .RGBA8)
    Memory.clear(result.pixels.storage(), result.byteCount)

    var source = image
    var smooth: Image
    if not item.image.permitsPointMagnification()
    {
        let sideX = Math.ceil(Math.sqrt(placed.m11 * placed.m11 + placed.m12 * placed.m12) * scale)
        let sideY = Math.ceil(Math.sqrt(placed.m21 * placed.m21 + placed.m22 * placed.m22) * scale)
        if sideX > image.width and sideY > image.height and sideX * sideY <= 4_194_304
        {
            smooth = smoothedImage(image, cast(s32, sideX), cast(s32, sideY))
            source = ref smooth
        }
    }

    let inverse = placed.inverse()
    let stride  = cast(u64, result.rowStride)
    let bytes   = cast([*] u8, result.pixels.storage())
    for y in bounds.height
    {
        var out = bytes + cast(u64, bounds.height - 1 - y) * stride
        for x in bounds.width
        {
            let point = inverse.transformPoint({(cast(f32, bounds.left + x) + 0.5) / scale, (cast(f32, bounds.top + y) + 0.5) / scale})
            if point.x >= 0 and point.x < 1 and point.y >= 0 and point.y < 1
            {
                let color = source.pixelColor(cast(s32, Math.floor(point.x * source.width)), cast(s32, Math.floor(point.y * source.height)))
                out[0] = color.r
                out[1] = color.g
                out[2] = color.b
                out[3] = color.a
            }

            out += 4
        }
    }

    return #move result
}

internal struct PageImageSize
{
    width, height: s32
}

// Selects a raster's texture size when its axes align with the viewer's device pixels.
// Measuring its sides without translating them lets adjacent tiles reuse the same texture.
private func viewerImageSize(item: *const Item, placed: Transform2, density: f32)->PageImageSize
{
    const MaxPixels = 4_194_304.0
    if item.clipPath != InvalidClipPath or
       item.blend != .Alpha or
       item.hasMask or
       item.image.isStencil()
    {
        return {}
    }

    let upright = placed.m12 == 0 and placed.m21 == 0
    let turned  = placed.m11 == 0 and placed.m22 == 0
    if not upright and not turned
    {
        return {}
    }

    let image = unwrap item.imageValue()
    switch image.pixelFormat
    {
    case .RGB8, .BGR8, .Gray8: break
    default: return {}
    }

    let width  = Math.round(Math.abs(upright ? placed.m11 : placed.m12) * density)
    let height = Math.round(Math.abs(upright ? placed.m22 : placed.m21) * density)
    if not Math.isFinite(width) or
       not Math.isFinite(height) or
       width < 1 or
       height < 1 or
       width * height > MaxPixels
    {
        return {}
    }

    if (width < image.width and height < image.height) or
       (width > image.width and
        height > image.height and
        not permitsPointMagnification(item, placed, density))
    {
        return {cast(s32, width), cast(s32, height)}
    }

    return {}
}

// Uploads the visible image or mask once at its requested size. The source remains available
// for the next zoom and the renderer can restore it after a device reset.
internal func pageTexture(renderer: IRenderer, item: *const Item, texture: *Texture, size: PageImageSize)->Texture
{
    let image  = item.kind == .Image ? (unwrap item.imageValue()) : ref item.maskImage
    let width  = size.width ? size.width : image.width
    let height = size.height ? size.height : image.height
    if texture.isValid() and texture.width == width and texture.height == height
    {
        return deref texture
    }

    renderer.removeTexture(texture)
    if not size.width
    {
        deref texture = renderer.addImage(deref image)
    }
    else if width < image.width
    {
        let reduced = image.resized(width, height, .Area)
        deref texture = renderer.addImage(reduced)
    }
    else
    {
        let enlarged = smoothedImage(image, width, height)
        deref texture = renderer.addImage(enlarged)
    }

    // A resampled image can exceed the backend's texture limits even when the source fits.
    if size.width and not texture.isValid()
    {
        deref texture = renderer.addImage(deref image)
    }

    return deref texture
}

internal alias PageTextureSource = func||(item: *const Item, slot: u64, size: PageImageSize)->Texture

// Draws the decoded items of a page through a painter, in paint order.
//
// This is the one drawing path: [[Pdf.Page.render]] runs it against an offline CPU target,
// and [[Gui.PdfView]] runs it against the frame being painted. `pageToSurface` maps page
// points to the painter's surface space and must only scale
// and translate, because item clips are axis-aligned page rectangles. `devicePerPoint` is
// how many device pixels one PDF point covers on the target; it sizes hairline strokes,
// never the geometry. The texture callback receives a visible image or mask, its slot
// in paint order and the optional device size for resampling. An invalid texture skips the image.
//
// `flattenScale` is how finely curves are flattened, in the same units. It is normally
// `devicePerPoint`, and lower only for a caller that has geometry prepared for a coarser scale
// and would rather show it than flatten the whole page inside this frame — see
// [[Gui.Pdf.Page.prepare]].
//
// Fills cache their tessellation inside the page items, which is what makes drawing the same
// page again cheap. The caller owns the painter's transform state and restores it afterwards.
internal func drawPageItems(painter: *Painter, page: *Page, pageToSurface: Transform2, devicePerPoint, flattenScale: f32, fonts: *RenderFontCache, fallbackFontFile: string, textureSource: PageTextureSource, scanClips = false, textBoundsMode = TextBoundsMode.Uncached, selection: maybe *const TilePaintSelection = null, cancellable = false, resampleImages = false, firstItem = 0_u64) fail
{
    let previousBlend = painter.blendingMode()
    defer painter.setBlendingMode(previousBlend)

    // Start with smooth sampling for photos and coverage masks. Strongly enlarged,
    // small decoded rasters can choose nearest on the opaque CPU surface when the
    // image does not request interpolation.
    let previousInterpolation = painter.interpolationMode()
    painter.setInterpolationMode(.Linear)
    defer painter.setInterpolationMode(previousInterpolation)

    // Curves are flattened in page units, so the zoom has to reach the tolerance for a
    // magnified page to stay smooth; the painter buckets it so the caches re-key rarely.
    let previousFlattenScale = painter.flattenScale()
    painter.setFlattenScale(flattenScale)
    defer painter.setFlattenScale(previousFlattenScale)

    let density         = painter.contentScale()
    let cacheTextBounds = textBoundsMode != .Uncached
    if cacheTextBounds and (fonts.textBoundsScale != pageToSurface.m11 or fonts.textBoundsDensity != density)
    {
        fonts.textBounds.clear()
        fonts.textBoundsScale   = pageToSurface.m11
        fonts.textBoundsDensity = density
    }

    let fontCache    = painter.renderer().fontCache()
    var textureIndex = 0_u64

    // Consecutive items usually share one clip — a paragraph inside a text box states it once per
    // show operation — so the region is pushed when it changes and held across the run rather than
    // pushed and popped around every mark.
    var activeClip:    Math.Rectangle
    var hasActiveClip: bool
    defer if hasActiveClip
    {
        painter.popClippingRect()
    }

    // A shaped clip is a clipping region, and consecutive items usually share one the same way
    // they share a rectangle, so it is written when the shape changes and held across the run.
    var activeRegion = InvalidClipPath
    var clipPaths: Array!{ClippingPath}
    defer if activeRegion != InvalidClipPath
    {
        painter.resetClippingRegion()
    }

    // What is being repainted, in the painter's own space. A page holds thousands of marks and a
    // frame usually shows a band of it, so a mark that cannot land in that band is worth naming
    // here rather than tessellating it and letting the renderer clip it away.
    var repainted = painter.clippingRect()
    if painter.hasClippingRect()
    {
        // A mark just outside the scissor can still contribute its antialiased edge.
        repainted.inflate(2 / density)
    }

    var pending: TilePaintSelection = {}
    var textRun: TextRunScratch
    if let selected = selection
    {
        pending = deref selected
    }

    let count = selection ? pending.count() : page.items.count - firstItem
    for ordinal in count
    {
        if cancellable and (ordinal & 127) == 0 and Swag.isCancelled()
        {
            return
        }

        var itemIndex = firstItem + ordinal
        var slot      = textureIndex
        if selection
        {
            let mark = pending.take()
            itemIndex = mark.index
            slot      = mark.textureSlot
        }

        let item       = page.itemAt(itemIndex)
        let hasTexture = item.kind == .Image or item.hasMask
        textureIndex += cast(u64, hasTexture)
        textRun.font = null
        var recorded: maybe *TextPaintBounds

        // The clip is stated in page coordinates, so it maps through the page transform
        // rather than through the item's own.
        var clip: Math.Rectangle
        if item.hasClip
        {
            clip.x      = item.clip.x * pageToSurface.m11 + pageToSurface.tx
            clip.y      = item.clip.y * pageToSurface.m22 + pageToSurface.ty
            clip.width  = item.clip.width * pageToSurface.m11
            clip.height = item.clip.height * pageToSurface.m22
            if cacheTextBounds
            {
                var scissor = clip
                scissor.round()
                if not scissor.intersects(repainted)
                {
                    continue
                }
            }
        }

        if item.kind == .Text
        {
            if item.invisibleText or (item.text.isEmpty() and item.textCodes.isEmpty())
            {
                continue
            }

            if cacheTextBounds and not fonts.scanText and not item.hasStroke and not item.textClips
            {
                if fonts.textBounds.isEmpty()
                {
                    fonts.textBounds.resize(page.items.count)
                }

                let entry = ref fonts.textBounds[itemIndex]
                var base  = item.transform
                base.multiply(pageToSurface)
                var placement = entry.placement(base)

                // Bitmap glyphs under a positive uniform scale snap at the surface origin.
                // A new tile or scroll position can change their bounds at the same zoom.
                let snapsToOrigin = placement.m11 > 0 and
                                    placement.m11 == placement.m22 and
                                    placement.m12 == 0 and
                                    placement.m21 == 0
                if not entry.known or
                   (snapsToOrigin and entry.snapOrigin != Math.Point{placement.tx, placement.ty})
                {
                    if textBoundsMode == .Measure
                    {
                        try drawTextItem(painter, fonts, fontCache, page, item, base, devicePerPoint, fallbackFontFile, ref textRun, measureBounds: entry)
                        placement = entry.placement(base)
                    }
                    else
                    {
                        entry.known = false
                        recorded    = entry
                    }
                }

                if entry.known and (entry.rect.isEmpty() or not placement.transformBounds(entry.rect).intersects(repainted))
                {
                    continue
                }
            }
        }
        else
        {
            let local  = item.paintBounds()
            let mapped = Math.Rectangle{local.x * pageToSurface.m11 + pageToSurface.tx,
                                        local.y * pageToSurface.m22 + pageToSurface.ty,
                                        local.width * pageToSurface.m11, local.height * pageToSurface.m22}
            if not mapped.intersects(repainted)
            {
                continue
            }
        }

        // An image is cut by its own shape rather than through a region, so it names none here.
        // The region is written with no rectangle in force: two items sharing a shape need not
        // share a rectangle, and a region cut to the first item's rectangle would cut the second.
        let region = item.kind == .Image ? InvalidClipPath : item.clipPath
        if region != activeRegion
        {
            if hasActiveClip
            {
                painter.popClippingRect()
                hasActiveClip = false
            }

            if activeRegion != InvalidClipPath
            {
                painter.resetClippingRegion()
            }

            if region != InvalidClipPath
            {
                writeClipRegion(painter, page, region, pageToSurface, scanClips, ref clipPaths)
            }

            activeRegion = region
        }

        // Almost every mark of a page is stated in page coordinates and shares one transform with
        // the marks around it, and stating it again is a command the renderer has to walk past.
        // The painter is asked what it currently holds rather than trusting a copy, because a
        // text run states a transform of its own and restores this one.
        let sharedGlyph = item.paintResourceIndex < page.type3Paths.count and
                          not item.hasAxialShading and
                          scanClips and
                          item.hasFill and
                          not item.hasStroke and
                          not item.hasMask
        if not sharedGlyph and item.type3Outline.path()
        {
            item.materializeType3Path()
        }

        var placed = item.transform
        if sharedGlyph
        {
            var glyph = Transform2.createTranslation(item.type3Placement.tx, item.type3Placement.ty)
            glyph.multiply(placed)
            placed = glyph
        }

        placed.multiply(pageToSurface)
        if placed != painter.transform()
        {
            painter.setTransform(placed)
        }

        if hasActiveClip and (not item.hasClip or clip != activeClip)
        {
            painter.popClippingRect()
            hasActiveClip = false
        }

        if item.hasClip and not hasActiveClip
        {
            painter.pushClippingSurfaceRect(clip)
            activeClip    = clip
            hasActiveClip = true
        }

        // A blend mode is graphics state on the painter, so it is stated when it changes rather
        // than pushed and popped around every mark; almost every page is one mode throughout.
        if item.blend != painter.blendingMode()
        {
            painter.setBlendingMode(item.blend)
        }

        // A soft mask covers a region of the page, not the shape sampling it, so the coverage is
        // anchored to the rectangle it was rasterized over. The mark's own colour is the tint, so
        // the brush produces exactly that colour at the coverage the mask states.
        //
        // A brush is anchored in the space the path states its own points in, which the painter's
        // transform then maps to the surface. For a decoded path that space is the page, so the
        // mask rectangle travels as it was recorded: mapping it here would move the mask with the
        // zoom while the shape it covers stayed put.
        // The placement already contains viewer zoom, so only the surface density remains.
        let size    = resampleImages and item.kind == .Image ? viewerImageSize(item, placed, density) : PageImageSize{}
        let texture = hasTexture ? textureSource(item, slot, size) : Texture{}
        var maskBrush: Brush
        if item.hasMask and texture.isValid()
        {
            maskBrush = Brush.createTexture(texture)
            maskBrush.mapOver(item.maskRect)
        }

        switch item.kind
        {
        case .Text:
            if let font = textRun.font
            {
                painter.setTransform(textRun.transform)
                painter.drawShapedRun(0, baselineOffset(item, font), ref textRun.shaped, font, Brush.createSolid(textRun.color))
                painter.setTransform(placed)
            }
            else
            {
                try drawTextItem(painter, fonts, fontCache, page, item, placed, devicePerPoint, fallbackFontFile, ref textRun, recorded: recorded)
            }

        case .Path:

            // A page states its fill rule over the winding count, so the fill has to be
            // named rather than left to the winding direction of whatever the writer emitted.
            let rule = item.evenOddFill ? PathFillRule.EvenOdd : PathFillRule.NonZero
            if sharedGlyph
            {
                painter.fillPath(unwrap page.type3Paths[item.paintResourceIndex], item.fillColor, rule)
            }
            else if item.hasAxialShading
            {
                if not item.hasMask
                {
                    var shading = page.axialShadings[item.paintResourceIndex].brush
                    shading.setTint(item.fillColor)
                    painter.fillPath(ref item.path, shading, rule)
                }
            }
            else if item.hasFill and maskBrush.type == .Texture
            {
                maskBrush.setTint(item.fillColor)
                painter.fillPath(ref item.path, maskBrush, rule)
            }
            else if item.hasFill
            {
                painter.fillPath(ref item.path, item.fillColor, rule)
            }

            if item.hasStroke
            {
                var pen = pathPen(item, devicePerPoint)
                if maskBrush.type == .Texture
                {
                    maskBrush.setTint(item.strokeColor)
                    pen.brush = maskBrush
                }

                painter.drawPath(ref item.path, pen, .Separate, clipSegments: cacheTextBounds)
            }

        case .Image:
            if not texture.isValid()
            {
                break
            }

            if item.clipPath == InvalidClipPath
            {
                if scanClips
                {
                    let turned = turnedImageBounds(item, unwrap item.imageValue(), placed, devicePerPoint)
                    if turned.width
                    {
                        // The texture already holds the device pixels of the turned image.
                        painter.setTransform({turned.width / devicePerPoint, 0, 0, turned.height / devicePerPoint, turned.left / devicePerPoint, turned.top / devicePerPoint})
                        painter.setInterpolationMode(.Pixel)
                        painter.drawTexture(0, 0, 1, 1, texture, item.fillColor)
                        painter.setInterpolationMode(.Linear)
                        painter.setTransform(placed)
                        break
                    }
                }

                let point = scanClips and permitsPointMagnification(item, placed, devicePerPoint)
                if point
                {
                    // A replicated image covers whole device pixels, from the pixel holding its
                    // first edge through the one holding its last, like the reference rasterizer.
                    let snapped = snapToDevicePixels(placed, devicePerPoint)
                    if drawReplicatedImage(painter, item, snapped, devicePerPoint)
                    {
                        painter.setTransform(placed)
                        break
                    }

                    if snapped != placed
                    {
                        painter.setTransform(snapped)
                    }

                    painter.setInterpolationMode(.Pixel)
                    painter.drawTexture(0, 0, 1, 1, texture, item.fillColor)
                    painter.setInterpolationMode(.Linear)
                    if snapped != placed
                    {
                        painter.setTransform(placed)
                    }

                    break
                }

                if scanClips
                {
                    let snapped = snapToDevicePixels(placed, devicePerPoint)
                    if smoothedImageSize(item, unwrap item.imageValue(), placed, devicePerPoint).width
                    {
                        // The texture is already resampled to the device pixels of the placement.
                        painter.setTransform(snapped)
                        painter.setInterpolationMode(.Pixel)
                        painter.drawTexture(0, 0, 1, 1, texture, item.fillColor)
                        painter.setInterpolationMode(.Linear)
                        painter.setTransform(placed)
                        break
                    }

                    if snapped != placed
                    {
                        painter.setTransform(snapped)
                        painter.drawTexture(0, 0, 1, 1, texture, item.fillColor)
                        painter.setTransform(placed)
                        break
                    }
                }

                painter.drawTexture(0, 0, 1, 1, texture, item.fillColor)

                break
            }

            // The image is drawn as its clip shape filled with its texture: the fill a rectangle
            // gets, over the shape the author cut, with an antialiased edge. The shape lives in the
            // image's unit square, where a segment is as many times shorter than on the page as
            // the image is wide in points, so the flattening tolerance follows the image's scale.
            var brush = Brush.createTexture(texture)
            brush.mapOver({0, 0, 1, 1})
            brush.setTint(item.fillColor)
            let rule = page.prepareImageClip(item)
            painter.setFlattenScale(flattenScale * unitSquareScale(item.transform))
            painter.fillPath(ref item.imageClip, brush, rule)
            painter.setFlattenScale(flattenScale)
        }
    }
}

internal struct RasterBounds
{
    region:        Math.Rectangle
    width, height: s32
}

internal func checkRasterBounds(pageWidth, pageHeight: f32, options: RenderOptions)->RasterBounds fail
{
    if options.scale <= 0 or not Math.isFinite(options.scale)
    {
        fail Errors.BadParameterError{}
    }

    if options.maxDimension <= 0 or not options.maxPixels
    {
        fail Errors.BadParameterError{}
    }

    var region = Math.Rectangle{0, 0, pageWidth, pageHeight}
    if options.sourceRect.width > 0 and options.sourceRect.height > 0
    {
        if not Math.isFinite(options.sourceRect.x) or
           not Math.isFinite(options.sourceRect.y) or
           not Math.isFinite(options.sourceRect.width) or
           not Math.isFinite(options.sourceRect.height)
        {
            fail Errors.BadParameterError{}
        }

        region = options.sourceRect
    }

    let scaledWidth  = Math.ceil(region.width * options.scale)
    let scaledHeight = Math.ceil(region.height * options.scale)
    if not Math.isFinite(scaledWidth) or
       not Math.isFinite(scaledHeight) or
       cast(f64, scaledWidth) > cast(f64, options.maxDimension) or
       cast(f64, scaledHeight) > cast(f64, options.maxDimension)
    {
        fail Errors.UnsupportedFormatError{"rendered PDF page exceeds the configured dimension limit"}
    }

    let width  = cast(s32, Math.max(1, scaledWidth))
    let height = cast(s32, Math.max(1, scaledHeight))
    if cast(u64, width) * cast(u64, height) > options.maxPixels
    {
        fail Errors.UnsupportedFormatError{"rendered PDF page exceeds the configured pixel limit"}
    }

    return {region, width, height}
}

internal func renderPage(page: *Page, options: RenderOptions)->Image fail
{
    let bounds = try checkRasterBounds(page.width, page.height, options)
    return try renderPageRaster(page, options, bounds)
}

// The isolated layer path needs cumulative source-over alpha while drawing, including for
// advanced blend modes that use backdrop coverage. Standard page rendering retains its existing
// alpha replay for callers that request a transparent background.
internal func renderPageRaster(page: *Page, options: RenderOptions, bounds: RasterBounds, isolatedLayer = false, firstItem = 0_u64)->Image fail
{
    let region = bounds.region
    let width  = bounds.width
    let height = bounds.height
    var cpu:      RenderCpu
    let renderer: IRenderer = ref cpu
    cpu.setRenderTargetAlphaCompositing(isolatedLayer)
    var context = #move try renderer.createContext(width, height)
    defer renderer.deleteContext(ref context)

    // A separate target replays the coverage of a transparent page into its alpha channel.
    let paintAlpha = isolatedLayer or options.background.a != 255
    var target: RenderTarget
    if paintAlpha
    {
        renderer.begin(context)
        target = renderer.createRenderTarget(width, height)
        if not target.colorBuffer.isValid()
        {
            renderer.end()
            fail Errors.UnsupportedFormatError{"PDF render target could not be allocated"}
        }
    }
    else
    {
        cpu.begin(width, height, options.background)
    }

    renderer.init()

    var coverage = region
    coverage.inflate(2 / options.scale)
    var textures: Array!{Texture}
    textures.reserve(page.items.count - firstItem)

    // The reduced copies stay in place until the painter has rendered them.
    var reduced: Array!{Image}
    reduced.reserve(page.items.count - firstItem)
    for index in firstItem until page.items.count
    {
        // A soft mask coverage is already stated over a page-space rectangle; an image states
        // the unit square its transform maps onto the page.
        let item       = page.itemAt(index)
        var markBounds = item.maskRect
        if item.kind == .Image
        {
            let corners: [4] Vector2 = [
                item.transform.transformPoint({0, 0}),
                item.transform.transformPoint({1, 0}),
                item.transform.transformPoint({1, 1}),
                item.transform.transformPoint({0, 1})]
            var minX = corners[0].x
            var minY = corners[0].y
            var maxX = corners[0].x
            var maxY = corners[0].y
            for corner in corners
            {
                minX = Math.min(minX, corner.x)
                minY = Math.min(minY, corner.y)
                maxX = Math.max(maxX, corner.x)
                maxY = Math.max(maxY, corner.y)
            }

            markBounds = Math.Rectangle{minX, minY, maxX - minX, maxY - minY}
        }
        else if not item.hasMask
        {
            continue
        }

        // A region render leaves the textures it cannot show on the CPU side.
        if not markBounds.intersects(coverage)
        {
            textures.add({})
            continue
        }

        var pixels = item.kind == .Image ? (unwrap item.imageValue()) : ref item.maskImage
        if item.kind == .Image and not paintAlpha
        {
            // An image reduced to a smaller size shows the average of the pixels each device pixel
            // covers, as a reference rasterizer's box filter does, instead of the few it samples.
            let size = reducedImageSize(item, pixels, region, options.scale)
            if size.width
            {
                reduced.add(pixels.resized(size.width, size.height, .Area))
                pixels = ref reduced[reduced.count - 1]
            }
            else
            {
                var placed = item.transform
                placed.multiply(Transform2.createTranslation(-region.x, -region.y))
                let grown  = smoothedImageSize(item, pixels, placed, options.scale)
                let turned = turnedImageBounds(item, pixels, placed, options.scale)
                if grown.width
                {
                    reduced.add(smoothedImage(pixels, grown.width, grown.height))
                    pixels = ref reduced[reduced.count - 1]
                }
                else if turned.width
                {
                    reduced.add(turnedImage(item, pixels, placed, options.scale, turned))
                    pixels = ref reduced[reduced.count - 1]
                }
            }
        }

        textures.add(cpu.addBorrowedImage(pixels))
    }

    renderer.end()

    var painter = Painter.createScanline(ref cpu)
    painter.setContentScale(options.scale)
    painter.begin()

    if paintAlpha
    {
        painter.bindRenderTarget(ref target, not isolatedLayer)
        painter.setColorMaskFull()
        painter.clear(options.background)
    }

    if not isolatedLayer
    {
        painter.setColorMaskColor()
    }

    painter.pushClippingSurfaceRect({0, 0, width / options.scale, height / options.scale})

    var fonts: RenderFontCache
    fonts.rasterizeAtDeviceSize = true
    fonts.scanText = not paintAlpha
    fonts.prepare(page.fonts.count)

    // A region render shifts every mark by the region origin; the whole page is the identity
    // region, so the same path serves both.
    let slots         = textures.toSlice()
    let textureSource = func|slots|(_: *const Item, index: u64, _: PageImageSize)->Texture => slots[index]
    try drawPageItems(ref painter, page, Transform2.createTranslation(-region.x, -region.y), options.scale, options.scale, ref fonts, options.fallbackFontFile, textureSource, scanClips: not paintAlpha, cancellable: isolatedLayer, firstItem: firstItem)

    painter.popClippingRect()
    painter.resetTransform()

    if paintAlpha
    {
        painter.unbindRenderTarget()
    }

    painter.end()

    renderer.begin(context)
    expect painter.render()
    var result: #returntype

    // A ternary copies the owned pixel buffer when it selects the result.
    if paintAlpha
    {
        result = #move renderer.readRenderTarget(ref target, 0, 0, width, height)
        renderer.deleteRenderTarget(ref target)
    }
    else
    {
        result = #move cpu.takeSurfaceImage()

        // Drawing can use target alpha for coverage. Restore the opaque page in packed rows.
        result.setAlpha(255)
    }

    renderer.end()
    if isolatedLayer
    {
        try checkDecodeCancellation()
    }

    return #move result
}
