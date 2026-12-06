#global if #os == Swag.TargetOs.Windows
#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Win32

// ---------------------------------------------------------------------------
// The two halves of the platform layer, driven against each other exactly as OLE
// drives them: the source's `IDataObject` handed to the target's `IDropTarget`,
// through the interface vtables, with real clipboard mediums in between.
//
// This is what proves the binding layout — FORMATETC, STGMEDIUM, POINTL passed by
// value — every format both sides claim to speak, and that a drop entering through
// the platform reaches the window under it. The hit test asks the surface OLE called
// rather than the desktop, so it works with no desktop under it, which is exactly why
// a drag from Explorer used to answer `None` everywhere: the topmost window at the
// pointer is the shell's drag image, not ours.
// ---------------------------------------------------------------------------

// Builds a source object over `data`, the way `startDrag` does.
internal func testDragSource(session: *DragSession, data: *DragData)->*IDataObject
{
    session.setup(data)
    return cast(*IDataObject, cast(*void, ref session.dataObj))
}

// Hands `source` to the surface's own drop target and returns the payload it read back.
internal func testRoundTrip(host: *Testing.HeadlessHost, source: *IDataObject)->*DragData
{
    host.surface.registerDropTarget()
    let target = cast(*IDropTarget, cast(*void, ref host.surface.dropTarget))

    var effect = DROPEFFECT_COPY
    let dragEnterResult = target.lpVtbl.DragEnter(target, source, 0, {60, 60}, ref effect)
    Swag.require(dragEnterResult == S_OK)
    return ref host.surface.dropTarget.data
}

// Drops `source` on the surface's own drop target.
//
// This is the release rather than the hover: the phase that asks a source to produce what it only
// holds in memory. Nothing is handed back, because nothing survives: the platform clears the
// payload as soon as the drop is delivered, so a target reads it from inside its own event or not
// at all.
internal func testRoundTripDrop(host: *Testing.HeadlessHost, source: *IDataObject)
{
    host.surface.registerDropTarget()
    let target = cast(*IDropTarget, cast(*void, ref host.surface.dropTarget))

    var effect     = DROPEFFECT_COPY
    let dropResult = target.lpVtbl.Drop(target, source, 0, {60, 60}, ref effect)
    Swag.require(dropResult == S_OK)
}

// Copies `text` into a movable block, which is what a `TYMED_HGLOBAL` medium transfers.
internal func testGlobalBlock(text: string)->HGLOBAL
{
    let size  = cast(u64, text.count)
    let hglob = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, size)
    let buf   = cast([*] u8, unwrap GlobalLock(hglob))
    Memory.copy(buf, text.buffer, size)
    discard GlobalUnlock(hglob)
    return hglob
}

// A source that publishes everything it has solely as a stream.
//
// The inner object produces the memory block and this one wraps it, refusing `TYMED_HGLOBAL`
// outright. That is the shape of a browser handing over a large image, and the shape the reader
// used to come away from with nothing.
#[Swag.NoCopy]
internal struct StreamOnlySource
{
    lpVtbl: maybe *IDataObjectVtbl     // Interface header OLE calls through; must stay first.
    inner:  maybe *DragDataObject      // Object the blocks are produced by.
}

var g_StreamOnlyVtbl: IDataObjectVtbl

internal impl StreamOnlySource
{
    mtd setup(inner: *DragDataObject)
    {
        .lpVtbl = ref g_StreamOnlyVtbl
        .inner  = inner
    }
}

func streamOnlyOf(itf: *IDataObject)->*StreamOnlySource => cast(*StreamOnlySource, cast(*void, itf))

#[Swag.CallingConvention(.C)]
func streamOnlyQueryInterface(itf: *IDataObject, _: *const GUID, ppv: *LPVOID)->HRESULT
{
    deref ppv = cast([*] void, itf)
    return S_OK
}

#[Swag.CallingConvention(.C)]
func streamOnlyAddRef(_: *IDataObject)->ULONG
{
    return 1
}

#[Swag.CallingConvention(.C)]
func streamOnlyRelease(_: *IDataObject)->ULONG
{
    return 1
}

