#global public

using Core

// Selects horizontal placement of text inside its layout rectangle.
enum StringHorzAlignment
{
    Center      // Center each line horizontally.
    Left        // Align each line to the left edge.
    Right       // Align each line to the right edge.
    Justify     // Expand eligible spaces to reach both edges.
}

// Selects vertical placement of text inside its layout rectangle.
enum StringVertAlignment
{
    Center            // Center the text block vertically.
    Top               // Align the text block to the top edge.
    Bottom            // Align the text block to the bottom edge.
    OpticalCenter     // Center one line on its capitals; see [[Pixel.Font.opticalLineTop]].
}

// Selects an optional decoration drawn along a text run.
enum UnderlineStyle
{
    None                // Draw no decoration.
    Underline           // Draw a line below the baseline.
    Strikeout           // Draw a line through the glyphs.
    DoubleUnderline     // Draw two lines below the baseline.
}

// Configures face, outline, glow, shadow, and bevel effects for MSDF text.
//
// The face effects are derived from the glyph distance field and share one draw.
// The soft drop shadow uses an offset second pass. Effects apply only when the
// resolved draw font uses MSDF; bitmap rendering ignores them. Distances are in
// distance-field units, where `0.5` spans approximately the atlas spread, so widths
// scale with the text size.
struct TextEffect
{
    public
    {
        // Outline drawn under the glyph face. 0 disables it; useful range ~0.05..0.35.
        outlineWidth: f32
        outlineColor: Color = Color.fromArgb(Argb.Black)     // Straight-alpha outline color.

        // Grows (+) or shrinks (-) the glyph face; ~ -0.3..0.3.
        faceDilate: f32

        // Edge softness in distance-field units; 0 = crisp, > 0 = feathered.
        softness: f32

        // Soft halo around the glyph. A fully transparent color disables it.
        glowColor:  Color
        glowOffset: f32            // Shifts the glow band outward.
        glowInner:  f32 = 0.0      // Inner edge of the glow band.
        glowOuter:  f32 = 0.45     // Outer edge of the glow band.
        glowPower:  f32 = 1.0      // Glow falloff exponent.

        // Distance-field emboss amount, lit from the upper-left; 0 disables it (~0..1).
        bevel: f32

        // Soft drop shadow (offset second pass). A transparent color disables it.
        shadowColor:    Color
        shadowOffset:   Math.Point     // Shadow displacement in path-space pixels.
        shadowDilate:   f32 = 0.0      // Signed expansion of the shadow silhouette.
        shadowSoftness: f32 = 0.35     // Width of the softened shadow edge.
    }
}

impl TextEffect
{
    // Returns whether an outline, glow, bevel, dilation, or softness face effect is active.
    mtd const hasFaceEffects()->bool => .outlineWidth > 0 or .glowColor.a > 0 or .bevel > 0 or .faceDilate != 0 or .softness != 0

    // Returns whether a drop shadow must be rendered.
    mtd const hasShadow()->bool => .shadowColor.a > 0

    // Resolves shader parameters for the main glyph face.
    mtd const faceParams()->FontEffectParams
    {
        var r: #returntype
        r.enabled      = .hasFaceEffects() ? 1.0 : 0.0
        r.faceDilate   = .faceDilate
        r.faceSoftness = .softness
        r.outlineWidth = .outlineWidth
        r.outlineColor = .outlineColor
        r.glowColor    = .glowColor
        r.glowOffset   = .glowOffset
        r.glowInner    = .glowInner
        r.glowOuter    = .glowOuter
        r.glowPower    = .glowPower
        r.bevel        = .bevel
        return r
    }

    // Resolves shader parameters for the drop-shadow pass.
    //
    // The pass draws a softened, dilated face in the shadow color without outline,
    // glow, or bevel effects.
    mtd const shadowParams()->FontEffectParams
    {
        var r: #returntype
        r.enabled      = 1.0
        r.faceDilate   = .shadowDilate
        r.faceSoftness = .shadowSoftness
        r.glowOuter    = 1.0
        r.glowPower    = 1.0
        return r
    }
}

const DefaultTextTabSize: u32 = 4     // Default tab-stop width measured in space advances.

// Mark ending a line cut by [[Pixel.StringFormatFlags.Ellipsis]]. A typeface carrying no glyph
// for it falls back to three periods, which every text face has.
private const EllipsisRune = '\u2026'_rune

// Controls wrapping and clipping during text layout.
#[Swag.EnumFlags]
enum StringFormatFlags
{
    Default      // Use single-line, unclipped layout defaults.
    WordWrap     // Wrap at word boundaries within the layout width.
    Clip         // Clip drawing to the layout rectangle.
    Ellipsis     // Cut a line that overflows the layout width and end it with an ellipsis. Ignored by justified text.
}

// Reports the logical dimensions of laid-out text.
struct StringMetrics
{
    public
    {
        ascent:  f32     // Maximum extent above the baseline, in pixels.
        descent: f32     // Maximum extent below the baseline, in pixels.
        width:   f32     // Logical advance width, in pixels.
        height:  f32     // Sum of ascent and descent, in pixels.
    }
}

// Stores one positioned glyph in a shaped text run.
struct ShapedGlyph
{
    public
    {
        late desc:  *const GlyphDesc     // Borrowed glyph metrics; drawing the run adds its place in the atlas.
        glyphIndex: u32                  // Typeface-specific glyph index.
        cluster:    u64                  // Byte offset of the originating UTF-8 cluster.
        advanceX:   f32                  // Horizontal advance in reference-font units.
        advanceY:   f32                  // Vertical advance in reference-font units.
        offsetX:    f32                  // Horizontal placement adjustment.
        offsetY:    f32                  // Vertical placement adjustment.
        isTab:      bool                 // Whether this glyph represents an expanded tab.
        font:       maybe *Font          // Borrowed face owning the glyph; null uses the enclosing run's font.
    }
}

// Places one glyph of a run being drawn: where its quad starts and which rasterization it samples.
internal struct PlacedGlyph
{
    late desc: *const GlyphDesc     // The glyph's rasterization at the subpixel position its pen fell on.
    x:         f32     // Pen position the quad is drawn from, on the device grid for a bitmap font.
}

// Owns shaped glyphs and aggregate measurements for a primary font and its fallback faces.
struct ShapedRun
{
    public
    {
        late font:     *Font                        // Borrowed font used for shaping.
        glyphs:        Array!{ShapedGlyph}          // Glyphs in logical text order.
        metrics:       StringMetrics                // Logical run measurements.
        inkBounds:     Math.Rectangle               // Bounds of visible glyph pixels.
        hasInk:        bool                         // Whether `inkBounds` contains visible glyphs.
        tabSize:       u32 = DefaultTextTabSize     // Tab-stop width in space advances.
        letterSpacing: f32                          // Additional spacing between glyphs, in pixels.
        wordSpacing:   f32                          // Additional advance given to each blank, in pixels.
    }
}

impl ShapedRun
{
    // Returns line-box metrics covering the primary font and every used fallback font.
    //
    // Unlike `metrics`, which bounds glyph ink, these extents use font ascenders and descenders.
    // MSDF atlas padding cannot enlarge a line. Width is the shaped logical advance; all values
    // are in pixels at the primary font's nominal size. Descent is positive below the baseline.
    mtd const lineMetrics()->StringMetrics
    {
        var result: #returntype
        result.width   = .metrics.width
        result.ascent  = .font.ascent
        result.descent = -.font.descent
        for glyph in .glyphs
        {
            if let face = glyph.font
            {
                result.ascent  = Math.max(result.ascent, face.ascent)
                result.descent = Math.max(result.descent, -face.descent)
            }
        }

        result.height = result.ascent + result.descent
        return result
    }
}

// Contains resolved font and scaling choices for one text draw.
struct TextDrawInfo
{
    public
    {
        late drawFont: *Font       // Borrowed bitmap or MSDF font selected for drawing.
        snapPixels:    bool        // Whether glyph quads land on whole device pixels, their ink placed by subpixel rasterizations.
        scale:         f32         // Scale from reference glyph metrics to logical draw units.
        deviceScale:   f32 = 1     // Physical device pixels per logical draw unit.

        // Translation in local units for a positive uniform scale. Snapping compensates
        // for it so bitmap glyph edges land on the device grid after the transform.
        snapOffsetX: f32     // Path-to-surface X translation compensated by snapping.
        snapOffsetY: f32     // Path-to-surface Y translation compensated by snapping.
    }
}

