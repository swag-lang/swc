using Core, Gui, Pixel

// Where text sits along one axis of its box.
enum FormTextAlign
{
    LeftTop
    RightBottom
    Center
}

// Field order below is the display order of the generated properties panel;
// serialization matches fields by canonical key, so it is free to follow the UI.
#[Swag.Using(Properties)]
#[Serialization.TypeKey("swag.capture.form.text")]
struct FormText
{
    using base: BaseForm

    // What the form says comes before how it is set: the reader types the words first, then
    // dresses them. A face picked above an empty box asks a question in the wrong order.
    #[Name("Text"), MultiLine]
    text: String
    #[Name("Font"), FontName, Category("Text")]
    fontName: String
    #[Name("Size"), SliderMinMax(MinFontSize, MaxFontSize), Category("Text")]
    fontSize: f32 = 48
    #[Name("Style"), Category("Text")]
    fontStyle = FontFamilyStyle.Regular

    // The mini-bar sets how the lines stand in the box, across it and down it.
    #[Name("")]
    alignHorz = FormTextAlign.Center
    #[Name("")]
    alignVert = FormTextAlign.Center
    #[Name("Weight"), SliderMinMax(MinBoldSize, MaxBoldSize), Category("Text")]
    boldSize: f32 = 0
    #[Name("Line Spacing"), SliderMinMax(MinLineSpacing, MaxLineSpacing), Category("Text")]
    lineSpacing: f32 = 14

    #[Serialization.NoSerialize]
    {
        gizmo:       GizmoRect
        isDirty:     bool
        isDirtyFont: bool
        typeFace:    maybe *const TypeFace

        cacheFace:    maybe *const TypeFace
        cachebSize:   f32
        cachesSize:   f32
        cachefSize:   f32
        cacheStyle:   JoinStyle
        cacheFontN:   String
        cacheFontS:   FontFamilyStyle
        cacheBColorA: u8

        totalY:      f32
        paths:       Array!{LinePathList}
        borderPaths: Array!{LinePathList}

        // The border without the glyphs: the border grown around them, and the glyphs as holes
        // in it under the even-odd rule. A fill that lets the capture through shows the capture,
        // not the colour of the border under it.
        ringPaths: Array!{LinePathList}

        // Whether the words are being typed in place: the editor writes them, the form does not.
        editingText: bool
    }
}

impl FormText
{
    // The outline one line of text is measured and placed by.
    //
    // A form with an outline is laid out on the offset path, because that is what the reader
    // sees the edges of. Without one the border path stays empty, and the glyph path is both
    // what is painted and what answers for the extent.
    mtd measuredPath(idx: u64)->*LinePathList
    {
        let borderPath = ref .borderPaths[idx]
        if borderPath.count()
        {
            return borderPath
        }

        return ref .paths[idx]
    }

    // The typeface of the form: the one its font names, loaded once and again when the font
    // changes, or the closest interface face when it names none or cannot be found.
    mtd resolveFace()->*const TypeFace
    {
        if not .typeFace or .isDirtyFont
        {
            .isDirtyFont = false
            if not .fontName.length
            {
                .typeFace = null
            }
            else
            {
                let en = FontFamily.findSystemFont(.fontName)
                .typeFace = catch FontFamily.createTypeFace(en, .fontStyle) orelse null
            }
        }

        var result = .typeFace
        if not result
        {
            let app = .ownerApp()
            switch .fontStyle
            {
            case .Regular, .Light: result = app.theme.res.defaultTypeFaceR
            case .Bold, .SemiBold: result = app.theme.res.defaultTypeFaceB
            case .Italic:          result = app.theme.res.defaultTypeFaceI
            case .BoldItalic:      result = app.theme.res.defaultTypeFaceBI
            }
        }

        return unwrap result
    }

