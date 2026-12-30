#global public
#global if #os == Swag.TargetOs.Windows

using Core, Win32, Win32.Gdi32, Pixel

// OLE drop target of one surface.
//
// The `IDropTarget` header must stay first: OLE calls the vtable with the address of this whole
// structure as `this`, so the two are the same pointer.
//
// The object lives inside its surface rather than on its own. A window-scoped drop target has
// exactly the lifetime of the window, `RevokeDragDrop` releases OLE's reference before that
// window goes away, and an embedded object cannot outlive or be outlived by the surface whose
// events it routes. The reference count is kept because the interface contract has one, but
// reaching zero frees nothing: the surface owns the storage.
#[Swag.NoCopy]
internal struct SurfaceDropTarget
{
    lpVtbl:   maybe *IDropTargetVtbl     // Interface header OLE calls through; must stay first.
    refCount: ULONG      = 1             // OLE reference count; the surface holds one of them.
    surface:  maybe *Surface             // Surface the gesture is routed into.
    data:     DragData                   // Payload read once per gesture and reused until it ends.
    allowed:  DropEffect = None          // Effects the source published for the running gesture.
}

private var g_DropTargetVtbl: IDropTargetVtbl

// Whether OLE was started on this thread. Registering a drop target and starting an outgoing
// drag both need it, and the run loop of an application is a single thread.
private var g_OleStarted: bool

// The "PNG" clipboard format, which is what a browser drags an image out as.
private var g_PngDragFormat: UINT

// The two registered formats a file with no path travels through: the group descriptor names
// them, and one `FileContents` medium per index carries the bytes.
private var g_FileDescriptorFormat: UINT
private var g_FileContentsFormat:   UINT

private func startOle()
{
    if g_OleStarted
    {
        return
    }

    g_OleStarted = true
    discard OleInitialize(null)
}

// The shell object that draws the picture being dragged, seen from both sides of a gesture.
//
// It is created on the first drag and both of its interfaces are held for the life of the process:
// creating it is a COM activation, so a process that never drags never pays for one, and a target
// asks for its half on every pointer move of every gesture. A machine where it cannot be created
// simply drags with no picture, which is what happened before it existed.
private var g_DropTargetHelper: maybe *IDropTargetHelper
private var g_DragSourceHelper: maybe *IDragSourceHelper
private var g_DragHelperTried:  bool

private func loadDragHelper()
{
    if g_DragHelperTried
    {
        return
    }

    g_DragHelperTried = true
    startOle()

    var raw: LPVOID
    var clsid = CLSID_DragDropHelper
    var iid   = IID_IDropTargetHelper
    if CoCreateInstance(ref clsid, null, CLSCTX_INPROC_SERVER, ref iid, ref raw) != S_OK
    {
        return
    }

    g_DropTargetHelper = cast(*IDropTargetHelper, unwrap raw)

    let target = unwrap g_DropTargetHelper
    var srcRaw: LPVOID
    var srcIid = IID_IDragSourceHelper
    if target.lpVtbl.QueryInterface(target, ref srcIid, ref srcRaw) == S_OK
    {
        g_DragSourceHelper = cast(*IDragSourceHelper, unwrap srcRaw)
    }
}

// Returns the half of the drag helper that draws the picture over a window being dragged over.
//
// Answers `null` when no native window backs the surface, which is what a headless test is: the
// helper paints on the desktop, and there is no desktop under it.
private func dropTargetHelper(surface: *Surface)->maybe *IDropTargetHelper
{
    if not surface.hWnd
    {
        return null
    }

    loadDragHelper()
    return g_DropTargetHelper
}

// Returns the half of the drag helper that gives the gesture its picture in the first place.
private func dragSourceHelper()->maybe *IDragSourceHelper
{
    loadDragHelper()
    return g_DragSourceHelper
}

// Converts the key state OLE reports into the modifiers a GUI event carries.
private func toKeyModifiers(grfKeyState: DWORD)->Input.KeyModifiers
{
    var result: #returntype
    if grfKeyState & MK_SHIFT
    {
        result |= .Shift
    }

    if grfKeyState & MK_CONTROL
    {
        result |= .Control
    }

    if grfKeyState & MK_ALT
    {
        result |= .Alt
    }

    return result
}

// Converts an effect set between the one OLE speaks and [[Gui.DropEffect]], in both directions.
private func toDropEffect(value: DWORD)->DropEffect
{
    var result: #returntype
    if value & DROPEFFECT_COPY
    {
        result |= .Copy
    }

    if value & DROPEFFECT_MOVE
    {
        result |= .Move
    }

    if value & DROPEFFECT_LINK
    {
        result |= .Link
    }

    return result
}

private func fromDropEffect(value: DropEffect)->DWORD
{
    var result = DROPEFFECT_NONE
    if value.has(.Copy)
    {
        result |= DROPEFFECT_COPY
    }

    if value.has(.Move)
    {
        result |= DROPEFFECT_MOVE
    }

    if value.has(.Link)
    {
        result |= DROPEFFECT_LINK
    }

    return result
}

// Asks the source for one clipboard format through `tymed`, and reports whether it produced it.
//
// The caller owns the medium from here and has to release it. `index` selects one item inside a
// format that carries several, and is `-1` for every format that carries one thing.
private func requestMedium(dataObj: *IDataObject, format: u32, tymed: u32, index: s32, med: *STGMEDIUM)->bool
{
    var fmt: FORMATETC
    fmt.cfFormat = cast(CLIPFORMAT, format)
    fmt.dwAspect = DVASPECT_CONTENT
    fmt.lindex   = index
    fmt.tymed    = tymed

    return dataObj.lpVtbl.GetData(dataObj, ref fmt, med) == S_OK
}

// Reads a stream from its start to its end into `dest`.
//
// The position a source hands the stream at is not part of the contract, so it is rewound first;
// a stream that refuses to seek is read from wherever it stands, which is the best that can be
// done with it.
private func readStream(stream: *IStream, dest: *Array!{u8})
{
    discard stream.lpVtbl.Seek(stream, 0, STREAM_SEEK_SET, null)

    var chunk: [16384] u8
    for
    {
        var read: ULONG
        let hr = stream.lpVtbl.Read(stream, cast([*] void, ref chunk[0]), chunk.count, ref read)
        if hr != S_OK and hr != S_FALSE
        {
            return
        }

        if not read
        {
            return
        }

        dest.add(Swag.makeSlice(cast([*] const u8, ref chunk[0]), cast(u64, read)))
    }
}