// Configures rich-text layout and drawing.
struct RichStringFormat
{
    public
    {
        font:                FontFamily                                           // Fonts used for regular, bold, italic, and bold-italic runs.
        fontStyle:           FontFamilyStyle     = Regular                        // Initial font style.
        palette:             [4] Color                                            // Colors selected by [[Pixel.RichStyle.paletteIndex]].       
        colorUrl:            Color               = Color.fromArgb(Argb.White)     // Normal link text color.    
        colorHotUrl:         Color               = Color.fromArgb(Argb.Blue)      // Hovered link text color.    
        colorDisabledUrl:    Color                                                // Disabled link color; transparent uses palette entry zero.
        urlsEnabled:         bool                = true                           // Whether URL runs use their active colors.
        urlUnderlineOpacity: f32                 = 1                              // Opacity of URL decorations, clamped to 0–1; does not dim glyphs.
        underlineUrls:       bool                                                 // Whether URL runs remain underlined at rest.
        brush:               Brush                                                // Default text paint source.
        horzAlignment:       StringHorzAlignment = Left                           // Horizontal line alignment.
        vertAlignment:       StringVertAlignment = Top                            // Vertical block alignment.
        lineGap:             s32                                                  // Extra gap between baselines, in pixels.
        flags:               StringFormatFlags   = Default                        // Wrapping and clipping behaviors.
        justifyLimit:        f32                 = 2                              // Maximum expansion factor for justified spaces.
        tabSize:             u32                 = DefaultTextTabSize             // Tab width in space advances.
        letterSpacing:       f32                                                  // Extra glyph spacing, in pixels.
        minLineHeight:       f32                                                  // Minimum line height, in pixels; `0` uses font metrics.
        paragraphGap:        s32                                                  // Extra gap after paragraphs, in pixels.
        maxLines:            u32                                                  // Maximum laid-out line count; `0` is unlimited.
    }
}

private func appendShapedGlyph(run: *ShapedRun, font: *Font, glyphIndex: u32, cluster: u64, previousGlyphIndex: u32, customAdvanceX = 0.0_f32, isTab = false, letterSpacing = 0.0_f32, extraAdvanceX = 0.0_f32)
{
    var glyph: ShapedGlyph
    glyph.desc       = font.getGlyphMetrics(glyphIndex)
    glyph.font       = font
    glyph.glyphIndex = glyphIndex
    glyph.cluster    = cluster
    let desc = glyph.desc
    glyph.advanceX = isTab ? customAdvanceX : desc.advanceX + extraAdvanceX
    glyph.advanceY = desc.advanceY
    glyph.isTab    = isTab
    if not run.glyphs.isEmpty() and not run.glyphs.back().isTab and not isTab
    {
        glyph.offsetX = letterSpacing
        if previousGlyphIndex and run.glyphs.back().font == font
        {
            glyph.offsetX += font.cache.kerning(previousGlyphIndex, glyphIndex)
        }
    }

    let glyphX = run.metrics.width + glyph.offsetX
    if desc.width != 0 and desc.height != 0
    {
        let bounds = Math.Rectangle{glyphX + desc.shiftX, glyph.offsetY - desc.shiftY, desc.width, desc.height}
        if run.hasInk
        {
            run.inkBounds.combine(bounds)
        }
        else
        {
            run.inkBounds = bounds
            run.hasInk    = true
        }
    }

    if run.glyphs.isEmpty()
    {
        run.metrics.ascent  = desc.shiftY
        run.metrics.descent = desc.height - desc.shiftY
    }
    else
    {
        run.metrics.ascent  = Math.max(run.metrics.ascent, desc.shiftY)
        run.metrics.descent = Math.max(run.metrics.descent, desc.height - desc.shiftY)
    }

    run.metrics.width += glyph.offsetX + glyph.advanceX
    run.glyphs.add(glyph)
}

private func appendShapedTab(run: *ShapedRun, font: *Font, cluster: u64, tabSize: u32, searchSystemFallback = true)
{
    let spaceFont        = font.resolveRune(' ', searchSystemFallback)
    let spaceGlyphIndex  = spaceFont.glyphIndex(' ')
    let spaceDesc        = spaceFont.getGlyphMetrics(spaceGlyphIndex)
    var effectiveTabSize = tabSize
    if not effectiveTabSize
    {
        effectiveTabSize = 1
    }

    var spaceAdvance = spaceDesc.advanceX
    if spaceAdvance <= 0
    {
        spaceAdvance = cast(f32, font.cache.refSize) * 0.25
    }

    let tabWidth   = spaceAdvance * cast(f32, effectiveTabSize)
    let nextStop   = (Math.floor(run.metrics.width / tabWidth) + 1) * tabWidth
    let tabAdvance = nextStop - run.metrics.width
    appendShapedGlyph(run, spaceFont, spaceGlyphIndex, cluster, 0, tabAdvance, true)
}

private func finishShapedRun(run: *ShapedRun, font: *Font)
{
    if run.glyphs.isEmpty()
    {
        return
    }

    let sc = font.scale()
    run.metrics.ascent  *= sc
    run.metrics.descent *= sc
    run.metrics.width   *= sc
    run.metrics.height  = run.metrics.ascent + run.metrics.descent
    if run.hasInk
    {
        run.inkBounds.x      *= sc
        run.inkBounds.y      *= sc
        run.inkBounds.width  *= sc
        run.inkBounds.height *= sc
    }
}

// Tells whether a transform turns or slants a horizontal line by anything but a quarter turn.
private func isOblique(transform: Math.Transform2)->bool
{
    const Tolerance = 0.001_f32
    let across  = Math.abs(transform.m12) + Math.abs(transform.m21)
    let along   = Math.abs(transform.m11) + Math.abs(transform.m22)
    let largest = Math.max(across, along)
    return across > largest * Tolerance and along > largest * Tolerance
}

private func snapTextPosition(value: f32, snapPixels: bool, deviceScale: f32, snapOffset = 0.0_f32)->f32
{
    if not snapPixels
    {
        return value
    }

    // Snapping happens on the *device* grid: at a content scale of 1.5 a value
    // rounded to a whole logical unit would land between physical pixels, which is
    // exactly the blur snapping exists to prevent. The transform translation is
    // folded in and out so the snapped position is on the grid after the renderer
    // applies the transform, not merely in path space.
    return Math.round((value + snapOffset) * deviceScale) / deviceScale - snapOffset
}

impl Painter
{
    // Resolves the bitmap or MSDF font, pixel snapping, and scale for a draw.
    //
    // `zoom` and `transformScale` are multiplicative and must be positive for
    // meaningful output. `transformScale` is the number of physical device pixels
    // one drawing unit covers on screen; pass the surface's device scale (or
    // [[Pixel.Painter.textTransformScale]] when drawing through a painter) so an
    // automatic font resolves against the real on-screen glyph size.
    func computeTextDrawInfo(font: *Font, zoom = 1.0_f32, transformScale = 1.0_f32)->TextDrawInfo
    {
        var result: #returntype
        result.drawFont    = Font.resolveDrawFont(font, cast(f32, font.size) * zoom * transformScale)
        result.snapPixels  = not result.drawFont.cache.renderMode.isDistanceField()
        result.deviceScale = transformScale

        // A resolved bitmap font is rasterized at its device pixel size, so it draws
        // texel-exact: one atlas texel per device pixel, hence 1/transformScale in
        // logical units. MSDF glyphs are size independent and keep the nominal scale.
        if result.snapPixels
        {
            result.scale = 1.0 / transformScale
        }
        else
        {
            result.scale = result.drawFont.scale() * zoom
        }

        return result
    }

    // Returns the scale the current transform applies to text, in physical device pixels per drawing unit.
    //
    // The larger of the two axis scales is used, multiplied by the content scale.
    mtd const textTransformScale()->f32
    {
        let scale = .curState.transform.axisScale()
        return Math.max(scale.x, scale.y) * .curContentScale
    }

    // Resolves one glyph's pen position and the pen position after it, from scaled metrics.
    //
    // `left` is the pen position after the previous glyph, and `offsetX` the kerning and letter
    // spacing placed before this one. Positions are exact in every render mode: a bitmap glyph
    // reaches the device grid only when it is drawn, through the subpixel rasterization its
    // fraction selects, so a run measured with this function ends where its glyphs are drawn.
    func advanceTextX(left, offsetX, advanceX: f32, info: TextDrawInfo)->{ glyphX: f32, rightX: f32 }
    {
        var result: #returntype

        // Preserve the separate multiply/add rounding across optimization policies.
        result.glyphX = Math.mulAdd(offsetX, info.scale, left)
        result.rightX = Math.mulAdd(advanceX, info.scale, result.glyphX)
        return result
    }

