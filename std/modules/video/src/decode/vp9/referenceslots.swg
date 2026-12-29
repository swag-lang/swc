#global #[Swag.StrictSafety]
#global namespace Vp9
#global internal

using Core.Errors

struct ReferencePicture
{
    decodeIndex:  u64
    width:        u32
    height:       u32
    renderWidth:  u32
    renderHeight: u32
    surface:      u8
}

struct ReferenceSlots
{
    pictures: [8] ReferencePicture
}

impl ReferenceSlots
{
    // Resolves the coded and render sizes without replacing any references.
    mtd const resolve(header: *const ParsedFrameHeader, decodeIndex: u64)->ReferencePicture fail
    {
        if header.kind == .ShowExisting
        {
            let picture = .pictures[header.showExistingIndex]
            if not picture.width
            {
                fail InvalidFormatError{"VP9 show-existing picture refers to an empty slot"}
            }

            return picture
        }

        var picture: ReferencePicture
        picture.decodeIndex = decodeIndex
        picture.width       = header.width
        picture.height      = header.height
        if header.kind == .Inter
        {
            for reference in [header.lastReference, header.goldenReference, header.altReference]
            {
                if not .pictures[reference].width
                {
                    fail InvalidFormatError{"VP9 inter picture refers to an empty slot"}
                }
            }

            if header.sizeFromReference
            {
                let sizeSource = .pictures[header.sizeReferenceIndex]
                picture.width  = sizeSource.width
                picture.height = sizeSource.height
            }
        }

        picture.renderWidth  = header.renderSizeExplicit ? header.renderWidth : picture.width
        picture.renderHeight = header.renderSizeExplicit ? header.renderHeight : picture.height
        return picture
    }

    mtd const retainsSurface(surface: u8)->bool
    {
        for ref picture in .pictures where picture.width and picture.surface == surface
        {
            return true
        }

        return false
    }

    // Applies the refresh mask only after the caller has decoded the coded picture successfully.
    mtd refresh(flags: u8, picture: *const ReferencePicture)
    {
        for slot in .pictures.count where flags & (1_u8 << slot)
        {
            .pictures[slot] = deref picture
        }
    }
}