#[Swag.CallingConvention(.C)]
func streamOnlyQueryGetData(itf: *IDataObject, fmt: *const FORMATETC)->HRESULT
{
    if not (fmt.tymed & TYMED_ISTREAM)
    {
        return DV_E_TYMED
    }

    let inner = cast(*IDataObject, cast(*void, unwrap streamOnlyOf(itf).inner))
    var ask   = deref fmt
    ask.tymed = TYMED_HGLOBAL
    return inner.lpVtbl.QueryGetData(inner, ref ask)
}

#[Swag.CallingConvention(.C)]
func streamOnlyGetData(itf: *IDataObject, fmt: *const FORMATETC, med: *STGMEDIUM)->HRESULT
{
    if not (fmt.tymed & TYMED_ISTREAM)
    {
        return DV_E_TYMED
    }

    let inner = cast(*IDataObject, cast(*void, unwrap streamOnlyOf(itf).inner))
    var ask   = deref fmt
    ask.tymed = TYMED_HGLOBAL

    var block: STGMEDIUM
    if inner.lpVtbl.GetData(inner, ref ask, ref block) != S_OK
    {
        return DV_E_FORMATETC
    }

    var raw: LPVOID
    if CreateStreamOnHGlobal(block.hGlobal, TRUE, ref raw) != S_OK
    {
        ReleaseStgMedium(ref block)
        return E_OUTOFMEMORY
    }

    med.tymed = TYMED_ISTREAM
    med.pstm  = cast(*IStream, unwrap raw)
    med.pUnkForRelease = null
    return S_OK
}

#[Swag.CallingConvention(.C)]
func streamOnlyNotImpl(_: *IDataObject, _: *const FORMATETC, _: *STGMEDIUM)->HRESULT
{
    return E_NOTIMPL
}

#[Swag.CallingConvention(.C)]
func streamOnlyCanonical(_: *IDataObject, _: *const FORMATETC, fmtOut: *FORMATETC)->HRESULT
{
    fmtOut.ptd = null
    return DATA_S_SAMEFORMATETC
}

#[Swag.CallingConvention(.C)]
func streamOnlySetData(_: *IDataObject, _: *const FORMATETC, _: *STGMEDIUM, _: BOOL)->HRESULT
{
    return E_NOTIMPL
}

#[Swag.CallingConvention(.C)]
func streamOnlyEnum(_: *IDataObject, _: DWORD, ppenum: *LPVOID)->HRESULT
{
    deref ppenum = null
    return E_NOTIMPL
}

#[Swag.CallingConvention(.C)]
func streamOnlyAdvise(_: *IDataObject, _: *const FORMATETC, _: DWORD, _: maybe *void, _: *DWORD)->HRESULT
{
    return OLE_E_ADVISENOTSUPPORTED
}

#[Swag.CallingConvention(.C)]
func streamOnlyUnadvise(_: *IDataObject, _: DWORD)->HRESULT
{
    return OLE_E_ADVISENOTSUPPORTED
}

#[Swag.CallingConvention(.C)]
func streamOnlyEnumAdvise(_: *IDataObject, ppenum: *LPVOID)->HRESULT
{
    deref ppenum = null
    return OLE_E_ADVISENOTSUPPORTED
}

#init
{
    g_StreamOnlyVtbl.QueryInterface        = ref streamOnlyQueryInterface
    g_StreamOnlyVtbl.AddRef                = ref streamOnlyAddRef
    g_StreamOnlyVtbl.Release               = ref streamOnlyRelease
    g_StreamOnlyVtbl.GetData               = ref streamOnlyGetData
    g_StreamOnlyVtbl.GetDataHere           = ref streamOnlyNotImpl
    g_StreamOnlyVtbl.QueryGetData          = ref streamOnlyQueryGetData
    g_StreamOnlyVtbl.GetCanonicalFormatEtc = ref streamOnlyCanonical
    g_StreamOnlyVtbl.SetData               = ref streamOnlySetData
    g_StreamOnlyVtbl.EnumFormatEtc         = ref streamOnlyEnum
    g_StreamOnlyVtbl.DAdvise               = ref streamOnlyAdvise
    g_StreamOnlyVtbl.DUnadvise             = ref streamOnlyUnadvise
    g_StreamOnlyVtbl.EnumDAdvise           = ref streamOnlyEnumAdvise
}