    // Shapes text into a reusable caller-provided run.
    //
    // The glyph buffer is cleared while retaining its capacity, so per-frame shaping
    // can avoid allocation. The current implementation preserves one rune per glyph
    // and records glyph indices, advances, and cluster positions.
    //
    // With `searchSystemFallback: false`, shaping uses configured and cached faces.
    // Glyphs that would require a system search use the primary font's missing-glyph advance.
    func shapeRunInto(result: *ShapedRun, text: string, font: *Font, tabSize: u32 = DefaultTextTabSize, letterSpacing = 0.0_f32, wordSpacing = 0.0_f32, searchSystemFallback = true)
        where result.font keeps font
        where result.glyphs keeps font
        where ends result.glyphs
        where ends any Face.glyph
    {
        Swag.assert(font != null, "invalid font")

        result.font          = font
        result.tabSize       = tabSize
        result.letterSpacing = letterSpacing
        result.wordSpacing   = wordSpacing
        result.hasInk        = false
        result.metrics.ascent, result.metrics.descent, result.metrics.width, result.metrics.height = 0
        result.glyphs.clear()
        result.glyphs.reserve(text.count)

        var count              = text.count
        var scan               = text.buffer
        var byteIdx            = 0_u64
        var previousGlyphIndex = 0_u32
        let letterSpacingRef   = letterSpacing / font.scale()
        let wordSpacingRef     = wordSpacing / font.scale()

        while count
        {
            let sl       = Swag.makeSlice(scan, count)
            let {c, eat} = Utf8.decodeRune(sl)
            if eat == 0
            {
                break
            }

            if c == '\t'
            {
                appendShapedTab(result, font, byteIdx, tabSize, searchSystemFallback)
                previousGlyphIndex = 0
            }
            else
            {
                let glyphFont  = font.resolveRune(c, searchSystemFallback)
                let glyphIndex = glyphFont.glyphIndex(c)
                appendShapedGlyph(result, glyphFont, glyphIndex, byteIdx, previousGlyphIndex, 0.0, false, letterSpacingRef, c == ' ' ? wordSpacingRef : 0.0)
                previousGlyphIndex = glyphIndex
            }

            byteIdx += eat
            scan    += eat
            count   -= eat
        }

        finishShapedRun(result, font)
    }

    // Shapes text into a new run.
    //
    // See [[Pixel.Painter.shapeRunInto]] for the fallback policy and reusable glyph storage.
    func shapeRun(text: string, font: *Font, tabSize: u32 = DefaultTextTabSize, letterSpacing = 0.0_f32, wordSpacing = 0.0_f32, searchSystemFallback = true)->ShapedRun
        where result from font
        where ends any Face.glyph
    {
        var result: #returntype
        shapeRunInto(ref result, text, font, tabSize, letterSpacing, wordSpacing, searchSystemFallback)
        return result
    }

    // Rebuilds a shaped run for another view of the same typeface.
    //
    // The glyph sequence and cluster mapping are preserved; advances and kerning come from
    // `font`. `font` must use the typeface the run was shaped with.
    func shapeRunForFont(run: *const ShapedRun, font: *Font)->ShapedRun
        where result from font
        where result from run.font
        where result from run.glyphs
        where ends any Face.glyph
    {
        Swag.assert(font != null, "invalid font")
        Swag.assert(run.font.cache.typeFace == font.cache.typeFace, "cannot reuse glyph indexes with another typeface")

        with var result: #returntype
        {
            .font          = font
            .tabSize       = run.tabSize
            .letterSpacing = run.letterSpacing
            .wordSpacing   = run.wordSpacing
            .glyphs.reserve(run.glyphs.count)
        }

        var previousGlyphIndex = 0_u32
        let letterSpacingRef   = run.letterSpacing / font.scale()
        let wordSpacingRef     = run.wordSpacing / font.scale()

        for glyph in run.glyphs
        {
            if glyph.isTab
            {
                appendShapedTab(ref result, font, glyph.cluster, run.tabSize)
                previousGlyphIndex = 0
            }
            else
            {
                let sourceFont = glyph.font orelse run.font
                let glyphFont  = sourceFont == run.font ? font : font.withTypeFace(sourceFont.cache.typeFace)
                let isSpace    = run.wordSpacing != 0 and
                                 glyph.glyphIndex != 0 and
                                 glyph.glyphIndex == sourceFont.glyphIndex(' ')
                appendShapedGlyph(ref result, glyphFont, glyph.glyphIndex, glyph.cluster, previousGlyphIndex, 0.0, false, letterSpacingRef, isSpace ? wordSpacingRef : 0.0)
                previousGlyphIndex = glyph.glyphIndex
            }
        }

        finishShapedRun(ref result, font)
        return result
    }

    // Resolves the glyph descriptors for a UTF-8 string and font, as [[Pixel.Font.getGlyphMetrics]] does.
    func glyphs(text: string, font: *Font)->Array!{*const GlyphDesc}
        where result from nothing
        where result from font
        where ends any Face.glyph
    {
        var result: #returntype
        result.reserve(text.count)
        Utf8.visitRunes(text)
        {
            let glyphFont = font.resolveRune(c)
            result.add(glyphFont.getGlyphMetrics(glyphFont.glyphIndex(c)))
        }

        return result
    }

    // Resolves the glyph descriptors for a rune array and font, as [[Pixel.Font.getGlyphMetrics]] does.
    func glyphs(text: Array!{rune}, font: *Font)->Array!{*const GlyphDesc}
        where ends any Face.glyph
    {
        var result: #returntype
        result.reserve(text.count)
        for c in text
        {
            let glyphFont = font.resolveRune(c)
            result.add(glyphFont.getGlyphMetrics(glyphFont.glyphIndex(c)))
        }

        return result
    }

    // Returns the advance and the height below the baseline of one rune, in pixels.
    //
    // A `null` font measures as zero.
    func measureRune(c: rune, font: maybe *Font)->Math.Point
        where ends any Face.glyph
    {
        var result: #returntype
        if not font
        {
            return result
        }

        let localFont = font
        let glyphFont = localFont.resolveRune(c)
        let desc      = glyphFont.getGlyphMetrics(glyphFont.glyphIndex(c))
        let sc        = localFont.scale()
        result.x = desc.advanceX * sc
        result.y = (desc.shiftY + desc.height) * sc
        return result
    }

    // Returns the metrics of a string shaped with `font`.
    func measureString(text: string, font: *Font, tabSize: u32 = DefaultTextTabSize, letterSpacing = 0.0_f32, wordSpacing = 0.0_f32)->StringMetrics
        where ends any Face.glyph
    {
        let shaped = shapeRun(text, font, tabSize, letterSpacing, wordSpacing)
        return shaped.metrics
    }

    // Returns the metrics of an already shaped run.
    func measureString(text: *ShapedRun)->StringMetrics => text.metrics

    // Measures the rendered horizontal advance up to byte `atByte`.
    //
    // The result uses the same draw-font resolution as [[Pixel.Painter.drawString]].
    // Unlike [[Pixel.Painter.measureString]], it matches on-screen glyph positions for
    // carets, selections, and right-aligned anchors: a bitmap font drawn small is
    // rasterized at the device pixel size, whose hinted advances differ from the nominal
    // ones. The default `atByte` measures the whole run. `deviceScale` must match the
    // device scale the text is drawn with (see `Gui.Wnd.deviceScale`); measuring with
    // another scale resolves another draw font and the measured position drifts from the
    // drawn one.
    #[Swag.Trusted("What the reshaped copy of the run holds ends with this call, and the run of the caller keeps nothing")]
    func measureStringSnapped(run: *const ShapedRun, atByte: u64 = Swag.U64.Max, deviceScale = 1.0_f32)->f32
        where ends any Face.glyph
    {
        let info = computeTextDrawInfo(run.font, 1.0, deviceScale)

        // drawString re-shapes onto the resolved draw font; mirror that so the
        // advances use the same glyph metrics it will actually draw with.
        var drawShape: ShapedRun
        var toDraw:    *const ShapedRun = run
        if run.font != info.drawFont
        {
            drawShape = shapeRunForFont(run, info.drawFont)
            toDraw    = ref drawShape
        }

        var x = 0.0_f32
        for glyph in toDraw.glyphs
        {
            if glyph.cluster >= atByte
            {
                break
            }

            x = advanceTextX(x, glyph.offsetX, glyph.advanceX, info).rightX
        }

        return x
    }

