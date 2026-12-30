#global #[Swag.StrictSafety]
#global public

using Core, Pixel

// Describes one frame of an [[Gui.ImageList]] and its logical draw size.
//
// The image list remains owned by the caller and must outlive this borrowed descriptor.
struct Icon
{
    public
    {
        #[Swag.View]
        imageList: maybe *ImageList     // Atlas the frame is drawn from, or `null` for an invalid icon.
        index:     s32                  // Frame index inside the atlas.
        sizeX:     f32 = 24             // Logical draw width.
        sizeY:     f32 = 24             // Logical draw height.
        color:     Color                // Intrinsic tint; fully transparent lets the painting widget choose.
    }

    internal imageListRevision: u64
}

impl Icon
{
    // Reports whether the borrowed list still describes the frame this icon was created for.
    #[Swag.Inline]
    mtd const isValid()->bool => .imageList != null and
                           .imageList.isValid() and
                           .imageList.revision == .imageListRevision and
                           .index >= 0 and
                           .index < .imageList.frameCount

    // Reports whether two descriptors name the same frame, drawn the same way.
    //
    // A caller that hands an icon over on every frame of a video or an animation needs this to
    // tell an actual change from a repetition, since the second must not cost a repaint.
    mtd const opEquals(other: Icon)->bool
    {
        return .imageList == other.imageList and
               .imageListRevision == other.imageListRevision and
               .index == other.index and
               .sizeX == other.sizeX and
               .sizeY == other.sizeY and
               .color == other.color
    }

    // Restores an invalid icon with the default draw size.
    mtd clear()
    {
        Swag.init(me, 1)
    }

    // Creates a borrowed icon descriptor for one atlas frame.
    func from(imageList: *ImageList, index: s32, width = 0_f32, height = 0_f32)->Icon
    {
        var result: #returntype
        result.set(imageList, index, width, height)
        return result
    }

    // Replaces the referenced frame and logical draw size.
    mtd set(imageList: *ImageList, index: s32, width = 0_f32, height = 0_f32)
        where .imageList keeps imageList
    {
        Swag.assert(imageList.isValid(), "image list is invalid")
        Swag.assert(index >= 0 and index < imageList.frameCount, "icon frame index is out of range")
        Swag.assert(width >= 0 and height >= 0, "icon size cannot be negative")

        .imageList         = imageList
        .index             = index
        .sizeX             = width != 0 ? width : cast(f32, imageList.frameWidth)
        .sizeY             = height != 0 ? height : cast(f32, imageList.frameHeight)
        .imageListRevision = imageList.revision
    }

    // Draws the icon with its top-left corner at `x`, `y`, using its intrinsic tint when defined.
    //
    // The `color` argument is the fallback for an icon whose [[Gui.Icon.color]] is transparent.
    mtd const paint(painter: *Painter, x, y: f32, color: Color = Argb.White)
        where ends painter
    {
        if not .isValid()
        {
            return
        }

        let imageList = unwrap .imageList
        let idx       = .index
        var srcX      = idx % imageList.columnCount()
        var srcY      = idx / imageList.columnCount()

        srcX *= imageList.frameWidth
        srcY *= imageList.frameHeight

        let oldInterpol = painter.interpolationMode()
        if .sizeX == imageList.frameWidth and .sizeY == imageList.frameHeight
        {
            painter.setInterpolationMode(InterpolationMode.Pixel)
        }
        else
        {
            painter.setInterpolationMode(InterpolationMode.Linear)
        }

        defer painter.setInterpolationMode(oldInterpol)

        let tint = .color.a ? .color : color
        painter.drawTexture(Math.Rectangle{x, y, .sizeX, .sizeY}, Math.Rectangle{srcX, srcY, imageList.frameWidth, imageList.frameHeight}, imageList.texture, tint)
    }
}