    // Builds the outline of each line of `text`, and of its border when it has one, and measures
    // the height the lines stack to.
    mtd rebuildOutlines(text: string, face: *const TypeFace, bSize, fSize, sSize: f32)
    {
        let tokens = Tokenize.split(text, '\n'_rune)
        .cacheFace    = face
        .cachesSize   = sSize
        .cachebSize   = bSize
        .cachefSize   = fSize
        .cacheStyle   = .joinStyle
        .cacheFontN   = .fontName
        .cacheFontS   = .fontStyle
        .cacheBColorA = .borderColor.a

        .paths.clear()
        .borderPaths.clear()
        .ringPaths.clear()
        .paths.resize(tokens.count)
        .borderPaths.resize(tokens.count)
        .ringPaths.resize(tokens.count)

        .totalY = 0
        for t, idx in tokens
        {
            let pathl = ref .paths[idx]
            deref pathl = expect face.buildStringOutline(t, cast(u32, fSize), cast(u32, sSize))
            pathl.flatten(.High)
            pathl.clean()

            let borderPath = ref .borderPaths[idx]
            if not Math.isZeroEpsilon(bSize) and .borderColor.a
            {
                deref borderPath = expect face.buildStringOutline(t, cast(u32, fSize), cast(u32, sSize))
                borderPath.flatten(.Normal)
                borderPath.clean()
                borderPath.offset(bSize, .joinStyle, 0.25)
                borderPath.clean()

                let ring = ref .ringPaths[idx]
                deref ring = deref borderPath
                for index in pathl.count()
                {
                    let glyph = pathl.atMutable(index)
                    let hole  = ring.newPath()
                    deref hole = deref glyph
                }
            }

            // With no border, the line is as tall as the glyph outline itself.
            if borderPath.count()
            {
                .totalY += (borderPath.maxBounds.y - borderPath.minBounds.y)
            }
            else
            {
                .totalY += (pathl.maxBounds.y - pathl.minBounds.y)
            }
        }
    }
}

impl IForm for FormText
{
    mtd impl isSame(ptr: *BaseForm)->bool
    {
        let other = catch cast(maybe *FormText, ptr) orelse null
        if not other
        {
            return false
        }

        return .isSameBase(ptr) and
               .fontSize == other.fontSize and
               .boldSize == other.boldSize and
               .alignHorz == other.alignHorz and
               .alignVert == other.alignVert and
               .lineSpacing == other.lineSpacing and
               .fontName == other.fontName and
               .fontStyle == other.fontStyle and
               .joinStyle == other.joinStyle
    }

    mtd impl copy(dst, src: *BaseForm)
    {
        BaseForm.copyBase(dst, src)
        let dstf = assume cast(*FormText, dst)
        let srcf = assume cast(*FormText, src)
        dstf.fontSize    = srcf.fontSize
        dstf.boldSize    = srcf.boldSize
        dstf.joinStyle   = srcf.joinStyle
        dstf.fontName    = srcf.fontName
        dstf.fontStyle   = srcf.fontStyle
        dstf.alignHorz   = srcf.alignHorz
        dstf.alignVert   = srcf.alignVert
        dstf.lineSpacing = srcf.lineSpacing
        dstf.scale       = srcf.scale
    }

    mtd impl mustClipToBound()->bool => true
    mtd impl canRotate()->bool       => .subKind == .None

    mtd impl edit(evt: *MouseEvent, movingStart: Math.Point, localPos: Math.Point, zoom: f32)->bool
    {
        let xa = cast(s32, movingStart.x / zoom)
        let ya = cast(s32, movingStart.y / zoom)
        let xb = cast(s32, localPos.x / zoom)
        let yb = cast(s32, localPos.y / zoom)
        .setBaseForm(xa, ya, xb - xa, yb - ya)

        // The edit goes on until the left button is released.
        return evt.kind != .Released or evt.button != .Left
    }

    mtd impl moveBaseForm(newPosX, newPosY, newSizeX, newSizeY: s32) => .moveRectForm(newPosX, newPosY, newSizeX, newSizeY)
    mtd impl setBaseForm(newPosX, newPosY, newSizeX, newSizeY: s32)  => .setRectForm(newPosX, newPosY, newSizeX, newSizeY)
    mtd impl scaleBaseForm(scale: f32) => .scaleRectForm(scale)

    mtd impl moveForm(newPosX, newPosY: s32)
    {
        .x += newPosX
        .y += newPosY
    }

    mtd impl movePoint(_: u32, _, _: s32) {}

    mtd impl boundRect()->Math.Rectangle => .rectFormBound()

    mtd impl mouse(view: *EditView, pos: Math.Point, evt: *MouseEvent)->bool => .gizmo.mouse(view, pos, evt)

    mtd impl paintGizmo(painter: *Painter, z: f32, flags: FormFlags)
    {
        if flags.has(.Hot | .Selected)
        {
            .gizmo.rect          = .boundRect() * z
            .gizmo.rotateEnabled = .canRotate()
            .gizmo.rotateValue   = .rotate
            .gizmo.paint(painter, not flags.has(.Selected), selectionInk())
        }
    }

    mtd impl isInside(_: Math.Point)->bool => false

    mtd impl hitTest(pt: Math.Point, z: f32)->bool
    {
        let pp = .boundRect() * z
        return pp.contains(pt)
    }