    // Shapes `text` with `font`, then measures it like the run overload.
    func measureStringSnapped(text: string, font: *Font, atByte: u64 = Swag.U64.Max, tabSize: u32 = DefaultTextTabSize, letterSpacing = 0.0_f32, deviceScale = 1.0_f32)->f32
        where ends any Face.glyph
    {
        let shaped = shapeRun(text, font, tabSize, letterSpacing)
        return measureStringSnapped(ref shaped, atByte, deviceScale)
    }

    // Returns `text` as it fits `maxWidth` on one line in `font`: whole when it fits, otherwise
    // its longest fitting prefix ended by an ellipsis.
    //
    // This is the cut [[Pixel.StringFormatFlags.Ellipsis]] makes in a laid-out block, for one
    // plain line drawn at a known width, such as a name or a path. The prefix is measured as
    // [[Pixel.Painter.drawString]] draws it at `deviceScale`.
    func elideString(text: string, font: *Font, maxWidth: f32, deviceScale = 1.0_f32)->String
        where ends any Face.glyph
    {
        let shaped = shapeRun(text, font)
        if fitShapedPrefix(ref shaped, maxWidth, deviceScale) == Swag.U64.Max
        {
            return String.from(text)
        }

        let mark = font.resolveRune(EllipsisRune).glyphIndex(EllipsisRune) ? "…" : "..."
        let room = Math.max(maxWidth - measureStringSnapped(mark, font, deviceScale: deviceScale), 0)
        var cut  = fitShapedPrefix(ref shaped, room, deviceScale)

        // The mark follows the last word it keeps, never a space.
        while cut > 0 and text[cut - 1] == ' '_u8
        {
            cut -= 1
        }

        var result = String.from(text[until cut])
        result += mark
        return result
    }

    // Returns `text` as it fits `maxWidth` on one line in `font`: whole when it fits, otherwise
    // its start and its end joined by an ellipsis.
    //
    // A file name keeps what tells it apart from its siblings, which is usually its ending and
    // its extension. The end keeps up to `tailShare` of the room after the mark, the start takes
    // what remains, and both are measured as [[Pixel.Painter.drawString]] draws them at
    // `deviceScale`.
    func elideStringMiddle(text: string, font: *Font, maxWidth: f32, deviceScale = 1.0_f32, tailShare = 0.45_f32)->String
        where ends any Face.glyph
    {
        if measureStringSnapped(text, font, deviceScale: deviceScale) <= maxWidth
        {
            return String.from(text)
        }

        let mark = font.resolveRune(EllipsisRune).glyphIndex(EllipsisRune) ? "…" : "..."
        let room = Math.max(maxWidth - measureStringSnapped(mark, font, deviceScale: deviceScale), 0)

        // The end grows rune by rune, from the last one, while it stays within its share.
        var tail      = text.count
        var tailWidth = 0.0_f32
        while tail > 0
        {
            let {c: _, eat} = Utf8.decodeLastRune(text[until tail])
            let width       = measureStringSnapped(text[tail - eat until text.count], font, deviceScale: deviceScale)
            if width > room * tailShare
            {
                break
            }

            tail      -= eat
            tailWidth = width
        }

        let shaped = shapeRun(text[until tail], font)
        var cut    = fitShapedPrefix(ref shaped, room - tailWidth, deviceScale)
        if cut == Swag.U64.Max
        {
            cut = tail
        }

        // The mark follows the last word the start keeps, never a space.
        while cut > 0 and text[cut - 1] == ' '_u8
        {
            cut -= 1
        }

        var result = String.from(text[until cut])
        result += mark
        result += text[tail until text.count]
        return result
    }

    // Returns the byte length of the longest prefix of `run` that fits `maxWidth`, or
    // `Swag.U64.Max` when the whole run fits.
    //
    // The walk mirrors [[Pixel.Painter.measureStringSnapped]]: the prefix is measured with the
    // resolved draw font, so the cut point agrees with the width the run is drawn at rather
    // than with its nominal advances.
    private func fitShapedPrefix(run: *const ShapedRun, maxWidth: f32, deviceScale: f32)->u64
    {
        let info = computeTextDrawInfo(run.font, 1.0, deviceScale)

        var drawShape: ShapedRun
        var toWalk:    *const ShapedRun = run
        if run.font != info.drawFont
        {
            drawShape = shapeRunForFont(run, info.drawFont)
            toWalk    = ref drawShape
        }

        var x = 0.0_f32
        for glyph in toWalk.glyphs
        {
            let step = advanceTextX(x, glyph.offsetX, glyph.advanceX, info)
            if step.rightX > maxWidth
            {
                return glyph.cluster
            }

            x = step.rightX
        }

        return Swag.U64.Max
    }

    // Returns the metrics of a glyph sequence, scaled to the draw size of `font`.
    func measureString(text: Array!{*const GlyphDesc}, font: *Font)->StringMetrics
    {
        var result: #returntype
        if text.isEmpty()
        {
            return result
        }

        result.ascent  = Swag.F32.NegInf
        result.descent = Swag.F32.NegInf
        for refr, i in text
        {
            result.ascent  = Math.max(result.ascent, refr.shiftY)
            result.descent = Math.max(result.descent, refr.height - refr.shiftY)
            if i and text[i - 1].cache == refr.cache
            {
                result.width += (refr.cache orelse font.cache).kerning(text[i - 1].glyphIndex, refr.glyphIndex)
            }

            result.width += refr.advanceX
        }

        let sc = font.scale()
        result.ascent  *= sc
        result.descent *= sc
        result.width   *= sc
        result.height  = result.ascent + result.descent
        return result
    }

    // The whole pixel places the quad. The fraction selects its subpixel rasterization.
    private func placeShapedGlyph(glyph: *const ShapedGlyph, drawFont: *Font, info: TextDrawInfo, x: f32)->PlacedGlyph
    {
        var placed = PlacedGlyph{glyph.desc, x}
        if info.snapPixels and placed.desc.width != 0 and placed.desc.height != 0
        {
            // Keep translation and scaling precise until the quarter-pixel quantization:
            // an intermediate f32 rounding can move a pen just below a midpoint onto it.
            let positions = cast(f32, SubpixelPositions)
            let deviceX   = (cast(f64, placed.x) + cast(f64, info.snapOffsetX)) * cast(f64, info.deviceScale)
            let device    = cast(f32, Math.round(deviceX * cast(f64, SubpixelPositions)))
            let pixel     = Math.floor(device / positions)
            let subpixel  = cast(u32, device - pixel * positions)
            placed.x = pixel / info.deviceScale - info.snapOffsetX
            if subpixel
            {
                placed.desc = (glyph.font orelse drawFont).cache.getGlyphDescByIndex(glyph.glyphIndex, subpixel)
            }
        }

        return placed
    }

    // Resolve every rasterization before recording the atlas update for the draw.
    private mtd placeShapedGlyphs(runToDraw: *const ShapedRun, drawFont: *Font, info: TextDrawInfo, startLeft: f32)
    {
        var x = startLeft
        .scratchPlaced.clear()
        for ref glyph in runToDraw.glyphs
        {
            let step = Painter.advanceTextX(x, glyph.offsetX, glyph.advanceX, info)
            x = step.rightX
            let placed = placeShapedGlyph(glyph, drawFont, info, step.glyphX)
            if placed.desc.cache
            {
                placed.desc.cache.requireInk(placed.desc)
            }

            .scratchPlaced.add(placed)
        }
    }

    private mtd shapedDrawInfo(font: *Font, zoom: f32, transform: Math.Transform2)->TextDrawInfo
    {
        let axes  = transform.axisScale()
        let scale = Math.max(axes.x, axes.y) * .curContentScale

        // The texels of a bitmap do not fit the pixels of an oblique text, whose edges would look jagged.
        if font.mode == .Auto and isOblique(transform)
        {
            return {drawFont: font, scale: font.scale() * zoom, deviceScale: scale}
        }

        var info = Painter.computeTextDrawInfo(font, zoom, scale)

        // Positive uniform scaling keeps the bitmap's texels square and axis-aligned.
        // Include the translation in snapping so the sampler reads their centers.
        if info.snapPixels and
           transform.m11 > 0 and
           transform.m11 == transform.m22 and
           transform.m12 == 0 and
           transform.m21 == 0
        {
            info.snapOffsetX = transform.tx / transform.m11
            info.snapOffsetY = transform.ty / transform.m22
        }

        return info
    }

