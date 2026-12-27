#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag, Core

const EmptyBitmapRow: [1] u8 = [0]

// Identifies the storage layout of a rendered [[TrueType.Bitmap]].
public enum PixelMode
{
    Gray          // One byte represents each grayscale or SDF pixel.
    Rgba          // Four bytes represent an RGB multi-channel distance field and alpha distance (MSDF).
    ColorRgba     // Four bytes represent color in red, green, blue, alpha byte order.
}

public impl PixelMode
{
    // Returns the number of bytes occupied by one pixel in this mode.
    mtd bytesPerPixel()->u32
    {
        switch #complete me
        {
        case .Gray:      return 1
        case .Rgba:      return 4
        case .ColorRgba: return 4
        }
    }
}

public impl Bitmap
{
    // Returns one borrowed row without its trailing pitch padding.
    //
    // `y` is zero-based from the first stored row. The slice contains
    // `width * [[TrueType.PixelMode.bytesPerPixel]]` bytes and remains valid until
    // the owning face loads or renders another glyph. The pitch must be
    // non-negative and at least as large as the row, and non-empty data requires
    // a non-null buffer.
    //
    // Invalid rows or inconsistent bitmap layouts fail with an invalid-argument error.
    mtd const row(y: u32)->[..] const u8 fail
        where result from me
    {
        if y >= .rows
        {
            try fault(.InvalidArgument)
        }

        let rowBytes = cast(u64, .width) * .pixelMode.bytesPerPixel()
        if .pitch < 0
        {
            try fault(.InvalidArgument)
        }

        if rowBytes > cast(u64, .pitch)
        {
            try fault(.InvalidArgument)
        }

        if rowBytes
        {
            let start = cast(u64, y) * cast(u64, .pitch)
            if start > .buffer.count or rowBytes > .buffer.count - start
            {
                try fault(.InvalidArgument)
            }

            return .buffer.toSlice()[start until start + rowBytes]
        }

        return EmptyBitmapRow[0 until 0]
    }
}

impl Bitmap
{
    mtd reset()
        where ends .buffer
    {
        .rows  = 0
        .width = 0
        .pitch = 0
        .buffer.clear()
        .pixelMode = .Gray
        .grayCount = 256
    }

    mtd set(rows, width: u32, pitch: s32, buffer: *Array!{u8}, pixelMode: PixelMode)
        where ends .buffer
        where ends buffer.buffer
    {
        .rows  = rows
        .width = width
        .pitch = pitch
        swap(ref .buffer, buffer)
        .pixelMode = pixelMode
        .grayCount = 256
    }
}

// Describes the borrowed pixels produced for the current glyph.
//
// The buffer belongs to the parent [[TrueType.Face]]. Its address and contents
// may change after another load or render operation, and become invalid when the
// face is destroyed. Use [[TrueType.Bitmap.row]] to read one row without pitch
// padding.
public struct Bitmap
{
    // Rendering establishes the bitmap as one result. Callers can read the view
    // but cannot replace its storage or make its geometry disagree with it.

    public readonly
    {
        rows:      u32            // Number of pixel rows.
        width:     u32            // Number of pixels in each row.
        pitch:     s32            // Byte distance between consecutive rows.
        buffer:    Array!{u8}     // Bytes of all the rows, padding included, or none when the bitmap is empty.
        grayCount: u16            // Number of representable coverage levels.
        pixelMode: PixelMode      // Encoding used by `buffer`.
    }
}