// A window that keeps what a drop handed it.
//
// The payload belongs to the platform layer and is cleared the moment the drop is delivered, so
// the only place a file with no path can be read is the event itself — which is also the only
// place a real target would read it.
internal struct ContentCatcher
{
    using wnd: Wnd
    names:     Array!{String}
    blobs:     Array!{Array!{u8}}
}

impl IWnd for ContentCatcher
{
    mtd impl onDragDropEvent(evt: *DragDropEvent)
    {
        if evt.kind == .Drop
        {
            .names.clear()
            .blobs.clear()
            for i in evt.data.contents.count
            {
                .names.add(evt.data.contents[i].name)

                var blob: Array!{u8}
                blob.add(evt.data.contentData(i))
                .blobs.add(#move blob)
            }
        }

        evt.effect = pickDropEffect(evt.allowed, evt.modifiers)
    }
}

// A window that takes everything, so a platform drop has somewhere to land.
internal struct PlatformCatcher
{
    using wnd: Wnd
    drops:     u32
    files:     Array!{String}
}

impl IWnd for PlatformCatcher
{
    mtd impl onDragDropEvent(evt: *DragDropEvent)
    {
        if evt.kind == .Drop
        {
            .drops += 1
            .files.clear()
            .files.add(evt.data.files.toSlice())
        }

        evt.effect = pickDropEffect(evt.allowed, evt.modifiers)
    }
}

// A drop arriving through the platform reaches the window under the pointer.
//
// This is the regression that shipped: the target was resolved with `WindowFromPoint`,
// which during a real drag answers the shell's drag image rather than the window being
// dragged over, so every position refused the drop.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    let catcher = Wnd.create!{PlatformCatcher}(ref host.surfaceWnd, {0, 0, 200, 200})
    host.surfaceWnd.view = catcher

    var data: DragData
    data.addFile("c:/tmp/dropped.txt")

    var session: DragSession
    let source = testDragSource(ref session, ref data)

    host.surface.registerDropTarget()
    let target = cast(*IDropTarget, cast(*void, ref host.surface.dropTarget))

    var effect = DROPEFFECT_COPY
    let dragEnterResult = target.lpVtbl.DragEnter(target, source, 0, {60, 60}, ref effect)
    Swag.require(dragEnterResult == S_OK)
    Swag.require(effect == DROPEFFECT_COPY)

    effect = DROPEFFECT_COPY
    let dropResult = target.lpVtbl.Drop(target, source, 0, {60, 60}, ref effect)
    Swag.require(dropResult == S_OK)
    Swag.require(effect == DROPEFFECT_COPY)

    Swag.require(catcher.drops == 1)
    Swag.require(catcher.files.count == 1)
    Swag.require(catcher.files[0] == "c:/tmp/dropped.txt")
}

// A list of files survives the DROPFILES block, in order.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    var data: DragData
    data.addFile("c:/tmp/first.png")
    data.addFile("c:/tmp/second name with spaces.png")

    var session: DragSession
    let payload = testRoundTrip(ref host, testDragSource(ref session, ref data))

    Swag.require(payload.files.count == 2)
    Swag.require(payload.files[0] == "c:/tmp/first.png")
    Swag.require(payload.files[1] == "c:/tmp/second name with spaces.png")
    Swag.require(payload.singleFile() == null)
    Swag.require(not payload.hasText())
    Swag.require(not payload.hasImage())
}

// One file alone is what a field naming a document reads through `singleFile`.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    var data: DragData
    data.addFile("c:/tmp/only.txt")

    var session: DragSession
    let payload = testRoundTrip(ref host, testDragSource(ref session, ref data))
    Swag.require(payload.singleFile() == "c:/tmp/only.txt")
}

// Text survives the UTF-16 medium, including what does not fit in one byte.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    var data: DragData
    data.setText("drag héllo → wörld")

    var session: DragSession
    let payload = testRoundTrip(ref host, testDragSource(ref session, ref data))

    Swag.require(payload.text == "drag héllo → wörld")
    Swag.require(not payload.hasFiles())
}