    private func shapedGlyphCorners(placed: PlacedGlyph, offsetY, baselineY: f32, info: TextDrawInfo)->{first, last: Math.Vector2}
    {
        let refr = placed.desc

        // Round scaled reference metrics before translating each quad edge.
        let left   = Math.mulAdd(refr.shiftX, info.scale, placed.x)
        let top    = Math.mulAdd(-refr.shiftY, info.scale, Math.mulAdd(offsetY, info.scale, baselineY))
        let right  = Math.mulAdd(refr.width, info.scale, left)
        let bottom = Math.mulAdd(refr.height, info.scale, top)

        var result: #returntype
        result.first.x = snapTextPosition(left, info.snapPixels, info.deviceScale, info.snapOffsetX)
        result.first.y = snapTextPosition(top, info.snapPixels, info.deviceScale, info.snapOffsetY)
        result.last.x  = snapTextPosition(right, info.snapPixels, info.deviceScale, info.snapOffsetX)
        result.last.y  = snapTextPosition(bottom, info.snapPixels, info.deviceScale, info.snapOffsetY)
        return result
    }

    // Measures the glyph quads that [[Pixel.Painter.drawShapedRun]] would place at `(left, top)`.
    //
    // The rectangle is in local drawing units. `transform` and the painter's content scale
    // determine the rasterization and device snapping. The result covers the glyph faces before
    // clipping and excludes decorations and text effects. A run with no glyph quads yields an
    // empty rectangle. The call can populate font caches and records no drawing commands.
    #[Swag.Trusted("What the reshaped copy of the run holds ends with this call, and the run of the caller keeps nothing")]
    mtd measureShapedPaintBounds(left, top: f32, shaped: *const ShapedRun, font: *Font, transform: Math.Transform2, zoom = 1.0_f32)->Math.Rectangle
        where ends any Face.glyph
    {
        if shaped.glyphs.isEmpty()
        {
            return {}
        }

        let info      = .shapedDrawInfo(font, zoom, transform)
        var drawShape: ShapedRun
        var runToDraw = shaped
        if shaped.font != info.drawFont
        {
            drawShape = shapeRunForFont(shaped, info.drawFont)
            runToDraw = ref drawShape
        }

        let baseline = snapTextPosition(top + font.ascent * zoom, info.snapPixels, info.deviceScale, info.snapOffsetY)
        var x        = left
        var low      = Math.Vector2{Swag.F32.Inf, Swag.F32.Inf}
        var high     = Math.Vector2{Swag.F32.NegInf, Swag.F32.NegInf}
        for ref glyph in runToDraw.glyphs
        {
            let step   = Painter.advanceTextX(x, glyph.offsetX, glyph.advanceX, info)
            let placed = placeShapedGlyph(glyph, info.drawFont, info, step.glyphX)
            x = step.rightX
            if placed.desc.width != 0 and placed.desc.height != 0
            {
                let corners = shapedGlyphCorners(placed, glyph.offsetY, baseline, info)
                low  = Math.Vector2.min(low, corners.first)
                high = Math.Vector2.max(high, corners.last)
            }
        }

        return low.x <= high.x and low.y <= high.y ? {low.x, low.y, high.x - low.x, high.y - low.y} : {}
    }

    // Emit the glyph quads of a shaped run placed by `placeShapedGlyphs`, translated by
    // (dx, dy) and tinted with 'color'. The offset is applied after pixel snapping so a
    // sub-pixel shadow offset survives. Shared by the face pass and the drop-shadow pass.
    private mtd pushShapedGlyphs(runToDraw: *ShapedRun, drawFont: *Font, info: TextDrawInfo, baselineY, dx, dy: f32, color: Color)
    {
        for glyph, idx in runToDraw.glyphs
        {
            let placed = .scratchPlaced[idx]
            let refr   = placed.desc
            if refr.width == 0 or refr.height == 0 or refr.atlasIndex < 0
            {
                continue
            }

            .setTextureFont(glyph.font orelse drawFont, refr.atlasIndex)
            let corners = shapedGlyphCorners(placed, glyph.offsetY, baselineY, info)
            let x1      = corners.first.x + dx
            let y1      = corners.first.y + dy
            let x2      = corners.last.x + dx
            let y2      = corners.last.y + dy

            let p1 = Math.Vector2{x1, y1}
            let p2 = Math.Vector2{x2, y1}
            let p3 = Math.Vector2{x1, y2}
            let p4 = Math.Vector2{x2, y2}

            let uv1 = Math.Vector2{refr.uv.x, refr.uv.y}
            let uv2 = Math.Vector2{refr.uv.x + refr.uv.width, refr.uv.y}
            let uv3 = Math.Vector2{refr.uv.x, refr.uv.y + refr.uv.height}
            let uv4 = Math.Vector2{refr.uv.x + refr.uv.width, refr.uv.y + refr.uv.height}

            let batch = .pushTriangleBatch()
            batch.fullCoverageRect    = false
            batch.fullCoverageTexture = false
            batch.count += 6
            expandBounds(batch, p1)
            expandBounds(batch, p2)
            expandBounds(batch, p3)
            expandBounds(batch, p4)

            // Keep the triangle order used by two pushTriangle calls, but append and bound the
            // glyph quad as one unit. Text-heavy recordings otherwise repeat batch lookup and
            // shared-corner bounds work for every glyph.
            var vertex = .vertexBuffer.emplaceAddress(6)
            vertex.pos   = p1
            vertex.uv    = uv1
            vertex.color = color.argb
            vertex.cov   = 1
            vertex       += 1
            vertex.pos   = p2
            vertex.uv    = uv2
            vertex.color = color.argb
            vertex.cov   = 1
            vertex       += 1
            vertex.pos   = p3
            vertex.uv    = uv3
            vertex.color = color.argb
            vertex.cov   = 1
            vertex       += 1
            vertex.pos   = p3
            vertex.uv    = uv3
            vertex.color = color.argb
            vertex.cov   = 1
            vertex       += 1
            vertex.pos   = p2
            vertex.uv    = uv2
            vertex.color = color.argb
            vertex.cov   = 1
            vertex       += 1
            vertex.pos   = p4
            vertex.uv    = uv4
            vertex.color = color.argb
            vertex.cov   = 1
        }
    }

    // Draws an already shaped run with its top-left corner at `(left, top)`.
    //
    // `underlineOpacity` attenuates decoration ink independently of the glyphs and is clamped to
    // 0–1.
    mtd drawShapedRun(left, top: f32, shaped: *ShapedRun, font: *Font, brush: Brush, under = UnderlineStyle.None, zoom = 1.0, underlineOpacity = 1.0_f32)
        where me keeps font
        where me keeps shaped
        where ends .commandBuffer
        where ends .gradientStops
        where ends .vertexBuffer
        where ends any Face.glyph
    {
        .drawShapedRun(left, top, shaped, font, brush, {}, under, zoom, underlineOpacity)
    }