    mtd impl paint(painter: *Painter, cxt: FormPaintContext)
    {
        if .editingText and not cxt.quickMode
        {
            return
        }

        var cxtCpy = cxt
        cxtCpy.z = 1

        // The preview range is what the sample cell can hold, outline included: a glyph set at
        // the size the document uses fills its cell edge to edge and is cut by it, which reads
        // as a broken preset rather than as a big one.
        let bSize = BaseForm.adaptSize(.borderSize, MinTextBorderSize, MaxTextBorderSize, cxtCpy, 2, 4)
        let fSize = BaseForm.adaptSize(.fontSize, MinFontSize, MaxFontSize, cxtCpy, 16, 28)
        let sSize = BaseForm.adaptSize(.boldSize, MinBoldSize, MaxBoldSize, cxtCpy, 1, 2)
        let z     = cxt.z

        let boundRect = .boundRect() * z
        var pp        = boundRect
        pp.inflate(-bSize * 0.5)

        // Paint is a render path and must not mutate serialized document state: writing
        // back into .text fights in-place editing and desyncs undo/serialization. An empty
        // form draws and measures an "A" instead, leaving .text untouched.
        let empty = .text.isEmpty()
        if empty
        {
            .isDirty = true
        }

        let face = .resolveFace()

        if face != .cacheFace or
           bSize != .cachebSize or
           fSize != .cachefSize or
           sSize != .cachesSize or
           .joinStyle != .cacheStyle or
           .fontName != .cacheFontN or
           .fontStyle != .cacheFontS or
           .cacheBColorA != .borderColor.a
        {
            .isDirty = true
        }

        if .isDirty
        {
            .isDirty = false
            .rebuildOutlines(empty ? "A" : .text.toString(), face, bSize, fSize, sSize)
        }

        let zscale  = z * (cxt.quickMode ? 1 : Math.map(.scale, 0, 100, 1_f32, 2_f32))
        let rscale  = cxt.renderScale
        let pscale  = zscale * rscale
        var y0      = 0_f32
        let addSize = (bSize + sSize) * zscale

        let count = .paths.count

        // A line is placed by the outline that is actually painted. With no border to offset,
        // the border path is empty and its bounds are zero, so measuring it alone put every
        // line of a plain text form at zero height and started the glyph at the middle of the
        // box instead of centering it there.
        var totalYZ = 0_f32
        for _, idx in .paths
        {
            let mp = .measuredPath(idx)
            totalYZ += (mp.maxBounds.y - mp.minBounds.y) * zscale
        }

        if count > 1
        {
            totalYZ += cast(f32, count - 1) * (.lineSpacing * zscale)
        }

        let aV = cxt.quickMode ? FormTextAlign.Center : .alignVert
        let aH = cxt.quickMode ? FormTextAlign.Center : .alignHorz
        switch aV
        {
        case .LeftTop:     y0 = pp.y + addSize
        case .Center:      y0 = pp.vertCenter() - (totalYZ * 0.5)
        case .RightBottom: y0 = pp.bottom() - addSize - totalYZ
        }

        for ref pathl, idx in .paths
        {
            let borderPath = ref .borderPaths[idx]
            let mp         = .measuredPath(idx)
            let wt         = (mp.maxBounds.x - mp.minBounds.x) * zscale
            let ht         = (mp.maxBounds.y - mp.minBounds.y) * zscale

            var x0 = 0_f32
            switch aH
            {
            case .LeftTop:     x0 = pp.x + addSize
            case .Center:      x0 = pp.horzCenter() - (wt * 0.5)
            case .RightBottom: x0 = pp.right() - (wt + addSize)
            }

            let tt    = painter.transform()
            let drawX = x0 - (mp.minBounds.x * zscale)
            let drawY = y0 - (mp.minBounds.y * zscale)

            painter.pushTransform()
            var localTransform = tt
            localTransform.tx = 0
            localTransform.ty = 0
            painter.setTransform(localTransform)
            painter.scaleTransform(pscale, pscale)
            painter.translateTransform(tt.tx, tt.ty)
            painter.translateTransform(drawX * rscale, drawY * rscale)

            // Under an opaque fill, the whole grown outline is painted, so the fill meets it
            // without a seam; under a fill the capture shows through, only the ring is.
            if not Math.isZeroEpsilon(bSize) and .borderColor.a
            {
                if .backColor.a == 255
                {
                    painter.fillPath(borderPath, .borderColor)
                }
                else
                {
                    painter.fillPath(ref .ringPaths[idx], .borderColor, .EvenOdd)
                }
            }

            if .backColor.a
            {
                painter.fillPath(pathl, .backColor)
            }

            painter.popTransform()

            y0 += ht + (.lineSpacing * zscale)
        }
    }

    mtd impl setup(capt: maybe *Capture)
    {
        .capture = capt
        .gizmo.setupForForm(me)
    }
}