// A picture survives the PNG medium, pixel for pixel.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    var source = Testing.indexedImage(7, 5)

    var data: DragData
    data.setImage(source)

    var session: DragSession
    let payload = testRoundTrip(ref host, testDragSource(ref session, ref data))

    Swag.require(payload.hasImage())
    let decoded = unwrap payload.image()
    Swag.require(decoded.width == 7)
    Swag.require(decoded.height == 5)
    Swag.require(decoded.pixelColor(0, 0).argb == source.pixelColor(0, 0).argb)
    Swag.require(decoded.pixelColor(6, 4).argb == source.pixelColor(6, 4).argb)
}

// Files and a picture together: a folder takes the file, an editor takes the bitmap, and the
// target sees both.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    var source = Testing.indexedImage(4, 4)

    var data: DragData
    data.addFile("c:/tmp/shot.png")
    data.setImage(source)

    var session: DragSession
    let payload = testRoundTrip(ref host, testDragSource(ref session, ref data))

    Swag.require(payload.singleFile() == "c:/tmp/shot.png")
    Swag.require(payload.hasImage())
}

// The source enumerates what it offers, most specific first, and stops cleanly.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    var data: DragData
    data.addFile("c:/tmp/one.png")
    data.setText("beside it")

    var session: DragSession
    let source = testDragSource(ref session, ref data)

    var raw: LPVOID
    let enumFormatEtcResult = source.lpVtbl.EnumFormatEtc(source, 1, ref raw)
    Swag.require(enumFormatEtcResult == S_OK)
    let formats = cast(*IEnumFORMATETC, cast(*void, unwrap raw))
    defer discard formats.lpVtbl.Release(formats)

    var entries: [8] FORMATETC
    var fetched: ULONG
    var nextResult = formats.lpVtbl.Next(formats, 8, ref entries[0], ref fetched)
    Swag.require(nextResult == S_FALSE)
    Swag.require(fetched == 3)
    Swag.require(entries[0].cfFormat == cast(CLIPFORMAT, CF_HDROP))
    Swag.require(entries[1].cfFormat == cast(CLIPFORMAT, CF_UNICODETEXT))
    Swag.require(entries[2].cfFormat == cast(CLIPFORMAT, CF_TEXT))
    Swag.require(entries[0].tymed == TYMED_HGLOBAL)
    Swag.require(entries[0].dwAspect == DVASPECT_CONTENT)

    // Rewinding starts the walk again, and a clone keeps its own place in it.
    let resetResult = formats.lpVtbl.Reset(formats)
    Swag.require(resetResult == S_OK)
    var skipResult = formats.lpVtbl.Skip(formats, 1)
    Swag.require(skipResult == S_OK)

    var rawClone: LPVOID
    let cloneResult = formats.lpVtbl.Clone(formats, ref rawClone)
    Swag.require(cloneResult == S_OK)
    let clone = cast(*IEnumFORMATETC, cast(*void, unwrap rawClone))
    defer discard clone.lpVtbl.Release(clone)

    nextResult = clone.lpVtbl.Next(clone, 1, ref entries[0], ref fetched)
    Swag.require(nextResult == S_OK)
    Swag.require(fetched == 1)
    Swag.require(entries[0].cfFormat == cast(CLIPFORMAT, CF_UNICODETEXT))

    // Asking past the end is a clean stop, not a failure.
    skipResult = formats.lpVtbl.Skip(formats, 99)
    Swag.require(skipResult == S_FALSE)
    nextResult = formats.lpVtbl.Next(formats, 1, ref entries[0], ref fetched)
    Swag.require(nextResult == S_FALSE)
    Swag.require(fetched == 0)
}