    // Draws an already shaped run with MSDF text effects.
    //
    // Effects are ignored when the resolved draw font is not MSDF.
    #[Swag.Trusted("What the reshaped copy of the run holds ends with this call, and the run of the caller keeps nothing")]
    mtd drawShapedRun(left, top: f32, shaped: *ShapedRun, font: *Font, brush: Brush, effect: TextEffect, under = UnderlineStyle.None, zoom = 1.0, underlineOpacity = 1.0_f32)
        where me keeps font
        where me keeps shaped
        where ends .commandBuffer
        where ends .gradientStops
        where ends .vertexBuffer
        where ends any Face.glyph
    {
        if shaped.glyphs.isEmpty()
        {
            return
        }

        if .layoutOnly
        {
            return
        }

        // Nothing visible: no face fill and no outline/glow/shadow either.
        if .isInvisible(brush) and
           effect.outlineColor.a == 0 and
           effect.glowColor.a == 0 and
           not effect.hasShadow()
        {
            return
        }

        let info       = .shapedDrawInfo(font, zoom, .curState.transform)
        let drawFont   = info.drawFont
        let snapPixels = info.snapPixels
        let isMsdf     = drawFont.cache.renderMode == .Msdf

        var drawShape: ShapedRun
        var runToDraw: *ShapedRun = shaped
        if shaped.font != drawFont
        {
            drawShape = shapeRunForFont(shaped, drawFont)
            runToDraw = ref drawShape
        }

        let drawLeft = snapTextPosition(left, snapPixels, info.deviceScale, info.snapOffsetX)
        let y        = snapTextPosition(top + font.ascent * zoom, snapPixels, info.deviceScale, info.snapOffsetY)
        .placeShapedGlyphs(runToDraw, drawFont, info, left)

        switch drawFont.cache.renderMode
        {
        case .Msdf: .startMsdfFont()
        default:    .startFont()
        }

        .updateFont(drawFont)
        var updatedFonts: Array!{*Font}
        for glyph in runToDraw.glyphs
        {
            let glyphFont = glyph.font orelse drawFont
            if glyphFont != drawFont and not updatedFonts.contains(glyphFont)
            {
                .updateFont(glyphFont)
                updatedFonts.add(glyphFont)
            }
        }

        // Drop shadow: an offset pass behind the text, drawn solid in the shadow
        // color (paint reset to solid). Binds the glyph atlas, so reset the font
        // texture afterwards to keep the underline (which samples a white texture).
        if isMsdf and effect.hasShadow()
        {
            .resetTexture0()
            .setFontEffect(effect.shadowParams())
            .pushShapedGlyphs(runToDraw, drawFont, info, y, effect.shadowOffset.x * zoom, effect.shadowOffset.y * zoom, effect.shadowColor)
            .resetTextureFont()
        }

        // Set brush main texture
        if brush.type != .SolidColor
        {
            let paintBounds = shaped.hasInk ? shaped.inkBounds : Math.Rectangle{0, -shaped.metrics.ascent, shaped.metrics.width, shaped.metrics.height}
            .setTexture0(Vector2{drawLeft + paintBounds.x * zoom, y + paintBounds.y * zoom}, Vector2{drawLeft + paintBounds.right() * zoom, y + paintBounds.bottom() * zoom}, brush)
        }
        else
        {
            .resetTexture0()
        }

        if isMsdf
        {
            .setFontEffect(effect.faceParams())
        }

        // Underline
        if under != .None
        {
            var decoration = brush.color
            decoration.a = cast(u8, Math.round(decoration.a * Math.clamp(underlineOpacity, 0, 1)))
            var pen = Pen.createSolid(decoration, .hairline(Math.floor(font.underlineSize)))
            pen.begCapStyle = .None
            pen.endCapStyle = .None

            .canSetTexture0 = false
            switch under
            {
            case .Strikeout:
                let yUnder = y - (shaped.metrics.ascent * zoom / 2)
                .drawLine(drawLeft, yUnder, drawLeft + shaped.metrics.width * zoom, yUnder, pen)

            case .Underline, .DoubleUnderline:
                let yUnder = y - font.underlinePos
                .drawLine(drawLeft, yUnder, drawLeft + shaped.metrics.width * zoom, yUnder, pen)
                if under == .DoubleUnderline
                {
                    let second = yUnder + Math.max(Math.floor(font.underlineSize), 1) + 1
                    .drawLine(drawLeft, second, drawLeft + shaped.metrics.width * zoom, second, pen)
                }

            case .None:
                break
            }

            .canSetTexture0 = true
        }

        .pushShapedGlyphs(runToDraw, drawFont, info, y, 0, 0, brush.color)

        .resetTextureFont()
        .endFont()
    }

    // Draws a single-line string centered on `(x, y)`.
    mtd drawStringCenter(x, y: f32, text: string, font: *Font, color: Color, under = UnderlineStyle.None, zoom = 1.0, underlineOpacity = 1.0_f32)
        where me keeps font
        where ends .commandBuffer
        where ends .vertexBuffer
        where ends any Face.glyph
    {
        let ms = measureString(text, font)
        var yr = y - (ms.height * 0.5 * zoom)
        yr -= (font.ascent - ms.ascent) * zoom
        .drawString(x - (ms.width * 0.5 * zoom), yr, text, font, color, under, zoom, underlineOpacity)
    }

    // Draws a single-line string with its top-left corner at `(left, top)`.
    //
    // The text is shaped with the draw font resolved for the current transform, so an
    // automatic font draws crisp bitmap glyphs at small on-screen sizes. `zoom` scales the
    // text from its top-left corner. `underlineOpacity` attenuates the decoration independently,
    // clamped to 0–1.
    mtd drawString(left, top: f32, text: string, font: *Font, color: Color, under = UnderlineStyle.None, zoom = 1.0, underlineOpacity = 1.0_f32)
        where me keeps font
        where ends .commandBuffer
        where ends .vertexBuffer
        where ends any Face.glyph
    {
        if text.count == 0 or .isInvisible(color)
        {
            return
        }

        let brush = Brush.createSolid(color)
        .drawString(left, top, text, font, brush, under, zoom, underlineOpacity)
    }

    mtd drawString(left, top: f32, text: string, font: *Font, brush: Brush, under = UnderlineStyle.None, zoom = 1.0, underlineOpacity = 1.0_f32)
        where me keeps font
        where ends .commandBuffer
        where ends .vertexBuffer
        where ends any Face.glyph
    {
        if text.count == 0 or .isInvisible(brush)
        {
            return
        }

        if .layoutOnly
        {
            return
        }

        // Shape directly on the resolved draw font. For an 'Auto' font drawn small
        // this is the crisp bitmap, so we avoid rasterizing the (unused) MSDF glyph
        // and the subsequent re-shape that drawShapedRun would otherwise do. Shaping
        // into the painter's reusable scratch run avoids a per-call glyph allocation.
        let info = Painter.computeTextDrawInfo(font, zoom, .textTransformScale())
        Painter.shapeRunInto(ref .scratchShaped, text, info.drawFont)
        .drawShapedRun(left, top, ref .scratchShaped, font, brush, under, zoom, underlineOpacity)
    }

    // Draws a single-line string with MSDF text effects.
    //
    // Effects are ignored when the resolved draw font is not MSDF.
    mtd drawString(left, top: f32, text: string, font: *Font, color: Color, effect: TextEffect, under = UnderlineStyle.None, zoom = 1.0, underlineOpacity = 1.0_f32)
        where me keeps font
        where ends .commandBuffer
        where ends .vertexBuffer
        where ends any Face.glyph
    {
        if text.count == 0
        {
            return
        }

        let brush = Brush.createSolid(color)
        .drawString(left, top, text, font, brush, effect, under, zoom, underlineOpacity)
    }

    // Draws a single-line string with a brush and MSDF text effects.
    mtd drawString(left, top: f32, text: string, font: *Font, brush: Brush, effect: TextEffect, under = UnderlineStyle.None, zoom = 1.0, underlineOpacity = 1.0_f32)
        where me keeps font
        where ends .commandBuffer
        where ends .vertexBuffer
        where ends any Face.glyph
    {
        if text.count == 0
        {
            return
        }

        if .layoutOnly
        {
            return
        }

        let info = Painter.computeTextDrawInfo(font, zoom, .textTransformScale())
        Painter.shapeRunInto(ref .scratchShaped, text, info.drawFont)
        .drawShapedRun(left, top, ref .scratchShaped, font, brush, effect, under, zoom, underlineOpacity)
    }