// Returns the payload of `format` as raw bytes, or an empty array when the source offers none.
//
// Both mediums are asked for at once, because a format published solely as a stream — which is
// how some browsers hand over a large image, and how every source of a file with no path hands
// over its content — would otherwise read as nothing on offer.
private func readFormat(dataObj: *IDataObject, format: u32, index: s32 = -1)->Array!{u8}
{
    var result: #returntype

    var med: STGMEDIUM
    if not requestMedium(dataObj, format, TYMED_HGLOBAL | TYMED_ISTREAM, index, ref med)
    {
        return result
    }

    defer ReleaseStgMedium(ref med)

    if med.tymed == TYMED_ISTREAM
    {
        if med.pstm
        {
            readStream(med.pstm, ref result)
        }

        return result
    }

    let size = GlobalSize(med.hGlobal)
    if not size
    {
        return result
    }

    let buf = cast(maybe [*] u8, GlobalLock(med.hGlobal))
    if not buf
    {
        return result
    }

    defer discard GlobalUnlock(med.hGlobal)

    result.add(Swag.makeSlice(buf, size))
    return result
}

// Reads the files a source carries by content rather than by path.
//
// `withContents` says whether to ask for the bytes as well as the names. A gesture merely hovering
// a window asks for the names alone: making a mail client produce an attachment on every mouse
// move is exactly what deferred rendering exists to avoid, on both sides of the gesture.
private func readFileContents(obj: *IDataObject, data: *DragData, withContents: bool)
{
    if not g_FileDescriptorFormat or not g_FileContentsFormat
    {
        return
    }

    let block = readFormat(obj, g_FileDescriptorFormat)
    if block.count < #sizeof(UINT)
    {
        return
    }

    let count = cast(u64, deref cast(*const UINT, block.storage()))
    if not count or #sizeof(UINT) + count * #sizeof(FILEDESCRIPTORW) > block.count
    {
        return
    }

    let descriptors = cast([*] const FILEDESCRIPTORW, (block.storage() + #sizeof(UINT)))
    for i in count
    {
        let name = cast([*] const u16, ref descriptors[i].cFileName[0])

        var bytes: Array!{u8}
        if withContents
        {
            bytes = readFormat(obj, g_FileContentsFormat, cast(s32, i))
        }

        data.addContent(Utf8.fromUtf16(Swag.makeSlice(name, Utf16.lengthUntilZero(descriptors[i].cFileName))), bytes.toSlice())
    }
}

// Reads every format the GUI understands out of a native drag, once per gesture.
//
// `withContents` is what separates a gesture hovering a window from one released on it: only the
// second asks a source to produce the content of a file it holds in memory.
private func readDragData(dataObj: maybe *IDataObject, data: *DragData, withContents: bool)
{
    data.clear()
    if not dataObj
    {
        return
    }

    // Files. The medium is a DROPFILES block, which is exactly what the shell drag helpers read.
    scope(Files)
    {
        var med: STGMEDIUM
        if not requestMedium(dataObj, CF_HDROP, TYMED_HGLOBAL, -1, ref med)
        {
            break to Files
        }

        defer ReleaseStgMedium(ref med)

        let hDrop = cast(HDROP, med.hGlobal)
        let count = DragQueryFileW(hDrop, Swag.U32.Max, null, 0)

        var buf: Array!{u16}
        for i in count
        {
            let len = DragQueryFileW(hDrop, i, null, 0)
            if not len
            {
                continue
            }

            buf.resize(len + 1)
            discard DragQueryFileW(hDrop, i, buf.buffer, len + 1)
            data.addFile(Utf8.fromUtf16(Swag.makeSlice(buf.storage(), cast(u64, len))))
        }
    }

    // Files the source holds in memory, which is what an attachment dragged out of a mail client
    // is: it has a name and it has bytes, and nothing on disk holds it. Some shell sources also
    // advertise this deferred representation for a file that already has a path. Prefer the path
    // in that case: asking for FILECONTENTS can otherwise copy a multi-gigabyte local file into
    // the drop payload before the target receives its event.
    if not data.hasFiles()
    {
        readFileContents(dataObj, data, withContents)
    }

    // Text, preferring the Unicode form the way the clipboard does.
    scope(Text)
    {
        let utf16 = readFormat(dataObj, CF_UNICODETEXT)
        if utf16.count >= 2
        {
            data.setText(NativeText.decodeUnicode(utf16.toSlice()))
            break to Text
        }

        let ansi = readFormat(dataObj, CF_TEXT)
        if not ansi.isEmpty()
        {
            data.setText(NativeText.decodeAnsi(ansi.toSlice()))
        }
    }

    // Image. A browser drags PNG bytes and the desktop drags a DIB.
    scope(Image)
    {
        if g_PngDragFormat
        {
            let png = readFormat(dataObj, g_PngDragFormat)
            if not png.isEmpty()
            {
                data.setImage("drag.png", png.toSlice(), func(_: string, bytes: [..] const u8)->Pixel.Image fail => try Pixel.Png.decode(bytes))
                break to Image
            }
        }

        let dib = readFormat(dataObj, CF_DIB)
        if not dib.isEmpty()
        {
            data.setImage("drag.bmp", dib.toSlice(), func(_: string, bytes: [..] const u8)->Pixel.Image fail => try Pixel.Bmp.decode(bytes))
        }
    }
}

private func dropTargetOf(itf: *IDropTarget)->*SurfaceDropTarget => cast(*SurfaceDropTarget, cast(*void, itf))

#[Swag.CallingConvention(.C)]
private func comQueryInterface(itf: *IDropTarget, riid: *const GUID, ppv: *LPVOID)->HRESULT
{
    deref ppv = null
    if not isEqualGuid(deref riid, IID_IUnknown) and not isEqualGuid(deref riid, IID_IDropTarget)
    {
        return E_NOINTERFACE
    }

    let target = dropTargetOf(itf)
    target.refCount += 1
    deref ppv       = cast([*] void, itf)
    return S_OK
}

#[Swag.CallingConvention(.C)]
private func comAddRef(itf: *IDropTarget)->ULONG
{
    let target = dropTargetOf(itf)
    target.refCount += 1
    return target.refCount
}

// Reaching zero frees nothing: the object is a member of the surface that registered it.
#[Swag.CallingConvention(.C)]
private func comRelease(itf: *IDropTarget)->ULONG
{
    let target = dropTargetOf(itf)
    if target.refCount
    {
        target.refCount -= 1
    }

    return target.refCount
}

#[Swag.CallingConvention(.C)]
private func comDragEnter(itf: *IDropTarget, dataObj: maybe *IDataObject, grfKeyState: DWORD, pt: POINTL, pdwEffect: *DWORD)->HRESULT
{
    let target = dropTargetOf(itf)
    readDragData(dataObj, ref target.data, false)
    target.allowed = toDropEffect(deref pdwEffect)

    let surface = unwrap target.surface
    let effect  = surface.app.dragUpdate(surface, Math.Point{pt.x, pt.y}, ref target.data, target.allowed, toKeyModifiers(grfKeyState))
    deref pdwEffect = fromDropEffect(effect)

    let helper = dropTargetHelper(surface)
    if helper
    {
        var cursor = POINT{pt.x, pt.y}
        discard helper.lpVtbl.DragEnter(helper, surface.hWnd, dataObj, ref cursor, deref pdwEffect)
    }

    return S_OK
}

#[Swag.CallingConvention(.C)]
private func comDragOver(itf: *IDropTarget, grfKeyState: DWORD, pt: POINTL, pdwEffect: *DWORD)->HRESULT
{
    let target = dropTargetOf(itf)
    target.allowed = toDropEffect(deref pdwEffect)

    let surface = unwrap target.surface
    let effect  = surface.app.dragUpdate(surface, Math.Point{pt.x, pt.y}, ref target.data, target.allowed, toKeyModifiers(grfKeyState))
    deref pdwEffect = fromDropEffect(effect)

    let helper = dropTargetHelper(surface)
    if helper
    {
        var cursor = POINT{pt.x, pt.y}
        discard helper.lpVtbl.DragOver(helper, ref cursor, deref pdwEffect)
    }

    return S_OK
}

#[Swag.CallingConvention(.C)]
private func comDragLeave(itf: *IDropTarget)->HRESULT
{
    let target  = dropTargetOf(itf)
    let surface = unwrap target.surface
    surface.app.dragLeave(ref target.data)
    target.data.clear()

    let helper = dropTargetHelper(surface)
    if helper
    {
        discard helper.lpVtbl.DragLeave(helper)
    }

    return S_OK
}

#[Swag.CallingConvention(.C)]
private func comDrop(itf: *IDropTarget, dataObj: maybe *IDataObject, grfKeyState: DWORD, pt: POINTL, pdwEffect: *DWORD)->HRESULT
{
    let target = dropTargetOf(itf)

    // The object handed to Drop is the authoritative one: a source may publish more on release
    // than it announced while hovering, and a source that produces on demand only produces here.
    readDragData(dataObj, ref target.data, true)
    target.allowed = toDropEffect(deref pdwEffect)

    let surface = unwrap target.surface
    let effect  = surface.app.dragDrop(surface, Math.Point{pt.x, pt.y}, ref target.data, target.allowed, toKeyModifiers(grfKeyState))
    deref pdwEffect = fromDropEffect(effect)
    target.data.clear()

    let helper = dropTargetHelper(surface)
    if helper
    {
        var cursor = POINT{pt.x, pt.y}
        discard helper.lpVtbl.Drop(helper, dataObj, ref cursor, deref pdwEffect)
    }

    return S_OK
}

// ---------------------------------------------------------------------------
// Outgoing: the three interfaces a source has to be, and the gesture that runs them.
// ---------------------------------------------------------------------------

// Describes one format the payload can produce through the mediums in `tymed`.
private func offeredFormat(format: u32, tymed: u32, index: s32 = -1)->FORMATETC
{
    var result: #returntype
    result.cfFormat = cast(CLIPFORMAT, format)
    result.dwAspect = DVASPECT_CONTENT
    result.lindex   = index
    result.tymed    = tymed
    return result
}

// Lists the formats the payload can produce, most specific first, because a target picks the
// first one it understands out of the enumeration.
private func offeredFormats(data: *DragData)->Array!{FORMATETC}
{
    var result: #returntype
    if data.hasFiles()
    {
        result.add(offeredFormat(CF_HDROP, TYMED_HGLOBAL))
    }

    // A file the payload carries itself: one descriptor block naming them all, then one content
    // medium per index. The shell reads the content as a stream, so that is what is offered first.
    if data.hasContents() and g_FileDescriptorFormat and g_FileContentsFormat
    {
        result.add(offeredFormat(g_FileDescriptorFormat, TYMED_HGLOBAL))
        for i in data.contents.count
        {
            result.add(offeredFormat(g_FileContentsFormat, TYMED_ISTREAM | TYMED_HGLOBAL, cast(s32, i)))
        }
    }

    if data.hasImage()
    {
        if g_PngDragFormat
        {
            result.add(offeredFormat(g_PngDragFormat, TYMED_HGLOBAL))
        }

        result.add(offeredFormat(CF_DIB, TYMED_HGLOBAL))
    }

    if data.hasText()
    {
        result.add(offeredFormat(CF_UNICODETEXT, TYMED_HGLOBAL))
        result.add(offeredFormat(CF_TEXT, TYMED_HGLOBAL))
    }

    return result
}

// Copies `bytes` into a movable block, which is what a `TYMED_HGLOBAL` medium transfers.
//
// Ownership goes to whoever receives the medium: the target releases it through
// `ReleaseStgMedium`, so nothing here frees it.
private func toGlobalBlock(bytes: [..] const u8)->HGLOBAL
{
    let hglob = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, bytes.count)
    if not hglob
    {
        return null
    }

    let buf = cast(maybe [*] u8, GlobalLock(hglob))
    if not buf
    {
        discard GlobalFree(hglob)
        return null
    }

    Memory.copy(buf, bytes.buffer, bytes.count)
    discard GlobalUnlock(hglob)
    return hglob
}

// Builds the DROPFILES block the shell reads a dropped file list out of: a fixed header, then
// every path as zero-terminated UTF-16, then one more zero to end the list.
internal func buildHDrop(files: [..] const String)->HGLOBAL
{
    var chars = 1_u64
    for ref f in files
    {
        chars += cast(u64, Utf16.fromUtf8(f.toString()).count) + 1
    }

    let size  = cast(u64, #sizeof(DROPFILES)) + chars * 2
    let hglob = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, size)
    if not hglob
    {
        return null
    }

    let base = cast(maybe [*] u8, GlobalLock(hglob))
    if not base
    {
        discard GlobalFree(hglob)
        return null
    }

    let header = cast(*DROPFILES, base)
    header.pFiles = #sizeof(DROPFILES)
    header.fWide  = TRUE

    var cursor = cast([*] u16, (base + #sizeof(DROPFILES)))
    for ref f in files
    {
        let wide = Utf16.fromUtf8(f.toString())
        Memory.copy(cursor, wide.storage(), wide.count * 2)
        cursor       += wide.count
        deref cursor = 0
        cursor       += 1
    }

    deref cursor = 0
    discard GlobalUnlock(hglob)
    return hglob
}

// Builds the device-independent bitmap every picture consumer understands: the bitmap header
// followed by the rows, with no file header, which is what `CF_DIB` is defined as.
private func buildDib(data: *DragData)->HGLOBAL
{
    let image = data.image()
    if not image
    {
        return null
    }

    let bytes = catch Bmp.encodeToBytes(deref image, Bmp.EncodeOptions{fileHeader: false}) { return null }
    return toGlobalBlock(bytes.toSlice())
}

// Builds the block naming every file the payload carries itself: a count, then one fixed-size
// descriptor per file.
//
// A size is declared only for a file whose content is already in hand. Asking a producer for its
// bytes here would defeat the whole point of deferring them, and a descriptor with no declared
// size is what every source of a generated file publishes.
private func buildFileGroupDescriptor(data: *DragData)->HGLOBAL
{
    let count = data.contents.count
    let size  = cast(u64, #sizeof(UINT)) + count * #sizeof(FILEDESCRIPTORW)
    let hglob = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, size)
    if not hglob
    {
        return null
    }

    let base = cast(maybe [*] u8, GlobalLock(hglob))
    if not base
    {
        discard GlobalFree(hglob)
        return null
    }

    deref cast(*UINT, base) = cast(UINT, count)

    let descriptors = cast([*] FILEDESCRIPTORW, (base + #sizeof(UINT)))
    for i in count
    {
        let item = ref data.contents[i]
        let wide = Utf16.fromUtf8(item.name.toString())
        let kept = Math.min(wide.count, cast(u64, MAX_PATH) - 1)

        let entry = ref descriptors[i]
        entry.dwFlags = FD_UNICODE | FD_PROGRESSUI
        Memory.copy(ref entry.cFileName[0], wide.storage(), kept * 2)

        if item.isReady()
        {
            entry.dwFlags       |= FD_FILESIZE
            entry.nFileSizeLow  = cast(DWORD, (item.bytes.count & 0xFFFFFFFF))
            entry.nFileSizeHigh = cast(DWORD, (item.bytes.count >> 32))
        }
    }

    discard GlobalUnlock(hglob)
    return hglob
}

private func buildUnicodeText(data: *DragData)->HGLOBAL
{
    let wide  = Utf16.fromUtf8(data.text.toString())
    let hglob = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, (wide.count + 1) * 2)
    if not hglob
    {
        return null
    }

    let buf = cast(maybe [*] u16, GlobalLock(hglob))
    if not buf
    {
        discard GlobalFree(hglob)
        return null
    }

    Memory.copy(buf, wide.storage(), wide.count * 2)
    buf[wide.count] = 0
    discard GlobalUnlock(hglob)
    return hglob
}

// One format a caller handed the data object rather than read out of it.
//
// The drag-image helper is the reason this exists: it publishes the picture it is going to draw
// by calling `SetData` on the source object, and refuses to initialize when that fails.
internal struct DragStoredFormat
{
    format: FORMATETC     // What was set, including the medium it was set through.
    medium: STGMEDIUM     // The value, owned by this object until it is released.
}

// The data object of one outgoing drag. Its payload is borrowed from the caller of
// [[Gui.Wnd.startDrag]], which blocks for the whole gesture.
#[Swag.NoCopy]
internal struct DragDataObject
{
    lpVtbl:   maybe *IDataObjectVtbl       // Interface header OLE calls through; must stay first.
    refCount: ULONG = 1                    // Reference count; the session owns the storage.
    data:     maybe *DragData              // Payload the formats below are produced from.
    formats:  Array!{FORMATETC}            // What this object can produce, and through which medium.
    stored:   Array!{DragStoredFormat}     // What was handed to it through `SetData`.
}

internal impl DragDataObject
{
    // Releases every medium handed over through `SetData`.
    //
    // Nothing else owns them: `SetData` is called with `fRelease` set, which transfers the medium
    // to this object, and the gesture is over by the time this runs.
    mtd opDrop()
    {
        for ref s in .stored
        {
            ReleaseStgMedium(ref s.medium)
        }
    }
}

// The format enumeration a target walks to find out what is on offer.
//
// This one IS heap-allocated, and its count is real: `EnumFormatEtc` hands a reference to the
// caller and `Clone` hands out more, so the object outlives the call that made it.
#[Swag.NoCopy]
internal struct DragFormatEnum
{
    lpVtbl:   maybe *IEnumFORMATETCVtbl     // Interface header OLE calls through; must stay first.
    refCount: ULONG = 1                     // Reference count; reaching zero releases the object.
    formats:  Array!{FORMATETC}             // Snapshot of what the data object offers.
    index:    u64                           // Next entry the enumeration returns.
}

// The source side of the gesture: what tells OLE to keep going, drop, or give up, and what keeps
// the application drawing while the desktop owns the loop.
#[Swag.NoCopy]
internal struct DragDropSource
{
    lpVtbl:   maybe *IDropSourceVtbl     // Interface header OLE calls through; must stay first.
    refCount: ULONG = 1                  // Reference count; the session owns the storage.
    app:      maybe *Application         // Application to keep painting for the length of the gesture.
    buttons:  DragButtons                // Mouse buttons seen since the gesture started.
}

// One outgoing drag, alive for exactly the call that runs it.
//
// The data object and the drop source are members rather than allocations: `DoDragDrop` blocks
// until the gesture ends, so the frame that started it outlives every callback OLE makes, and a
// reference count reaching zero has nothing to release.
#[Swag.NoCopy]
internal struct DragSession
{
    dataObj: DragDataObject     // What the target reads the payload out of.
    dropSrc: DragDropSource     // What answers the keyboard and the mouse buttons.
}

private var g_DataObjectVtbl: IDataObjectVtbl
private var g_FormatEnumVtbl: IEnumFORMATETCVtbl
private var g_DropSourceVtbl: IDropSourceVtbl

// Selects the outgoing direction of a format enumeration.
private const DATADIR_GET = 1_u32

private func dataObjectOf(itf: *IDataObject)->*DragDataObject    => cast(*DragDataObject, cast(*void, itf))
private func formatEnumOf(itf: *IEnumFORMATETC)->*DragFormatEnum => cast(*DragFormatEnum, cast(*void, itf))
private func dropSourceOf(itf: *IDropSource)->*DragDropSource    => cast(*DragDropSource, cast(*void, itf))

#[Swag.CallingConvention(.C)]
private func srcQueryInterface(itf: *IDataObject, riid: *const GUID, ppv: *LPVOID)->HRESULT
{
    deref ppv = null
    if not isEqualGuid(deref riid, IID_IUnknown) and not isEqualGuid(deref riid, IID_IDataObject)
    {
        return E_NOINTERFACE
    }

    dataObjectOf(itf).refCount += 1
    deref ppv = cast([*] void, itf)
    return S_OK
}

#[Swag.CallingConvention(.C)]
private func srcAddRef(itf: *IDataObject)->ULONG
{
    let obj = dataObjectOf(itf)
    obj.refCount += 1
    return obj.refCount
}

// Reaching zero frees nothing: the object is a member of the session that runs the gesture.
#[Swag.CallingConvention(.C)]
private func srcRelease(itf: *IDataObject)->ULONG
{
    let obj = dataObjectOf(itf)
    if obj.refCount
    {
        obj.refCount -= 1
    }

    return obj.refCount
}

// Returns the index of the object's own entry that answers `fmt`, or `-1` when none does.
//
// An entry that carries one thing is matched whatever index the caller asked for, because `-1`
// means "the whole of it" and a target is free to spell that as an index. An entry that is one
// item inside a multi-item format has to be named exactly, or a request for the second file
// would answer the first.
private func srcOfferedIndex(obj: *DragDataObject, fmt: *const FORMATETC)->s64
{
    if fmt.dwAspect != DVASPECT_CONTENT
    {
        return -1
    }

    for ref f, i in obj.formats
    {
        if f.cfFormat != fmt.cfFormat or not (fmt.tymed & f.tymed)
        {
            continue
        }

        if f.lindex != -1 and f.lindex != fmt.lindex
        {
            continue
        }

        return cast(s64, i)
    }

    return -1
}

// Returns the index of the format handed over through `SetData` that answers `fmt`, or `-1` when none does.
private func srcStoredIndex(obj: *DragDataObject, fmt: *const FORMATETC)->s64
{
    for ref s, i in obj.stored
    {
        if s.format.cfFormat != fmt.cfFormat or s.format.lindex != fmt.lindex
        {
            continue
        }

        if s.format.dwAspect != fmt.dwAspect or not (fmt.tymed & s.medium.tymed)
        {
            continue
        }

        return cast(s64, i)
    }

    return -1
}

#[Swag.CallingConvention(.C)]
private func srcQueryGetData(itf: *IDataObject, fmt: *const FORMATETC)->HRESULT
{
    let obj = dataObjectOf(itf)
    if srcOfferedIndex(obj, fmt) < 0 and srcStoredIndex(obj, fmt) < 0
    {
        return DV_E_FORMATETC
    }

    return S_OK
}

// Hands out a copy of a format that was set on this object rather than produced by it.
//
// Only a memory block is duplicated. Everything the drag-image helper stores is one, and a
// medium of any other shape would need its own ownership rule to be handed out safely.
private func srcGetStored(obj: *DragDataObject, entry: s64, med: *STGMEDIUM)->HRESULT
{
    let source = ref obj.stored[cast(u64, entry)].medium
    if source.tymed != TYMED_HGLOBAL
    {
        return DV_E_TYMED
    }

    let size = GlobalSize(source.hGlobal)
    let buf  = cast(maybe [*] u8, GlobalLock(source.hGlobal))
    if not buf
    {
        return E_OUTOFMEMORY
    }

    defer discard GlobalUnlock(source.hGlobal)

    let hglob = toGlobalBlock(Swag.makeSlice(cast([*] const u8, buf), size))
    if not hglob
    {
        return E_OUTOFMEMORY
    }

    med.tymed          = TYMED_HGLOBAL
    med.hGlobal        = hglob
    med.pUnkForRelease = null
    return S_OK
}

#[Swag.CallingConvention(.C)]
private func srcGetData(itf: *IDataObject, fmt: *const FORMATETC, med: *STGMEDIUM)->HRESULT
{
    let obj    = dataObjectOf(itf)
    let stored = srcStoredIndex(obj, fmt)
    if stored >= 0
    {
        return srcGetStored(obj, stored, med)
    }

    let entry = srcOfferedIndex(obj, fmt)
    if entry < 0
    {
        return DV_E_FORMATETC
    }

    let data   = unwrap obj.data
    var hglob  = cast(HGLOBAL, null)
    let format = cast(u32, fmt.cfFormat)

    if format == CF_HDROP
    {
        hglob = buildHDrop(data.files.toSlice())
    }
    else if format == CF_DIB
    {
        hglob = buildDib(data)
    }
    else if format == CF_UNICODETEXT
    {
        hglob = buildUnicodeText(data)
    }
    else if format == CF_TEXT
    {
        let ansi = NativeText.encodeAnsi(data.text.toString())
        if not ansi.isEmpty()
        {
            hglob = toGlobalBlock(ansi.toSlice())
        }
    }
    else if g_PngDragFormat and format == g_PngDragFormat
    {
        hglob = toGlobalBlock(data.encodedImage())
    }
    else if g_FileDescriptorFormat and format == g_FileDescriptorFormat
    {
        hglob = buildFileGroupDescriptor(data)
    }
    else if g_FileContentsFormat and format == g_FileContentsFormat
    {
        hglob = toGlobalBlock(data.contentData(cast(u64, fmt.lindex)))
    }

    if not hglob
    {
        return E_OUTOFMEMORY
    }

    // A stream is what the shell reads a file with no path through, and the block becomes the
    // stream's: releasing the medium frees both.
    if (fmt.tymed & TYMED_ISTREAM) and (obj.formats[cast(u64, entry)].tymed & TYMED_ISTREAM)
    {
        var raw: LPVOID
        if CreateStreamOnHGlobal(hglob, TRUE, ref raw) != S_OK
        {
            discard GlobalFree(hglob)
            return E_OUTOFMEMORY
        }

        med.tymed = TYMED_ISTREAM
        med.pstm  = cast(*IStream, unwrap raw)
        med.pUnkForRelease = null
        return S_OK
    }

    med.tymed          = TYMED_HGLOBAL
    med.hGlobal        = hglob
    med.pUnkForRelease = null
    return S_OK
}

#[Swag.CallingConvention(.C)]
private func srcGetDataHere(_: *IDataObject, _: *const FORMATETC, _: *STGMEDIUM)->HRESULT
{
    return E_NOTIMPL
}

#[Swag.CallingConvention(.C)]
private func srcGetCanonicalFormatEtc(_: *IDataObject, _: *const FORMATETC, fmtOut: *FORMATETC)->HRESULT
{
    fmtOut.ptd = null
    return DATA_S_SAMEFORMATETC
}

// Takes a format a caller wants this object to carry alongside what it produces itself.
//
// The drag-image helper is the only caller in practice, and it hands the medium over rather than
// lending it, which is the `fRelease` case. Lending would mean copying a medium of any shape, so
// that case is refused instead of half-supported.
#[Swag.CallingConvention(.C)]
private func srcSetData(itf: *IDataObject, fmt: *const FORMATETC, med: *STGMEDIUM, release: BOOL)->HRESULT
{
    if not release
    {
        return E_NOTIMPL
    }

    let obj = dataObjectOf(itf)

    // Setting a format twice replaces it, so the helper can change its mind about the picture.
    let already = srcStoredIndex(obj, fmt)
    if already >= 0
    {
        let slot = ref obj.stored[cast(u64, already)]
        ReleaseStgMedium(ref slot.medium)
        slot.medium = deref med
        return S_OK
    }

    obj.stored.add({format: deref fmt, medium: deref med})
    return S_OK
}

#[Swag.CallingConvention(.C)]
private func srcEnumFormatEtc(itf: *IDataObject, direction: DWORD, ppenum: *LPVOID)->HRESULT
{
    deref ppenum = null
    if direction != DATADIR_GET
    {
        return E_NOTIMPL
    }

    // What was set on the object is part of what it offers: a target walking the enumeration has
    // to find the drag picture there too, not only through a request that names it.
    let obj = dataObjectOf(itf)
    let res = Memory.new!{DragFormatEnum}()
    res.lpVtbl  = ref g_FormatEnumVtbl
    res.formats = obj.formats
    for ref s in obj.stored
    {
        res.formats.add(s.format)
    }

    deref ppenum = cast([*] void, res)
    return S_OK
}

#[Swag.CallingConvention(.C)]
private func srcDAdvise(_: *IDataObject, _: *const FORMATETC, _: DWORD, _: maybe *void, _: *DWORD)->HRESULT
{
    return OLE_E_ADVISENOTSUPPORTED
}

#[Swag.CallingConvention(.C)]
private func srcDUnadvise(_: *IDataObject, _: DWORD)->HRESULT
{
    return OLE_E_ADVISENOTSUPPORTED
}

#[Swag.CallingConvention(.C)]
private func srcEnumDAdvise(_: *IDataObject, ppenum: *LPVOID)->HRESULT
{
    deref ppenum = null
    return OLE_E_ADVISENOTSUPPORTED
}

#[Swag.CallingConvention(.C)]
private func enumQueryInterface(itf: *IEnumFORMATETC, riid: *const GUID, ppv: *LPVOID)->HRESULT
{
    deref ppv = null
    if not isEqualGuid(deref riid, IID_IUnknown) and not isEqualGuid(deref riid, IID_IEnumFORMATETC)
    {
        return E_NOINTERFACE
    }

    formatEnumOf(itf).refCount += 1
    deref ppv = cast([*] void, itf)
    return S_OK
}

#[Swag.CallingConvention(.C)]
private func enumAddRef(itf: *IEnumFORMATETC)->ULONG
{
    let obj = formatEnumOf(itf)
    obj.refCount += 1
    return obj.refCount
}

#[Swag.CallingConvention(.C)]
private func enumRelease(itf: *IEnumFORMATETC)->ULONG
{
    let obj = formatEnumOf(itf)
    if obj.refCount
    {
        obj.refCount -= 1
    }

    let left = obj.refCount
    if not left
    {
        Memory.delete(obj)
    }

    return left
}

#[Swag.CallingConvention(.C)]
private func enumNext(itf: *IEnumFORMATETC, count: ULONG, entries: *FORMATETC, fetched: maybe *ULONG)->HRESULT
{
    let obj  = formatEnumOf(itf)
    let dest = cast([*] FORMATETC, entries)
    var done = 0_u64
    while done < count and obj.index < obj.formats.count
    {
        dest[done]     = obj.formats[obj.index]
        dest[done].ptd = null
        obj.index      += 1
        done           += 1
    }

    if fetched
    {
        deref fetched = cast(ULONG, done)
    }

    return done == count ? S_OK : S_FALSE
}

#[Swag.CallingConvention(.C)]
private func enumSkip(itf: *IEnumFORMATETC, count: ULONG)->HRESULT
{
    let obj  = formatEnumOf(itf)
    let left = obj.formats.count - obj.index
    obj.index += Math.min(cast(u64, count), left)
    return count <= left ? S_OK : S_FALSE
}

#[Swag.CallingConvention(.C)]
private func enumReset(itf: *IEnumFORMATETC)->HRESULT
{
    formatEnumOf(itf).index = 0
    return S_OK
}

#[Swag.CallingConvention(.C)]
private func enumClone(itf: *IEnumFORMATETC, ppenum: *LPVOID)->HRESULT
{
    let obj = formatEnumOf(itf)
    let res = Memory.new!{DragFormatEnum}()
    res.lpVtbl   = ref g_FormatEnumVtbl
    res.formats  = obj.formats
    res.index    = obj.index
    deref ppenum = cast([*] void, res)
    return S_OK
}

#[Swag.CallingConvention(.C)]
private func dropSrcQueryInterface(itf: *IDropSource, riid: *const GUID, ppv: *LPVOID)->HRESULT
{
    deref ppv = null
    if not isEqualGuid(deref riid, IID_IUnknown) and not isEqualGuid(deref riid, IID_IDropSource)
    {
        return E_NOINTERFACE
    }

    dropSourceOf(itf).refCount += 1
    deref ppv = cast([*] void, itf)
    return S_OK
}

#[Swag.CallingConvention(.C)]
private func dropSrcAddRef(itf: *IDropSource)->ULONG
{
    let obj = dropSourceOf(itf)
    obj.refCount += 1
    return obj.refCount
}

// Reaching zero frees nothing: the object is a member of the session that runs the gesture.
#[Swag.CallingConvention(.C)]
private func dropSrcRelease(itf: *IDropSource)->ULONG
{
    let obj = dropSourceOf(itf)
    if obj.refCount
    {
        obj.refCount -= 1
    }

    return obj.refCount
}

// Escape and the other mouse button give up, releasing the button drops, and anything else keeps
// the gesture running.
#[Swag.CallingConvention(.C)]
private func dropSrcQueryContinueDrag(itf: *IDropSource, escapePressed: BOOL, grfKeyState: DWORD)->HRESULT
{
    if escapePressed
    {
        return DRAGDROP_S_CANCEL
    }

    switch dropSourceOf(itf).buttons.update((grfKeyState & MK_LBUTTON) != 0, (grfKeyState & MK_RBUTTON) != 0)
    {
    case .Continue: return S_OK
    case .Drop:     return DRAGDROP_S_DROP
    case .Cancel:   return DRAGDROP_S_CANCEL
    }
}

// The desktop draws the copy, move and refuse pointers; there is nothing better to say about the
// cursor. What this callback is really used for is the frame.
//
// `DoDragDrop` runs a modal loop of its own, so the application never reaches its own for the
// length of the gesture, and a source window that stops painting the moment a drag leaves it is
// what the user sees. This fires on every move; between two moves, the timer that
// [[Gui.Wnd.startDrag]] keeps on the source surface draws the frames.
//
// Only the clock advances here, and deliberately so: animations, timers and painting. Running a
// whole frame would dispatch input inside a loop that already owns the mouse and the keyboard, and
// would destroy windows the gesture is standing on. OLE delivers the drop-target callbacks from
// inside this same loop, so a highlight turns on, and it fades in as anywhere else.
#[Swag.CallingConvention(.C)]
private func dropSrcGiveFeedback(itf: *IDropSource, _: DWORD)->HRESULT
{
    dropSourceOf(itf).app?.runClockFrame()
    return DRAGDROP_S_USEDEFAULTCURSORS
}

// Longest side, in physical pixels, of the picture the desktop drags under the pointer.
//
// The gesture carries a thumbnail whatever the payload is: a full-resolution capture next to the
// cursor would hide what it is being dropped on, which is the one thing the user is looking at.
private const DragImageMaxSide = 160_s32

// Builds the picture the desktop drags under the pointer out of `image`.
//
// The section is 32-bit and top-down, with alpha already multiplied in, because the helper blends
// it against the desktop the way a layered window is blended. Ownership goes to the helper the
// moment `InitializeFromBitmap` succeeds, so nothing here deletes it on that path.
private func buildDragBitmap(image: *const Image)->struct { bmp: HBITMAP, width, height: s32 }
{
    var result: #returntype

    var img = deref image
    if not img.isValid()
    {
        return result
    }

    if img.width >= img.height and img.width > DragImageMaxSide
    {
        img.resize(DragImageMaxSide, 0, .CatmullRom)
    }
    else if img.height > img.width and img.height > DragImageMaxSide
    {
        img.resize(0, DragImageMaxSide, .CatmullRom)
    }

    with var info: BITMAPINFO
    {
        .bmiHeader.biSize        = #sizeof(BITMAPINFOHEADER)
        .bmiHeader.biWidth       = img.width
        .bmiHeader.biHeight      = -img.height
        .bmiHeader.biPlanes      = 1
        .bmiHeader.biBitCount    = 32
        .bmiHeader.biCompression = BI_RGB
    }

    var raw:        maybe *void
    var errOutcome: Swag.Error
    var bmp:        #decltype(expect CreateDIBSection(null, ref info, DIB_RGB_COLORS, ref raw, null, 0))
    catch { bmp = try CreateDIBSection(null, ref info, DIB_RGB_COLORS, ref raw, null, 0) } into errOutcome
    let err = errOutcome.value()
    if err != null or not bmp or not raw
    {
        return result
    }

    let dest = cast([*] u8, raw)
    for y in img.height
    {
        for x in img.width
        {
            let col = img.pixelColor(x, y)
            let at  = cast(u64, (y * img.width + x)) * 4
            dest[at + 0] = cast(u8, (cast(u32, col.b) * cast(u32, col.a) / 255))
            dest[at + 1] = cast(u8, (cast(u32, col.g) * cast(u32, col.a) / 255))
            dest[at + 2] = cast(u8, (cast(u32, col.r) * cast(u32, col.a) / 255))
            dest[at + 3] = col.a
        }
    }

    result.bmp    = bmp
    result.width  = img.width
    result.height = img.height
    return result
}

// Gives the gesture the picture the desktop drags under the pointer.
//
// The helper publishes what it is going to draw by calling `SetData` on the data object, which is
// why that object takes formats it did not produce. A machine or a payload that cannot provide a
// picture simply drags with an arrow, the way it did before this existed.
private func attachDragImage(dataObj: *IDataObject, image: *const Image)
{
    let helper = dragSourceHelper()
    if not helper
    {
        return
    }

    let picture = buildDragBitmap(image)
    if not picture.bmp
    {
        return
    }

    with var shape: SHDRAGIMAGE
    {
        .hbmpDragImage = picture.bmp
        .crColorKey    = CLR_NONE
        .sizeDragImage = SIZEL{picture.width, picture.height}
        .ptOffset      = POINT{picture.width / 2, picture.height / 2}
    }

    // The bitmap is the helper's from here, and only on the path where it took it.
    if helper.lpVtbl.InitializeFromBitmap(helper, ref shape, dataObj) != S_OK
    {
        catch DeleteObject(cast(HGDIOBJ, picture.bmp))
    }
}

internal impl DragSession
{
    // Wires both interfaces onto `data`, which has to outlive the gesture.
    mtd setup(data: *DragData, app: maybe *Application = null)
        where .dataObj keeps data
        where .dropSrc.app keeps app
    {
        .dataObj.lpVtbl   = ref g_DataObjectVtbl
        .dataObj.refCount = 1
        .dataObj.data     = data
        .dataObj.formats  = offeredFormats(data)

        .dropSrc.lpVtbl   = ref g_DropSourceVtbl
        .dropSrc.refCount = 1
        .dropSrc.app      = app
    }
}

impl Wnd
{
    // Carries `data` to whatever the pointer is released on, and returns what was done with it.
    //
    // This runs the gesture: it does not return until the user drops or gives up, because the
    // desktop owns the pointer for the whole of it. The payload is borrowed and has to outlive
    // the call, which a local of the calling frame does by construction. `allowed` is what the
    // target may choose from; the answer is the single effect it settled on, or `None` when the
    // drag was cancelled or refused.
    //
    // `picture` is what the desktop draws under the pointer for the length of the gesture, scaled
    // down to a thumbnail, and defaults to the image the payload carries. A drag with nothing
    // under the cursor but an arrow reads as a lesser gesture than the same drag out of a file
    // manager, so a source that carries no image of its own is worth handing one.
    //
    // One thing follows from the desktop running the loop: the button that started the drag comes
    // back up inside it, so a control tracking a press has to forget it here rather than waiting
    // for a release event that has already been consumed. The application keeps drawing, from the
    // feedback callback the same loop makes.
    //
    // Returns `None` at once when `data` offers nothing, or when the window has no native surface,
    // which is what a headless test gets.
    mtd startDrag(data: *DragData, allowed = DropEffect.Copy, picture: maybe *const Pixel.Image = null)->DropEffect
        where ends data.imageValue
    {
        let surface = .surface
        if not surface or not surface.app.usesNativeWindows()
        {
            return .None
        }

        if not data.hasFiles() and not data.hasContents() and not data.hasText() and not data.hasImage()
        {
            return .None
        }

        // The desktop takes the pointer for the duration; a capture still held here would
        // fight it for the mouse messages.
        if .app().mouseCapture() == me
        {
            .releaseMouse()
        }

        startOle()

        var session: DragSession
        session.setup(data, surface.app)

        let dataObj = cast(*IDataObject, cast(*void, ref session.dataObj))
        let shown: maybe *const Pixel.Image = picture orelse data.image()
        if shown
        {
            attachDragImage(dataObj, shown)
        }

        // Without it, animations and timers wait for the next move of the pointer.
        surface.enterDesktopLoop()
        defer .surface?.exitDesktopLoop()

        var effect = DROPEFFECT_NONE
        let result = DoDragDrop(dataObj, cast(*IDropSource, cast(*void, ref session.dropSrc)), fromDropEffect(allowed), ref effect)
        if result != DRAGDROP_S_DROP
        {
            return .None
        }

        return toDropEffect(effect)
    }

    // Reports whether the pointer has travelled far enough from where it was pressed to mean a drag.
    //
    // Both points are in logical coordinates of this window's surface. The distance is the one the
    // desktop is configured with, so a control does not invent a threshold of its own and a shaky
    // hand on a click does not start dragging.
    mtd const exceedsDragThreshold(origin, current: Math.Point)->bool
    {
        let scale = .surface ? .surface.dpiScale : 1.0
        let dx    = Math.abs(current.x - origin.x) * scale
        let dy    = Math.abs(current.y - origin.y) * scale
        return dx >= cast(f32, GetSystemMetrics(SM_CXDRAG)) or dy >= cast(f32, GetSystemMetrics(SM_CYDRAG))
    }
}

internal impl Surface
{
    // Makes the surface receive drags from Explorer and from other applications.
    //
    // Every surface is registered as it is created: a window that ignores drops answers `None`
    // through the regular event path, which is what shows the user the pointer refusing them.
    mtd registerDropTarget()
    {
        // The interface is wired whether or not a window backs it, so the COM entry points can
        // be driven directly by a test that has no desktop to drag over.
        let target = ref .dropTarget
        target.lpVtbl   = ref g_DropTargetVtbl
        target.surface  = me
        target.refCount = 1

        if not .app.usesNativeWindows() or not .hWnd or .dropTargetActive
        {
            return
        }

        startOle()
        if RegisterDragDrop(.hWnd, cast(*IDropTarget, cast(*void, target))) != S_OK
        {
            return
        }

        .dropTargetActive = true
    }

    // Stops the surface from receiving drags and releases the reference OLE holds.
    mtd revokeDropTarget()
    {
        if not .dropTargetActive
        {
            return
        }

        .dropTargetActive = false

        // A gesture in flight over a surface being destroyed would otherwise leave the
        // application pointing at a window that is going away. Nothing is told it was left:
        // the whole tree that would hear it is what is being taken down.
        if .app.dragEnterWnd and .app.dragEnterWnd.surface == me
        {
            .app.dragEnterWnd = null
        }

        if .hWnd
        {
            discard RevokeDragDrop(.hWnd)
        }

        .dropTarget.data.clear()
    }
}

#init
{
    g_DropTargetVtbl.QueryInterface = ref comQueryInterface
    g_DropTargetVtbl.AddRef         = ref comAddRef
    g_DropTargetVtbl.Release        = ref comRelease
    g_DropTargetVtbl.DragEnter      = ref comDragEnter
    g_DropTargetVtbl.DragOver       = ref comDragOver
    g_DropTargetVtbl.DragLeave      = ref comDragLeave
    g_DropTargetVtbl.Drop           = ref comDrop

    g_DataObjectVtbl.QueryInterface        = ref srcQueryInterface
    g_DataObjectVtbl.AddRef                = ref srcAddRef
    g_DataObjectVtbl.Release               = ref srcRelease
    g_DataObjectVtbl.GetData               = ref srcGetData
    g_DataObjectVtbl.GetDataHere           = ref srcGetDataHere
    g_DataObjectVtbl.QueryGetData          = ref srcQueryGetData
    g_DataObjectVtbl.GetCanonicalFormatEtc = ref srcGetCanonicalFormatEtc
    g_DataObjectVtbl.SetData               = ref srcSetData
    g_DataObjectVtbl.EnumFormatEtc         = ref srcEnumFormatEtc
    g_DataObjectVtbl.DAdvise               = ref srcDAdvise
    g_DataObjectVtbl.DUnadvise             = ref srcDUnadvise
    g_DataObjectVtbl.EnumDAdvise           = ref srcEnumDAdvise

    g_FormatEnumVtbl.QueryInterface = ref enumQueryInterface
    g_FormatEnumVtbl.AddRef         = ref enumAddRef
    g_FormatEnumVtbl.Release        = ref enumRelease
    g_FormatEnumVtbl.Next           = ref enumNext
    g_FormatEnumVtbl.Skip           = ref enumSkip
    g_FormatEnumVtbl.Reset          = ref enumReset
    g_FormatEnumVtbl.Clone          = ref enumClone

    g_DropSourceVtbl.QueryInterface    = ref dropSrcQueryInterface
    g_DropSourceVtbl.AddRef            = ref dropSrcAddRef
    g_DropSourceVtbl.Release           = ref dropSrcRelease
    g_DropSourceVtbl.QueryContinueDrag = ref dropSrcQueryContinueDrag
    g_DropSourceVtbl.GiveFeedback      = ref dropSrcGiveFeedback

    g_PngDragFormat        = catch RegisterClipboardFormatA(("PNG").buffer) orelse 0
    g_FileDescriptorFormat = catch RegisterClipboardFormatA(CFSTR_FILEDESCRIPTORW.buffer) orelse 0
    g_FileContentsFormat   = catch RegisterClipboardFormatA(CFSTR_FILECONTENTS.buffer) orelse 0
}