// A format nobody offered is refused rather than answered with an empty medium.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    var data: DragData
    data.setText("text only")

    var session: DragSession
    let source = testDragSource(ref session, ref data)

    var fmt: FORMATETC
    fmt.cfFormat = cast(CLIPFORMAT, CF_HDROP)
    fmt.dwAspect = DVASPECT_CONTENT
    fmt.lindex   = -1
    fmt.tymed    = TYMED_HGLOBAL
    var queryGetDataResult = source.lpVtbl.QueryGetData(source, ref fmt)
    Swag.require(queryGetDataResult == DV_E_FORMATETC)

    var med: STGMEDIUM
    let getDataResult = source.lpVtbl.GetData(source, ref fmt, ref med)
    Swag.require(getDataResult == DV_E_FORMATETC)

    // A format it does offer, but through a medium it cannot produce, is refused too.
    fmt.cfFormat       = cast(CLIPFORMAT, CF_UNICODETEXT)
    fmt.tymed          = TYMED_ISTREAM
    queryGetDataResult = source.lpVtbl.QueryGetData(source, ref fmt)
    Swag.require(queryGetDataResult == DV_E_FORMATETC)
}

// The interfaces answer the identity questions COM asks of every object.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    host.surface.registerDropTarget()
    let target = cast(*IDropTarget, cast(*void, ref host.surface.dropTarget))

    var out: LPVOID
    var iid = IID_IDropTarget
    var queryInterfaceResult = target.lpVtbl.QueryInterface(target, ref iid, ref out)
    Swag.require(queryInterfaceResult == S_OK)
    Swag.require(cast(maybe *void, out) == cast(maybe *void, target))

    // An interface the object does not implement is refused, and clears the output.
    var otherIid = IID_IDataObject
    queryInterfaceResult = target.lpVtbl.QueryInterface(target, ref otherIid, ref out)
    Swag.require(queryInterfaceResult == E_NOINTERFACE)
    Swag.require(out == null)

    // The count the surface owns survives a balanced pair.
    let before        = target.lpVtbl.AddRef(target)
    let releaseResult = target.lpVtbl.Release(target)
    Swag.require(releaseResult == before - 1)

    var data: DragData
    data.setText("x")
    var session: DragSession
    let source = testDragSource(ref session, ref data)

    var srcIid = IID_IDataObject
    queryInterfaceResult = source.lpVtbl.QueryInterface(source, ref srcIid, ref out)
    Swag.require(queryInterfaceResult == S_OK)
    queryInterfaceResult = source.lpVtbl.QueryInterface(source, ref iid, ref out)
    Swag.require(queryInterfaceResult == E_NOINTERFACE)

    let dropSrc   = cast(*IDropSource, cast(*void, ref session.dropSrc))
    var srcSrcIid = IID_IDropSource
    queryInterfaceResult = dropSrc.lpVtbl.QueryInterface(dropSrc, ref srcSrcIid, ref out)
    Swag.require(queryInterfaceResult == S_OK)

    // Escape gives up, letting the button go drops, holding it keeps the gesture running.
    var queryContinueDragResult = dropSrc.lpVtbl.QueryContinueDrag(dropSrc, TRUE, MK_LBUTTON)
    Swag.require(queryContinueDragResult == DRAGDROP_S_CANCEL)
    queryContinueDragResult = dropSrc.lpVtbl.QueryContinueDrag(dropSrc, FALSE, 0)
    Swag.require(queryContinueDragResult == DRAGDROP_S_DROP)
    queryContinueDragResult = dropSrc.lpVtbl.QueryContinueDrag(dropSrc, FALSE, MK_LBUTTON)
    Swag.require(queryContinueDragResult == S_OK)
    let giveFeedbackResult = dropSrc.lpVtbl.GiveFeedback(dropSrc, DROPEFFECT_COPY)
    Swag.require(giveFeedbackResult == DRAGDROP_S_USEDEFAULTCURSORS)
}

// A drag that leaves without dropping is reported the same way a cancelled one is.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    var data: DragData
    data.addFile("c:/tmp/only.txt")

    var session: DragSession
    let source = testDragSource(ref session, ref data)

    host.surface.registerDropTarget()
    let target = cast(*IDropTarget, cast(*void, ref host.surface.dropTarget))

    var effect = DROPEFFECT_COPY
    discard target.lpVtbl.DragEnter(target, source, 0, {60, 60}, ref effect)
    Swag.require(host.surface.dropTarget.data.singleFile() == "c:/tmp/only.txt")

    let dragLeaveResult = target.lpVtbl.DragLeave(target)
    Swag.require(dragLeaveResult == S_OK)
    Swag.require(host.surface.dropTarget.data.files.isEmpty())
}