    // Lays out a rich string inside `pos`.
    //
    // `deviceScale` must match the scale the text is drawn with. Chunk widths are
    // measured with the same resolved draw font and device-snapped advances the
    // draw pass uses, so wrapped lines, alignment, and inter-chunk gaps land where
    // the glyphs actually end; measuring with nominal advances instead lets a
    // per-glyph drift accumulate until a space between two chunks visually vanishes.
    func computeLayout(pos: Math.Rectangle, text: *RichString, format: RichStringFormat, deviceScale = 1.0_f32)
        where text.chunks keeps format.font
        where ends any Face.glyph
        where ends text.chunks
    {
        Swag.assert(format.font.regular != null, "invalid default font")
        text.layoutRect  = pos
        text.layoutScale = deviceScale

        struct OneLine
        {
            public
            {
                measure:     StringMetrics
                height:      f32
                fontAscent:  f32
                fontDescent: f32
                start, end:  s32
                countSpaces: s32
                whiteSpaces: f32
                hasEol:      bool
            }
        }

        // Each chunk is shaped as its own run, whose first glyph has no leading tracking.
        func chunkSpacing(index, lineStart: s32, letterSpacing: f32)->f32 => index > lineStart ? letterSpacing : 0.0

        func chunkAdvance(width: f32, index, lineStart: s32, letterSpacing: f32)->f32
        {
            return width + chunkSpacing(index, lineStart, letterSpacing)
        }

        // Divide in lines
        var lines: Array!{OneLine}
        var line:  OneLine

        // A wrap may only fall where a word ends, so the line is remembered as it stood at the
        // last space, together with the chunk the word after it starts at. A style boundary is
        // not a break: a link followed by a period is three chunks and one word, and breaking between
        // them left its closing period alone on the next line.
        var wordLine: OneLine
        var wordStart = 0

        var startLine         = 0
        let defaultLineHeight = format.font.regular.height
        for ref resetChunk in text.chunks
        {
            resetChunk.visible = false
        }

        for ref c, idx in text.chunks
        {
            // Attributes
            let fs = c.hasFontStyle ? c.fontStyle : format.fontStyle
            c.font = unwrap format.font.getFont(fs)

            // Measure. The width uses the same resolved draw font and device-snapped
            // advances the chunk is drawn with (see the function comment); vertical
            // metrics stay nominal, they position lines, not glyph runs.
            c.shaped = shapeRun(c.slice, c.font, format.tabSize, format.letterSpacing)
            let lineMetrics = c.shaped.lineMetrics()
            var ms = c.shaped.metrics
            ms.width    = measureStringSnapped(ref c.shaped, deviceScale: deviceScale)
            c.boundRect = Math.Rectangle{0, 0, ms.width, Math.max(c.font.height, ms.height)}

            // User eol
            if c.isEol
            {
                line.start  = startLine
                line.end    = cast(s32, idx)
                line.height = Math.max(defaultLineHeight, line.fontAscent - line.fontDescent)
                if format.minLineHeight > 0
                {
                    line.height = Math.max(line.height, format.minLineHeight)
                }

                line.hasEol = true
                lines.add(line)

                startLine = line.end + 1
                line      = {}
                wordStart = startLine
                wordLine  = line
                continue
            }

            // Wrap
            if format.flags & .WordWrap or format.horzAlignment == .Justify
            {
                var curW = line.measure.width
                if format.horzAlignment == .Justify
                {
                    curW += line.whiteSpaces
                }

                if curW + chunkAdvance(c.boundRect.width, cast(s32, idx), startLine, format.letterSpacing) > pos.width
                {
                    // Once a multi-chunk word has opened the line, keep its remaining styled
                    // chunks together even when the word is wider than the available room.
                    if not c.isSpace and wordStart == startLine and cast(s32, idx) > wordStart
                    {
                        line.measure.width   += chunkAdvance(ms.width, cast(s32, idx), startLine, format.letterSpacing)
                        line.measure.ascent  = Math.max(line.measure.ascent, ms.ascent)
                        line.measure.descent = Math.max(line.measure.descent, ms.descent)
                        line.measure.height  = Math.max(line.measure.height, ms.height)
                        line.fontAscent      = Math.max(line.fontAscent, lineMetrics.ascent)
                        line.fontDescent     = Math.min(line.fontDescent, -lineMetrics.descent)
                        continue
                    }

                    // Rewind to the first chunk of the word being accumulated when an earlier
                    // word already holds the line, so the whole word moves down together. A word
                    // that starts the line has nothing to rewind to and is cut where it runs out.
                    if not c.isSpace and wordStart > startLine
                    {
                        // The space the word was rewound past ends the closed line, and a line
                        // does not end on a space.
                        if wordStart - 1 > startLine
                        {
                            wordLine.start       = startLine
                            wordLine.end         = wordStart - 1
                            wordLine.countSpaces -= 1
                            let space        = ref text.chunks[wordStart - 1]
                            let spaceAdvance = chunkAdvance(space.boundRect.width, wordStart - 1, startLine, format.letterSpacing)
                            if format.horzAlignment != .Justify
                            {
                                wordLine.measure.width -= spaceAdvance
                            }
                            else
                            {
                                wordLine.measure.width -= chunkSpacing(wordStart - 1, startLine, format.letterSpacing)
                            }

                            wordLine.whiteSpaces -= space.boundRect.width

                            wordLine.height = Math.max(defaultLineHeight, wordLine.fontAscent - wordLine.fontDescent)
                            if format.minLineHeight > 0
                            {
                                wordLine.height = Math.max(wordLine.height, format.minLineHeight)
                            }

                            lines.add(wordLine)
                        }

                        // The word opens the new line whole, so its metrics are accumulated again
                        // from its first chunk. It carries no space chunk, by construction.
                        startLine = wordStart
                        line      = {}
                        for w in startLine to cast(s32, idx)
                        {
                            let wc = ref text.chunks[w]
                            line.measure.width   += chunkAdvance(wc.boundRect.width, w, startLine, format.letterSpacing)
                            line.measure.ascent  = Math.max(line.measure.ascent, wc.shaped.metrics.ascent)
                            line.measure.descent = Math.max(line.measure.descent, wc.shaped.metrics.descent)
                            line.measure.height  = Math.max(line.measure.height, wc.shaped.metrics.height)
                            let wordMetrics = wc.shaped.lineMetrics()
                            line.fontAscent  = Math.max(line.fontAscent, wordMetrics.ascent)
                            line.fontDescent = Math.min(line.fontDescent, -wordMetrics.descent)
                        }

                        wordLine = {}
                        continue
                    }

                    if cast(u64, startLine) != idx
                    {
                        line.start  = startLine
                        line.end    = cast(s32, idx)
                        line.height = Math.max(defaultLineHeight, line.fontAscent - line.fontDescent)
                        if format.minLineHeight > 0
                        {
                            line.height = Math.max(line.height, format.minLineHeight)
                        }

                        lines.add(line)
                    }

                    startLine = cast(s32, idx)
                    line      = {}

                    // We do not want the new line to start with a space
                    if c.isSpace
                    {
                        startLine += 1
                    }
                    else
                    {
                        line.measure.width   += ms.width
                        line.measure.ascent  = Math.max(line.measure.ascent, ms.ascent)
                        line.measure.descent = Math.max(line.measure.descent, ms.descent)
                        line.measure.height  = Math.max(line.measure.height, ms.height)
                        line.fontAscent      = Math.max(line.fontAscent, lineMetrics.ascent)
                        line.fontDescent     = Math.min(line.fontDescent, -lineMetrics.descent)
                    }

                    wordStart = startLine
                    wordLine  = {}
                    continue
                }
            }

            if c.isSpace
            {
                line.countSpaces += 1
                if format.horzAlignment != .Justify
                {
                    line.measure.width += chunkAdvance(ms.width, cast(s32, idx), startLine, format.letterSpacing)
                }
                else
                {
                    line.measure.width += chunkSpacing(cast(s32, idx), startLine, format.letterSpacing)
                }

                line.whiteSpaces += ms.width
            }
            else
            {
                line.measure.width += chunkAdvance(ms.width, cast(s32, idx), startLine, format.letterSpacing)
            }

            line.measure.ascent  = Math.max(line.measure.ascent, ms.ascent)
            line.measure.descent = Math.max(line.measure.descent, ms.descent)
            line.measure.height  = Math.max(line.measure.height, ms.height)
            line.fontAscent      = Math.max(line.fontAscent, lineMetrics.ascent)
            line.fontDescent     = Math.min(line.fontDescent, -lineMetrics.descent)

            // A space closes a word, so the line as it now stands is where a later overflow
            // rewinds to.
            if c.isSpace
            {
                wordStart = cast(s32, idx) + 1
                wordLine  = line
            }
        }

        if cast(u64, startLine) != text.chunks.count
        {
            line.start  = startLine
            line.end    = cast(s32, text.chunks.count)
            line.height = Math.max(defaultLineHeight, line.fontAscent - line.fontDescent)
            if format.minLineHeight > 0
            {
                line.height = Math.max(line.height, format.minLineHeight)
            }

            lines.add(line)
        }

        // A line budget drops everything below the line it stops on. Remember which line that is,
        // so the ellipsis pass below can mark it: a paragraph cut short otherwise reads as one
        // that simply ended there, and nothing tells the reader there was more.
        var cutLine = -1_s64
        if format.maxLines and lines.count > format.maxLines
        {
            lines.resize(cast(u64, format.maxLines))
            lines[lines.count - 1].hasEol = false
            cutLine = cast(s64, lines.count) - 1
        }

        // Ellipsis
        //
        // A line the rectangle cannot hold is cut where the room runs out and finished with an
        // ellipsis, so an unbreakable run — a path, a URL — reports that it was shortened
        // instead of silently losing its tail to the edge. The line a budget stopped on takes the
        // mark for the text below it, whether or not it overflows itself. Justified text is left
        // alone: its spacing math owns the line width.
        if format.flags & .Ellipsis and format.horzAlignment != .Justify and pos.width > 0
        {
            for i in lines.count
            {
                let l      = ref lines[i]
                let wasCut = cast(s64, i) == cutLine and l.end > l.start
                if l.measure.width <= pos.width and not wasCut
                {
                    continue
                }

                // The chunk the overflow lands in, and the width of everything before it.
                var accum: f32
                var cut = -1_s32
                for idx in l.start until l.end
                {
                    let w = chunkAdvance(text.chunks[idx].boundRect.width, idx, l.start, format.letterSpacing)
                    if accum + w > pos.width
                    {
                        cut = idx
                        break
                    }

                    accum += w
                }

                // The line itself holds; it is the text under it that went missing, so the mark
                // lands after its last chunk instead of in place of an overflow.
                if cut < 0
                {
                    if not wasCut
                    {
                        continue
                    }

                    cut   = l.end - 1
                    accum = 0
                    for idx in l.start until cut
                    {
                        accum += chunkAdvance(text.chunks[idx].boundRect.width, idx, l.start, format.letterSpacing)
                    }
                }

                // Back off while what is left cannot even hold the mark, so a cut landing just
                // short of the edge does not push the ellipsis past it. The mark inherits the cut
                // chunk's style; a typeface without the ellipsis glyph falls back to three dots.
                var mark = ""
                var room = 0_f32
                while true
                {
                    let scan = ref text.chunks[cut]
                    mark = scan.font.resolveRune(EllipsisRune).glyphIndex(EllipsisRune) ? "\u2026" : "..."
                    room = pos.width - accum - measureStringSnapped(mark, scan.font, deviceScale: deviceScale)
                    if room >= 0 or cut == l.start
                    {
                        room = Math.max(room, 0)
                        break
                    }

                    cut   -= 1
                    accum -= chunkAdvance(text.chunks[cut].boundRect.width, cut, l.start, format.letterSpacing)
                }

                let c           = ref text.chunks[cut]
                let leadSpacing = chunkSpacing(cut, l.start, format.letterSpacing)
                let fitBytes    = fitShapedPrefix(ref c.shaped, Math.max(room - leadSpacing, 0), deviceScale)

                var trimmed = String.from(fitBytes == Swag.U64.Max ? c.slice : Swag.makeString(c.slice.buffer, fitBytes))
                trimmed += mark

                // A shaped run copies the glyphs it needs and borrows nothing from its source
                // text, so shaping a temporary is safe; the next layout re-shapes the chunk from
                // its own slice, which this pass leaves intact.
                c.shaped = shapeRun(trimmed.toString(), c.font, format.tabSize, format.letterSpacing)
                c.boundRect.width = measureStringSnapped(ref c.shaped, deviceScale: deviceScale)

                l.end = cut + 1
                l.measure.width = accum + leadSpacing + c.boundRect.width
            }
        }

        let x = text.layoutRect.x
        var y = text.layoutRect.y

        // Vertical
        //
        // A line stands as tall as the band the font reserves for it, whatever glyphs it
        // happens to carry, and a single line is no exception. Measured on its own ink
        // instead, a word holding a descender would be centered lower than one without and
        // a word holding an accent higher, so a menu bar or a column of labels would sit on
        // as many baselines as it has words.
        var totalHeight: f32
        for ref l, idxLine in lines
        {
            totalHeight += l.height
            if idxLine != lines.count - 1
            {
                totalHeight += cast(f32, format.lineGap)
                if l.hasEol
                {
                    totalHeight += cast(f32, format.paragraphGap)
                }
            }
        }

        switch format.vertAlignment
        {
        case .Top:    break
        case .Bottom: y = pos.bottom() - totalHeight
        case .Center: y = pos.vertCenter() - (totalHeight * 0.5)

        // Centered on the capitals rather than on the line box, so the placement stops following
        // the internal leading of the face. See [[Pixel.Font.opticalLineTop]].
        case .OpticalCenter: y = pos.vertCenter() - (totalHeight * 0.5) - format.font.regular.opticalOffset()
        }

        text.boundRect.x      = Swag.F32.Max
        text.boundRect.y      = y
        text.boundRect.width  = 0
        text.boundRect.height = totalHeight
        var boundRight = Swag.F32.NegInf

        // Layout
        for ref l, idxLine in lines
        {
            var x1 = x
            let y1 = y

            switch format.horzAlignment
            {
            case .Left, .Justify: break
            case .Right:          x1 = pos.right() - l.measure.width
            case .Center:         x1 = pos.horzCenter() - l.measure.width * 0.5
            }

            if l.end > l.start
            {
                for idx in l.start until l.end
                {
                    let c = ref text.chunks[idx]
                    c.visible = true
                    x1        += chunkSpacing(idx, l.start, format.letterSpacing)
                    c.pos.x   = x1
                    c.pos.y   = y1 + (l.fontAscent - c.font.ascent)

                    text.boundRect.x = Math.min(text.boundRect.x, c.pos.x)
                    boundRight       = Math.max(boundRight, c.pos.x + c.boundRect.width)

                    if c.isSpace and
                       format.horzAlignment == .Justify and
                       idxLine != lines.count - 1 and
                       not l.hasEol
                    {
                        let spaceW = (pos.width - l.measure.width) / l.countSpaces
                        if spaceW < l.measure.height * format.justifyLimit
                        {
                            x1 += spaceW
                        }
                        else
                        {
                            x1 += c.boundRect.width
                        }
                    }
                    else
                    {
                        x1 += c.boundRect.width
                    }
                }
            }

            y += l.height
            if idxLine != lines.count - 1
            {
                y += cast(f32, format.lineGap)
                if l.hasEol
                {
                    y += cast(f32, format.paragraphGap)
                }
            }
        }

        if text.boundRect.x == Swag.F32.Max
        {
            text.boundRect.x = x
            boundRight       = x
        }

        text.boundRect.width = boundRight - text.boundRect.x
    }

