#global #[Swag.StrictSafety]

using Swag, Core

// Describes the Unicode character map selected for a [[TrueType.Face]].
//
// Use [[TrueType.Face.glyphIndex]] or [[TrueType.Face.loadChar]] for lookups.
// The numeric identifiers are the platform and encoding values stored in the
// font's `cmap` table.
public struct CharMap
{
    // The selected mapping is owned by the face and cannot be replaced by callers.

    public readonly
    {
        #[Swag.View]
        late face:  *Face     // Borrowed pointer to the owning face.
        encoding:   u32       // Reserved four-byte encoding tag; currently zero.
        platformID: u16       // TrueType platform identifier.
        encodingID: u16       // Platform-specific encoding identifier.
    }
}

impl CharMap
{
    mtd initialize(face: *Face)
        where .face keeps face
    {
        .face = face
    }

    mtd select(platformID, encodingID: u16)
    {
        .platformID = platformID
        .encodingID = encodingID
    }
}