// A file with no path travels by name while the gesture hovers, and by content once it lands.
//
// This is what an attachment dragged out of a mail client is, driven here from both ends: the
// source publishes a group descriptor and one content medium per file, and the target reads the
// names on the way over and the bytes on the release.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    let catcher = Wnd.create!{ContentCatcher}(ref host.surfaceWnd, {0, 0, 200, 200})
    host.surfaceWnd.view = catcher

    var produced = 0_u32

    var data: DragData
    data.addContent("report.txt", cast([..] const u8, "already here"))
    data.addContent("late.bin", func|ref produced|()
    {
        produced += 1
        return Testing.textBytes("made on demand")
    })

    var session: DragSession
    let source = testDragSource(ref session, ref data)

    // Hovering announces the names and asks for nothing else, so the producer has not run.
    let hovering = testRoundTrip(ref host, source)
    Swag.require(hovering.contents.count == 2)
    Swag.require(hovering.contents[0].name == "report.txt")
    Swag.require(hovering.contents[1].name == "late.bin")
    Swag.require(hovering.contentData(0).count == 0)
    Swag.require(produced == 0)

    // The release is what pays for the content, and each file keeps its own. The payload is read
    // from inside the event, because the platform clears it as soon as the drop is delivered.
    testRoundTripDrop(ref host, source)
    Swag.require(produced == 1)
    Swag.require(catcher.names.count == 2)
    Swag.require(catcher.names[0] == "report.txt")
    Swag.require(catcher.names[1] == "late.bin")
    Swag.require(Testing.bytesAre(catcher.blobs[0].toSlice(), "already here"))
    Swag.require(Testing.bytesAre(catcher.blobs[1].toSlice(), "made on demand"))
}

// A physical path wins over a duplicate deferred-content offer. Shell data objects can publish
// both, and materializing FILECONTENTS would read the complete local file during the Drop call.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    let catcher = Wnd.create!{ContentCatcher}(ref host.surfaceWnd, {0, 0, 200, 200})
    host.surfaceWnd.view = catcher

    var produced = 0_u32
    var data: DragData
    data.addFile("c:/tmp/large.mp4")
    data.addContent("large.mp4", func|ref produced|()
    {
        produced += 1
        return Testing.textBytes("must stay deferred")
    })

    var session: DragSession
    testRoundTripDrop(ref host, testDragSource(ref session, ref data))
    Swag.require(produced == 0)
    Swag.require(catcher.names.isEmpty())
}

// The source enumerates a file with no path as a descriptor plus one entry per file, and names
// the stream medium the shell reads content through.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    var data: DragData
    data.addContent("a.txt", cast([..] const u8, "a"))
    data.addContent("b.txt", cast([..] const u8, "b"))

    var session: DragSession
    let source = testDragSource(ref session, ref data)

    var raw: LPVOID
    let enumFormatEtcResult = source.lpVtbl.EnumFormatEtc(source, 1, ref raw)
    Swag.require(enumFormatEtcResult == S_OK)
    let formats = cast(*IEnumFORMATETC, cast(*void, unwrap raw))
    defer discard formats.lpVtbl.Release(formats)

    var entries: [8] FORMATETC
    var fetched: ULONG
    let nextResult = formats.lpVtbl.Next(formats, 8, ref entries[0], ref fetched)
    Swag.require(nextResult == S_FALSE)
    Swag.require(fetched == 3)

    Swag.require(entries[0].cfFormat == cast(CLIPFORMAT, expect RegisterClipboardFormatA(CFSTR_FILEDESCRIPTORW.buffer)))
    Swag.require(entries[0].lindex == -1)

    let contents = cast(CLIPFORMAT, expect RegisterClipboardFormatA(CFSTR_FILECONTENTS.buffer))
    Swag.require(entries[1].cfFormat == contents and entries[1].lindex == 0)
    Swag.require(entries[2].cfFormat == contents and entries[2].lindex == 1)
    Swag.require(entries[1].tymed & TYMED_ISTREAM)

    // One item of a multi-item format is named exactly, so asking past the last one is refused
    // rather than answered with the first.
    var fmt = entries[2]
    fmt.lindex = 2
    let queryGetDataResult = source.lpVtbl.QueryGetData(source, ref fmt)
    Swag.require(queryGetDataResult == DV_E_FORMATETC)
}