    // Draws a rich string inside `pos`, laying it out when needed.
    //
    // The layout is recomputed on the first call, whenever `pos` or the device scale changes,
    // and when `forceCompute` is true. With [[Pixel.StringFormatFlags.Clip]], drawing is
    // clipped to `pos`.
    mtd drawRichString(pos: Math.Rectangle, text: *RichString, format: RichStringFormat, forceCompute = false)
        where .commandBuffer keeps format
        where me keeps format.font
        where me keeps text.chunks
        where text.chunks keeps format.font
        where ends .commandBuffer
        where ends .curState.stackClipRect
        where ends .gradientStops
        where ends .vertexBuffer
        where ends text.chunks
        where ends any Face.glyph
    {
        text.compute()
        if text.chunks.isEmpty()
        {
            return
        }

        // Recompute layout if the rectangle or the device scale has changed; the
        // layout measures with the scale's draw-font advances, so a cached layout
        // from another scale would no longer match the drawn glyphs.
        let deviceScale = .textTransformScale()
        if text.layoutRect != pos or text.layoutScale != deviceScale or forceCompute
        {
            computeLayout(pos, text, format, deviceScale)
        }

        // Clipping
        if format.flags & .Clip
        {
            .pushClippingRect(pos)
            if .curState.clippingRect.isEmpty()
            {
                .popClippingRect()
                return
            }
        }

        // Draw
        var brush = format.brush
        for ref c in text.chunks
        {
            if c.isEol or not c.visible
            {
                continue
            }

            if c.isUrl and not format.urlsEnabled
            {
                brush.color = format.colorDisabledUrl.a ? format.colorDisabledUrl : format.palette[0]
            }
            else if c.isHotUrl
            {
                brush.color = format.colorHotUrl
            }
            else if c.isUrl
            {
                brush.color = format.colorUrl
            }
            else
            {
                let colorIdx = c.colorIdx >= 0 and c.colorIdx < format.palette.count ? c.colorIdx : 0
                brush.color = format.palette[colorIdx]
            }

            var under = c.under
            if c.isUrl and format.underlineUrls or c.isHotUrl and format.urlsEnabled
            {
                under = .Underline
            }

            .drawShapedRun(c.pos.x, c.pos.y, ref c.shaped, c.font, brush, under, underlineOpacity: c.isUrl ? format.urlUnderlineOpacity : 1)
        }

        // Restore clipping to its previous value
        if format.flags & .Clip
        {
            .popClippingRect()
        }
    }
}
