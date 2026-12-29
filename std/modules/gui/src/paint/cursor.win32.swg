#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Windows

using Win32

// Windows storage embedded by `Cursor`.
#[Swag.Opaque]
struct NativeCursor
{
    public cursor: HCURSOR     // Shared system cursor handle, never destroyed through the descriptor.
}

impl NativeCursor
{
    var defaultCursors: [CursorShape] Cursor
}

#init
{
    using NativeCursor, CursorShape
    #[Swag.Trusted("Each number names a cursor of the system, which reads it in place of a name and keeps nothing")]
    {
        defaultCursors[Arrow].cursor                    = LoadCursorA(null, MAKEINTRESOURCEA(IDC_ARROW))
        defaultCursors[ResizeHorizontal].cursor         = LoadCursorA(null, MAKEINTRESOURCEA(IDC_SIZEWE))
        defaultCursors[ResizeVertical].cursor           = LoadCursorA(null, MAKEINTRESOURCEA(IDC_SIZENS))
        defaultCursors[ResizeNorthwestSoutheast].cursor = LoadCursorA(null, MAKEINTRESOURCEA(IDC_SIZENWSE))
        defaultCursors[ResizeNortheastSouthwest].cursor = LoadCursorA(null, MAKEINTRESOURCEA(IDC_SIZENESW))
        defaultCursors[Move].cursor                     = LoadCursorA(null, MAKEINTRESOURCEA(IDC_SIZEALL))
        defaultCursors[Cross].cursor                    = LoadCursorA(null, MAKEINTRESOURCEA(IDC_CROSS))
        defaultCursors[Help].cursor                     = LoadCursorA(null, MAKEINTRESOURCEA(IDC_HELP))
        defaultCursors[Hand].cursor                     = LoadCursorA(null, MAKEINTRESOURCEA(IDC_HAND))
        defaultCursors[IBeam].cursor                    = LoadCursorA(null, MAKEINTRESOURCEA(IDC_IBEAM))
        defaultCursors[No].cursor                       = LoadCursorA(null, MAKEINTRESOURCEA(IDC_NO))
        defaultCursors[Wait].cursor                     = LoadCursorA(null, MAKEINTRESOURCEA(IDC_WAIT))
    }
}

public impl Cursor
{
    // Returns a descriptor for a cursor shape.
    func from(shape: CursorShape)->Cursor
    {
        if shape == .Hidden
        {
            return {hidden: true}
        }

        return NativeCursor.defaultCursors[shape]
    }

    // Restores an invalid cursor descriptor without destroying the shared system cursor.
    mtd clear()
    {
        .cursor = null
        .hidden = false
    }

    // Activates the cursor for the current thread.
    func activate(cursor: Cursor)
    {
        #[Swag.Trusted("The system only reads the number of the handle, and refuses one that is wrong")]
        {
            SetCursor(cursor.isHidden() ? null : cursor.native.cursor)
        }
    }
}