// A format published solely as a stream reads as what it carries, not as nothing on offer.
//
// This is how some browsers hand over a large image, and how the shell hands over the content of
// a file with no path. The source here answers `TYMED_HGLOBAL` with nothing at all, so a reader
// that only knows memory blocks would come away empty.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    var data: DragData
    data.setText("carried by a stream")

    var session: DragSession
    session.setup(ref data)

    var streamOnly: StreamOnlySource
    streamOnly.setup(ref session.dataObj)

    let payload = testRoundTrip(ref host, cast(*IDataObject, cast(*void, ref streamOnly)))
    Swag.require(payload.text == "carried by a stream")
}

// A format set on the source object is handed back to whoever asks for it.
//
// The drag-image helper is the reason this path exists: it publishes the picture it will draw by
// calling `SetData`, and refuses to initialize a gesture when that fails.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    var data: DragData
    data.setText("payload")

    var session: DragSession
    let source = testDragSource(ref session, ref data)

    let format = cast(CLIPFORMAT, expect RegisterClipboardFormatA(("SwagDragPrivate").buffer))

    var fmt: FORMATETC
    fmt.cfFormat = format
    fmt.dwAspect = DVASPECT_CONTENT
    fmt.lindex   = -1
    fmt.tymed    = TYMED_HGLOBAL
    var queryGetDataResult = source.lpVtbl.QueryGetData(source, ref fmt)
    Swag.require(queryGetDataResult == DV_E_FORMATETC)

    var med: STGMEDIUM
    med.tymed   = TYMED_HGLOBAL
    med.hGlobal = testGlobalBlock("private bits")
    var setDataResult = source.lpVtbl.SetData(source, ref fmt, ref med, TRUE)
    Swag.require(setDataResult == S_OK)

    // It now reads back through the same two questions every other format answers.
    queryGetDataResult = source.lpVtbl.QueryGetData(source, ref fmt)
    Swag.require(queryGetDataResult == S_OK)

    var out: STGMEDIUM
    let getDataResult = source.lpVtbl.GetData(source, ref fmt, ref out)
    Swag.require(getDataResult == S_OK)
    Swag.require(out.tymed == TYMED_HGLOBAL)
    defer ReleaseStgMedium(ref out)
    let alreadyUnlocked = GlobalUnlock(out.hGlobal)
    let unlockError     = GetLastError()
    Swag.require(not alreadyUnlocked and unlockError == 158)

    let buf = cast([*] u8, unwrap GlobalLock(out.hGlobal))
    Swag.require(Swag.makeString(buf, 12) == "private bits")
    discard GlobalUnlock(out.hGlobal)

    // And it is part of what the object enumerates, beside what it produces itself.
    var raw: LPVOID
    let enumFormatEtcResult = source.lpVtbl.EnumFormatEtc(source, 1, ref raw)
    Swag.require(enumFormatEtcResult == S_OK)
    let formats = cast(*IEnumFORMATETC, cast(*void, unwrap raw))
    defer discard formats.lpVtbl.Release(formats)

    var entries: [8] FORMATETC
    var fetched: ULONG
    discard formats.lpVtbl.Next(formats, 8, ref entries[0], ref fetched)
    Swag.require(fetched == 3)
    Swag.require(entries[2].cfFormat == format)

    // Lending a medium instead of handing it over is refused rather than half-supported.
    setDataResult = source.lpVtbl.SetData(source, ref fmt, ref med, FALSE)
    Swag.require(setDataResult == E_NOTIMPL)
}

