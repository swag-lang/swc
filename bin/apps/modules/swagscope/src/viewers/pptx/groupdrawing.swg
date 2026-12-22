#global internal
#global namespace Viewers.Pptx

using Core

struct SlideGroup
{
    shapes:    Array!{SlideShape}
    supported: bool = true
    omissions: u32     // The `SlideOmission` bits that explain an unsupported group.
    placementSupported: bool = true
}

impl SlideGroup
{
    private mtd simplify(omissions: u32)
    {
        .supported = false
        .omissions |= omissions
    }

    // Reads one group and places its children by the group's flips, translation, scale and rotation.
    // A non-uniform scale applies only to unrotated children, because it would skew a rotated one.
    // Text and strokes keep their authored size, as Impress and PowerPoint draw them.
    func parse(source: string, theme: *const SlideTheme, images: maybe *Package.ImageCatalog = null, pageWidth = 960.0, frames: maybe *const SlideFrameContent = null)->SlideGroup fail
    {
        var result:      #returntype
        var scan              = Package.Scanner.create(source)
        var token:       Package.Token
        var groupDepth        = 0_u32
        var inGroupProperties = false
        var inGroupTransform  = false
        var hasOffset         = false
        var hasExtent         = false
        var hasChildOffset    = false
        var hasChildExtent    = false
        var groupBounds: Math.Rectangle
        var childOffset: Math.Vector2
        var childExtent: Math.Vector2
        var rotated           = false
        var groupRotation     = 0.0_f32
        var flippedHorizontal = false
        var flippedVertical   = false
        var shapeStart        = Swag.U64.Max
        var nestedGroupStart  = Swag.U64.Max
        var shapeName:   String
        var scaleX            = 1.0_f32
        var scaleY            = 1.0_f32

        while true
        {
            let at = scan.offset
            if not scan.next(ref token)
            {
                break
            }

            if token.kind == .Start
            {
                if token.isElement("grpSp")
                {
                    groupDepth += 1
                    if groupDepth == 2 and not token.empty
                    {
                        nestedGroupStart = at
                    }
                }

                if groupDepth == 1 and token.isElement("grpSpPr")
                {
                    inGroupProperties = true
                }

                if inGroupProperties and token.isElement("xfrm")
                {
                    inGroupTransform = not token.empty
                    let rotation = catch StrConv.toS64(token.attribute("rot") orelse "0") orelse Swag.S64.Max
                    rotated       = rotation != 0
                    groupRotation = rotation == Swag.S64.Max ? 0 : cast(f32, rotation % 21_600_000) / 60_000
                    if rotation == Swag.S64.Max
                    {
                        result.placementSupported = false
                    }

                    flippedHorizontal = token.attribute("flipH") == "1" or token.attribute("flipH") == "true"
                    flippedVertical   = token.attribute("flipV") == "1" or token.attribute("flipV") == "true"
                }
                else if inGroupTransform and token.isElement("off")
                {
                    groupBounds.x = SlideGroup.readGroupCoordinate(ref token, "x")
                    groupBounds.y = SlideGroup.readGroupCoordinate(ref token, "y")
                    hasOffset     = true
                }
                else if inGroupTransform and token.isElement("ext")
                {
                    groupBounds.width  = SlideGroup.readGroupCoordinate(ref token, "cx")
                    groupBounds.height = SlideGroup.readGroupCoordinate(ref token, "cy")
                    hasExtent          = true
                }
                else if inGroupTransform and token.isElement("chOff")
                {
                    childOffset.x  = SlideGroup.readGroupCoordinate(ref token, "x")
                    childOffset.y  = SlideGroup.readGroupCoordinate(ref token, "y")
                    hasChildOffset = true
                }
                else if inGroupTransform and token.isElement("chExt")
                {
                    childExtent.x  = SlideGroup.readGroupCoordinate(ref token, "cx")
                    childExtent.y  = SlideGroup.readGroupCoordinate(ref token, "cy")
                    hasChildExtent = true
                    scaleX         = groupBounds.width / Math.max(childExtent.x, 0.0001)
                    scaleY         = groupBounds.height / Math.max(childExtent.y, 0.0001)
                }

                if groupDepth == 1 and
                   shapeStart == Swag.U64.Max and
                   (token.isElement("sp") or
                    token.isElement("pic") or
                    token.isElement("cxnSp") or
                    token.isElement("graphicFrame"))
                {
                    shapeStart = at
                    shapeName  = token.name
                }
            }

            if token.kind == .End
            {
                if token.isElement("xfrm")
                {
                    inGroupTransform = false
                }

                if token.isElement("grpSpPr")
                {
                    inGroupProperties = false
                }

                if token.isElement("grpSp")
                {
                    if groupDepth == 2 and nestedGroupStart != Swag.U64.Max
                    {
                        let nested = try SlideGroup.parse(source[nestedGroupStart until scan.offset],
                                                          theme,
                                                          images,
                                                          pageWidth,
                                                          frames)
                        if not nested.supported
                        {
                            result.simplify(nested.omissions)
                        }

                        result.placementSupported = result.placementSupported and nested.placementSupported
                        result.shapes.add(nested.shapes.toSlice())
                        if result.shapes.count > 2048
                        {
                            fail Errors.OverflowError{texts().err_TooLarge}
                        }

                        nestedGroupStart = Swag.U64.Max
                    }

                    groupDepth -= 1
                }
            }

            if shapeStart != Swag.U64.Max and
               token.name == shapeName and
               (token.kind == .End or token.empty)
            {
                let shapeSource = source[shapeStart until scan.offset]
                var shape       = try SlideShape.parse(shapeSource, theme, images, pageWidth)
                var extra: Array!{SlideShape}
                if token.isElement("graphicFrame")
                {
                    let none = SlideFrameContent{[], [], ""}
                    try shape.readFrame(shapeSource, frames orelse ref none, theme, images, pageWidth, {scaleX, scaleY}, ref extra)
                }

                if not shape.hidden
                {
                    result.shapes.add(shape)
                    result.shapes.add(extra.toSlice())
                    if shape.unsupported
                    {
                        result.simplify(shape.omissions)
                    }
                }

                shapeStart = Swag.U64.Max
                shapeName.clear()
            }

            if token.empty and token.isElement("grpSp")
            {
                groupDepth -= 1
            }
        }

        if scan.damaged or shapeStart != Swag.U64.Max or nestedGroupStart != Swag.U64.Max
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        let uniform = Math.abs(scaleX - scaleY) <= Math.max(1.0, Math.max(scaleX, scaleY)) * 0.0001
        result.placementSupported = result.placementSupported and
                                    hasOffset and
                                    hasExtent and
                                    hasChildOffset and
                                    hasChildExtent and
                                    groupBounds.width > 0 and
                                    groupBounds.height > 0 and
                                    childExtent.x > 0 and
                                    childExtent.y > 0 and
                                    scaleX >= 0.01 and
                                    scaleX <= 10_000 and
                                    scaleY >= 0.01 and
                                    scaleY <= 10_000
        if result.placementSupported and not uniform
        {
            // Unequal scales precede the group's rotation. They skew only a child
            // that already turns the local axes away from a multiple of 90 degrees.
            for shape in result.shapes where shape.rotation
            {
                let quarter = Math.round(shape.rotation / 90)
                if Math.abs(shape.rotation - quarter * 90) > 0.0001
                {
                    result.placementSupported = false
                }
            }
        }

        if not result.placementSupported
        {
            result.simplify(SlideOmission.Placement)
            return result
        }

        let radians = cast(f32, groupRotation * Math.ConstF32.Pi / 180)
        let sine    = Math.sin(radians)
        let cosine  = Math.cos(radians)
        let centerX = groupBounds.x + groupBounds.width / 2
        let centerY = groupBounds.y + groupBounds.height / 2
        for ref shape in result.shapes
        {
            if not shape.positioned
            {
                result.simplify(SlideOmission.Placement)
                continue
            }

            let swapAxes = not uniform and (cast(s32, Math.round(shape.rotation / 90)) & 1) != 0
            let width    = shape.bounds.width * (swapAxes ? scaleY : scaleX)
            let height   = shape.bounds.height * (swapAxes ? scaleX : scaleY)
            var x        = groupBounds.x + (shape.bounds.x + shape.bounds.width / 2 - childOffset.x) * scaleX
            var y        = groupBounds.y + (shape.bounds.y + shape.bounds.height / 2 - childOffset.y) * scaleY
            if flippedHorizontal
            {
                // A mirrored group reflects each child's center and orientation about its own center.
                x = 2 * centerX - x
                shape.rotation       = -shape.rotation
                shape.flipHorizontal = not shape.flipHorizontal
            }

            if flippedVertical
            {
                y = 2 * centerY - y
                shape.rotation     = -shape.rotation
                shape.flipVertical = not shape.flipVertical
            }

            if rotated
            {
                let deltaX = x - centerX
                let deltaY = y - centerY
                x = centerX + deltaX * cosine - deltaY * sine
                y = centerY + deltaX * sine + deltaY * cosine
                shape.rotation += groupRotation
                if shape.rotation >= 360
                {
                    shape.rotation -= 360
                }
            }

            shape.bounds.x      = x - width / 2
            shape.bounds.y      = y - height / 2
            shape.bounds.width  = width
            shape.bounds.height = height
            if shape.connector
            {
                // A straight connector turned by its group is drawn from its polyline.
                shape.connectorReverse = shape.flipHorizontal != shape.flipVertical
                shape.pathStroke       = shape.pathStroke or shape.rotation != 0
            }
        }

        return result
    }

    private func readGroupCoordinate(token: *const Package.Token, name: string)->f32
    {
        let value = catch StrConv.toS64(token.attribute(name) orelse "") orelse 0
        return cast(f32, Math.clamp(value, -100_000_000_s64, 100_000_000_s64)) / 9525
    }
}