// OLE receives movable blocks with no outstanding lock, for every generated format.
#test
{
    var data: DragData
    data.setText("movable text")
    data.addFile("c:/tmp/movable.txt")
    var img = Pixel.Image.create(3, 2, .BGRA8)
    img.clear()
    data.setImage(img)
    data.addContent("memory.txt", cast([..] const u8, "content"))

    var session: DragSession
    let source = testDragSource(ref session, ref data)
    var raw:     LPVOID
    let enumFormatEtcResult = source.lpVtbl.EnumFormatEtc(source, 1, ref raw)
    Swag.require(enumFormatEtcResult == S_OK)
    let formats = cast(*IEnumFORMATETC, unwrap raw)
    defer discard formats.lpVtbl.Release(formats)

    var fmt:     FORMATETC
    var fetched: ULONG
    var checked = 0_u32
    while formats.lpVtbl.Next(formats, 1, ref fmt, ref fetched) == S_OK
    {
        fmt.tymed = TYMED_HGLOBAL
        if fmt.cfFormat == cast(CLIPFORMAT, expect RegisterClipboardFormatA(CFSTR_FILECONTENTS.buffer))
        {
            fmt.lindex = 0
        }

        var medium: STGMEDIUM
        let getDataResult = source.lpVtbl.GetData(source, ref fmt, ref medium)
        Swag.require(getDataResult == S_OK)
        defer ReleaseStgMedium(ref medium)
        Swag.require(medium.tymed == TYMED_HGLOBAL)

        // ERROR_NOT_LOCKED proves the producer balanced its GlobalLock before transfer.
        let unlocked = GlobalUnlock(medium.hGlobal)
        let error    = GetLastError()
        Swag.require(not unlocked and error == 158)
        checked += 1
    }

    Swag.require(checked >= 6)
}

// DIB consumers need aligned BGR rows even when the original image uses RGB storage.
#test
{
    let pixelFormats = [Pixel.PixelFormat.RGB8, .BGR8, .RGBA8, .BGRA8]
    for pixelFormat in pixelFormats
    {
        var image = Pixel.Image.create(3, 2, pixelFormat)
        for i in image.pixels.count
        {
            image.pixels[i] = cast(u8, (17 + i * 3))
        }

        if image.bytesPerPixel == 4
        {
            for i in 6
            {
                image.pixels[i * 4 + 3] = 255
            }
        }

        var data: DragData
        data.setImage(image)
        var session: DragSession
        let source = testDragSource(ref session, ref data)
        var fmt:     FORMATETC
        fmt.cfFormat = CF_DIB
        fmt.dwAspect = DVASPECT_CONTENT
        fmt.lindex   = -1
        fmt.tymed    = TYMED_HGLOBAL
        var medium: STGMEDIUM
        let getDataResult = source.lpVtbl.GetData(source, ref fmt, ref medium)
        Swag.require(getDataResult == S_OK)
        defer ReleaseStgMedium(ref medium)
        let bytes = cast([*] u8, unwrap GlobalLock(medium.hGlobal))
        defer discard GlobalUnlock(medium.hGlobal)
        let decoded = expect Pixel.Image.decode("drag.bmp", Swag.makeSlice(bytes, GlobalSize(medium.hGlobal)))
        Swag.require(decoded.width == image.width and decoded.height == image.height)
        for y in image.height
        {
            for x in image.width
            {
                Swag.require(decoded.pixelColor(x, y) == image.pixelColor(x, y))
            }
        }
    }
}

// Native text codecs respect the transfer extent and the advertised ANSI code page.
#test
{
    let unterminatedWide = [65_u8, 0, 66, 0]
    let oddWide          = [65_u8, 0, 0]
    let terminatedWide   = [65_u8, 0, 0, 0, 66, 0]
    Swag.require(NativeText.decodeUnicode(unterminatedWide).isEmpty())
    Swag.require(NativeText.decodeUnicode(oddWide).isEmpty())
    Swag.require(NativeText.decodeUnicode(terminatedWide) == "A")
    let unterminatedAnsi = [65_u8, 66]
    Swag.require(NativeText.decodeAnsi(unterminatedAnsi).isEmpty())

    // Windows-1252 is explicit here, so the assertion is independent of the host locale.
    let ansi = NativeText.encodeAnsi("café", 1252)
    Swag.require(ansi.count == 5 and ansi[3] == 0xE9 and ansi[4] == 0)
    Swag.require(NativeText.decodeAnsi(ansi.toSlice(), 1252) == "café")
    let empty = NativeText.encodeAnsi("")
    Swag.require(empty.count == 1 and empty[0] == 0)
    Swag.require(NativeText.decodeAnsi(empty.toSlice()).isEmpty())
}
