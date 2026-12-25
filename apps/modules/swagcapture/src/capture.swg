using Core, Gui, Pixel, Video, Serialization

// What a mouse drag on the capture is doing.
enum MouseMode
{
    None
    Moving
    Creating
    Selecting
}

const TextFormSuperSample = 3

// Shadows are smooth masks in capture coordinates. Small forms keep native
// resolution; large ones cap the mask size while the content remains sharp.
const MaxFormShadowDim = 1536
const FormShadowMargin = 8
const FormShadowRadius = 8.0_f32

// A gesture that reshapes a form bakes its shadow again at every move. Its mask is held to this
// size until the gesture ends; the blur hides most of what the smaller mask loses.
const GestureFormShadowDim = 512

// Ceiling of one retained form rendering, in device texels per axis, supersampling
// included; a form drawn larger falls back to the direct, view-clipped path so a
// pathological extent can never pin a giant texture.
const MaxFormCacheDim = 4096

// Zoom-stale retained renderings refreshed per repaint. The rest draw scaled from
// their retained texture and sharpen over the following frames.
const MaxFormCacheRefresh = 3

// One retained off-screen rendering of a form. Sharp content can be rebuilt
// after zoom while its document-space shadow mask stays put. An unchanged form
// composites two textures without supersampling or blurring again. Owned by
// [Capture.formCaches], keyed by the form, pruned by
// [Capture.pruneFormCaches] before the form's memory can be recycled.
struct FormCache
{
    form:        maybe IForm        // The rendered form; the key of this entry. Set at creation.
    layer:       Layer              // Retained sharp content at the current view zoom.
    shadow:      Layer              // Blurred mask retained across view zooms.
    shadowScale: f32                // Capture-to-mask scale used for the shadow bake.
    shadowDraft: bool               // The mask was baked smaller during a gesture; bake it again at rest.
    zoom:        f32                // View zoom the content was rendered at.
    scale:       f32                // Painter content scale the content was rendered at.
    samples:     s32                // Samples per pixel the content was rendered with.
    dirty:       bool = true        // The content changed; re-render before the next draw.
    clipped:     bool               // The retained layer covers the view rather than the whole form.
    origin:      Math.Vector2       // Layer origin relative to the capture rectangle when clipped.
    formBounds:  Math.Rectangle     // Form geometry used by the clipped layer, in capture units.
}

impl FormCache
{
    mtd opDrop()
    {
        // Entries die outside a recording scope, where a painter-recorded release
        // would be discarded with the next frame's commands.
        .layer.releaseImmediate()
        .shadow.releaseImmediate()
    }
}

// Captures use the application-independent SCC extension. The container kind, not the extension,
// distinguishes a capture from another SCC document.
const CaptureFileExtension = ".scc"

// The frames of a timed capture live beside it, named after it with this extension, so moving,
// trashing or restoring the capture carries them along and a save of the capture never rewrites
// them.
const CaptureMediaExtension = ".frames"

// New video stems start with `video-`; legacy exact-stem MP4 files remain readable. Distinct
// stems keep players from auto-loading a capture's SCC document as Scenarist Closed Captions.
const CaptureVideoExtension = ".mp4"

// Profile written for a picture, which every earlier Swag Capture reads.
const CapturePictureProfileVersion = 1_u32

// Newest profile this version reads and the one written for a timed capture, whose frames an
// earlier version could not show.
const CaptureProfileVersion = 2_u32

// Where the pixels of a capture came from. Stored with the capture so the library can
// distinguish a screen grab from a picture opened for annotation or a blank canvas.
enum CaptureSourceKind
{
    Unknown         // Capture saved before source metadata was recorded.
    Screen          // Pixels captured from the desktop or an application window.
    ImageFile       // Image file opened or dropped into Swag Capture.
    Clipboard       // Bitmap pasted or dragged without a source file.
    BlankCanvas     // Empty image created in Swag Capture.
}

// What a capture keeps of its source. A picture is the zero-length case of a timeline. Editing
// uses `Capture.backImg` at the playhead; video playback presents decoded planes directly and
// restores that RGB image when an edit needs it.
enum CaptureMedia
{
    Picture       // One picture.
    Animation     // A short silent recording, exported as an animated picture.
    Video         // A screen recording with optional separate sound tracks.
}

// The time of a timed capture. Its frames are in the frame file beside the capture
// ([[CaptureMediaExtension]]).
struct CaptureTimeline
{
    frameCount: u64     // Number of frames recorded.
    duration:   u64     // Time from the first frame to the end of the last one, in microseconds.
    mediaSize:  u64     // Size of the frame file when it was recorded; another size means it was replaced.

    // The part kept by playback and exports, in microseconds from the start: from `inPoint`,
    // until `outPoint` excluded, or to the end when `outPoint` is zero. The frames themselves are
    // never cut.
    inPoint:  u64
    outPoint: u64
}

// Small profile header read by the library without touching the editable document or pixels.
#[Serialization.Version(1)]
struct CaptureLibraryMetadata
{
    width, height:     s32
    linkedImage:       String
    linkedUpToDate:    bool = true
    sourceKind:        CaptureSourceKind
    capturedAt:        Time.DateTime
    sourceApplication: String
    sourceExecutable:  String
    sourceWindowTitle: String
    sourceWindowClass: String
    favorite:          bool
    rating:            u8
    media:             CaptureMedia
    duration:          u64     // Length of a timed capture, in microseconds.
}

impl CaptureLibraryMetadata
{
    private func isValidText(value: String)->bool
    {
        if not Utf8.isValid(value.toSlice())
        {
            return false
        }

        for c in value where c < 32
        {
            return false
        }

        return true
    }

    // A preview header is optional indexing data. Older migrations can carry bytes from
    // a legacy document field in one of these slots, so discard only the invalid value
    // instead of letting it reach path APIs or visible library text.
    mtd sanitize()
    {
        if not .linkedImage.isEmpty() and (not isValidText(.linkedImage) or not Path.isValidPathName(.linkedImage))
        {
            .linkedImage.clear()
            .linkedUpToDate = true
        }

        if not isValidText(.sourceApplication)
        {
            .sourceApplication.clear()
        }

        if not .sourceExecutable.isEmpty() and (not isValidText(.sourceExecutable) or not Path.isValidPathName(.sourceExecutable))
        {
            .sourceExecutable.clear()
        }

        if not isValidText(.sourceWindowTitle)
        {
            .sourceWindowTitle.clear()
        }

        if not isValidText(.sourceWindowClass)
        {
            .sourceWindowClass.clear()
        }
    }
}

// Editable capture state stored independently from the large background images.
#[Serialization.Version(1)]
struct CaptureFileModel
{
    width, height:       s32
    widthOrg, heightOrg: s32
    backImagePos:        Math.Point
    forms:               Array!{IForm}
    nextStepIndex:       u32  = 1
    nextGroupId:         u64  = 1
    linkedImage:         String
    linkedUpToDate:      bool = true
    title:               String
    sourceKind:          CaptureSourceKind
    capturedAt:          Time.DateTime
    sourceApplication:   String
    sourceExecutable:    String
    sourceWindowTitle:   String
    sourceWindowClass:   String
    tags:                Array!{String}
    favorite:            bool
    rating:              u8
    media:               CaptureMedia
    timeline:            CaptureTimeline
}

// A capture document: the image, the forms drawn over it, the image file it may be linked to,
// and where it came from.
struct Capture
{
    // The sizes the resize and expand boxes accept. The largest is the largest texture side current
    // graphics cards take, past the grab of a desktop across several monitors.
    const MinSize = 16
    const MaxSize = 16384
    width, height:       s32
    backImg:             Image
    widthOrg, heightOrg: s32
    backImgOriginal:     Image

    backImagePos:  Math.Point
    preview:       Image
    file:          String
    forms:         Array!{IForm}
    nextStepIndex: u32 = 1
    nextGroupId:   u64 = 1

    linkedImage:    String
    linkedUpToDate: bool = true

    // User-defined name shown in the library (empty = fall back to the file name).
    title: String

    // Library metadata. Window fields stay empty when the platform cannot identify a
    // window, or when the selected rectangle spans several applications.
    sourceKind:        CaptureSourceKind
    capturedAt:        Time.DateTime
    sourceApplication: String
    sourceExecutable:  String
    sourceWindowTitle: String
    sourceWindowClass: String
    tags:              Array!{String}
    favorite:          bool
    rating:            u8

    // What the capture keeps, and the time of a timed one.
    media:    CaptureMedia
    timeline: CaptureTimeline

    // Editing state, rebuilt at run time rather than stored with the capture.
    #[NoSerialize]
    {
        privateSource:     File.MountPrivacy
        privateSourceLost: bool

        // Frames of a timed capture, open for seeks, exports, and editable RGB pictures.
        frames:   maybe *TimedReader
        playhead: u64

        // The frame file of a timed capture is missing, unreadable or was replaced.
        mediaMissing: bool

        // Anomalies the tolerant load had to swallow: reset fields, unknown types,
        // corrupt payloads. Nonzero means the file did not fully match the current
        // schema and a save would not preserve everything it held.

        // Loaded for the library: its metadata and its preview, without its pictures.
        previewOnly: bool

        // Encoded SCC thumbnail retained by the library until a visible cell needs pixels.
        previewBytes: Array!{u8}

        // Names the state the last linked export wrote; an edit clears it.
        exportStamp: u64

        changed:   bool
        mouseMode: MouseMode = .None
        editView:  maybe *EditView
        gizmo:     GizmoRect
        undoMgr:   UndoManager
        hotForm:   u64       = Swag.U64.Max
        selection: Array!{u64}
        paintRect: Math.Rectangle

        backTexture:       Texture
        playbackPlanes:    PlanarFrame
        playbackPlanar:    bool
        backTexturePlanar: bool
        snapX:             f32 = -1
        snapY:             f32 = -1

        // Retained per-form renderings (see FormCache) and the per-repaint budget for
        // sharpening the ones a zoom left behind.
        formCaches:       ArrayPtr!{FormCache}
        cacheRefreshLeft: s32
        cacheNeedsRefine: bool

        serialBackTexture: u32
        movingStart:       Math.Point
        movingEnd:         Math.Point
        lastSelectPos:     Math.Point
        lastSelectHit:     u64
        firstMouseMove:    bool
        dirtyBackImg:      bool
        drawSelRect:       bool
        prevSnapActive:    bool
        interactiveMove:   bool

        inPlaceEdit: bool
        inPlacePosX: f32
        inPlacePosY: f32

        haar: ImageStatistics.HaarFeatures

        // Every change of the background or its original raises the revision. A save records
        // the chunks it wrote for one revision, so the next save after a form edit copies those
        // stored bytes from the file instead of copying and deflating the same pixels again.
        backRevision:      u64
        savedBackRevision: u64
        savedBackKnown:    bool
        savedBackChunk:    Guid128     // Null when the saved revision has no background.
        savedOrigChunk:    Guid128     // Null when the saved revision has no original.
    }
}

// One decoded capture and its failure remain owned until the requesting window accepts them.
struct CaptureLoadJob
{
    task:     Swag.Task
    file:     String
    capture:  maybe *Capture
    error:    Swag.Error
    revision: File.FileInfo
}

// One duplicate owns both paths until its SCC and timed media files are ready.
struct CaptureDuplicateJob
{
    task:     Swag.Task
    source:   String
    target:   String
    snapshot: maybe *CaptureSaveJob
    error:    Swag.Error
}

// Where a private capture comes from. Nothing made from it is published once that mount is gone.
struct CapturePrivateOrigin
{
    path:   String
    policy: File.MountPrivacy
}

impl CapturePrivateOrigin
{
    mtd const isPrivate()->bool => .policy.privateMode

    // Returns whether the capture may still be published. An ordinary one always may.
    mtd const isAvailable()->bool => not .isPrivate() or Capture.isPrivateSourceLive(.path, .policy)
}

// An already rendered image is encoded and written without holding the interface thread.
struct CaptureImageWriteJob
{
    task:        Swag.Task
    image:       Image
    source:      String
    target:      String
    linked:      bool
    libraryItem: bool     // One item of an ordered library export.
    origin:      CapturePrivateOrigin
    stamp:       u64     // Matches `Capture.exportStamp` until the document is edited.
    revision:    File.FileInfo     // The document file when the export started.
    error:       Swag.Error
}

enum CaptureVideoExportMode
{
    Preparing
    Copying
    Preserving
    Converting
}

struct CaptureVideoExportProgress
{
    mode:    u32
    current: u64
    total:   u64
}

// Copies an unchanged library recording while its export queue advances.
struct CaptureVideoCopyJob
{
    task:   Swag.Task
    source: String
    target: String
    error:  Swag.Error
}

struct CaptureVideoRecoveryJob
{
    task:      Swag.Task
    folder:    String
    recovered: Array!{String}
    error:     Swag.Error
}

// Everything one save writes, snapshotted from the capture so a worker can
// produce the container while the user keeps editing.
struct CaptureSaveJob
{
    task:       Swag.Task     // Runtime task; it borrows this value until the save is collected.
    file:       String        // Destination path, atomically replaced when the write lands.
    manifest:   Scc.Manifest
    modelBytes: Array!{u8}     // Encoded on the interface thread, where it is safe to read forms.
    formImages: Array!{CaptureFormImageChunk}
    backImg:    Image     // Owned pixel copies, because a later crop or flatten must not race the encoder.
    backOrig:   Image
    backChunk:  Guid128     // Identifiers of the background chunks, chosen with the snapshot.
    origChunk:  Guid128
    reuseBack:  bool     // Copy those chunks from the current file instead of encoding the images.
    preview:    Image
    newFile:    bool     // The first save of a capture, which registers the file in the library.
    failed:     bool     // Set by the worker when producing or replacing the file failed.
}

// Detached pixel storage for an image referenced by the encoded document model.
struct CaptureFormImageChunk
{
    id:    Guid128
    image: Image
}

// One library edit owns its values until the file worker has written them.
struct CaptureMetadataJob
{
    task:         Swag.Task
    late owner:   *MainWnd
    file:         String
    title:        String
    tags:         Array!{String}
    favorite:     bool
    rating:       u8
    hasTitle:     bool
    hasTags:      bool
    hasFavorite:  bool
    hasRating:    bool
    unlink:       bool
    link:         String     // The exported file that becomes the linked media, when not empty.
    linkUpToDate: bool
    error:        Swag.Error
}

// The file-writer lane. The automatic save owns one snapshot slot; library metadata edits wait
// behind it and run in request order. Readers, moves and deletions flush the affected file first.
struct CaptureSaveQueue
{
    pending:         maybe *CaptureSaveJob
    metadataPending: maybe *CaptureMetadataJob
    metadataWaiting: Array!{*CaptureMetadataJob}
}

var g_CaptureSaves: CaptureSaveQueue

impl CaptureSaveQueue
{
    // Returns whether the writer lane has unfinished work.
    mtd busy()->bool
    {
        if .metadataPending or not .metadataWaiting.isEmpty()
        {
            return true
        }

        return .pending and not .pending.task.isDone()
    }

    mtd metadataTargets(file: string)->bool
    {
        if .metadataPending and .metadataPending.file == file
        {
            return true
        }

        for job in .metadataWaiting where job.file == file
        {
            return true
        }

        return false
    }

    mtd writing(file: string)->bool => (.pending and .pending.file == file) or .metadataTargets(file)

    mtd adoptMetadata(job: *CaptureMetadataJob)
        where .metadataPending keeps job
        where .metadataWaiting keeps job
        where ends .metadataWaiting
    {
        .metadataWaiting.add(job)
        .startMetadata()
    }

    private mtd startMetadata()
    {
        if .pending or .metadataPending or .metadataWaiting.isEmpty()
        {
            return
        }

        let job = .metadataWaiting[0]
        .metadataWaiting.removeAtOrdered(0)
        .metadataPending = job
        job.owner.startMetadataTask(job)
    }

    // The timer or a synchronous flush lands one result and advances the serial queue.
    mtd finishMetadata()
        where ends any LibraryWnd
    {
        let job = .metadataPending
        if not job or not job.task.isDone()
        {
            return
        }

        .metadataPending = null
        if not job.error.isEmpty()
        {
            let message = job.hasTitle ? appStrings().msg_FailedRename : appStrings().msg_FailedSaveMetadata
            job.owner.reportFailure(message)
            if job.owner.libWnd != null and job.owner.libWnd.view != null
            {
                catch job.owner.libWnd.view.fill()
            }
        }

        Memory.delete(job)
        .startMetadata()
    }

    // Adopts one snapshot the caller has already submitted. The caller collected or flushed
    // the previous save first, so the slot holds one writer per file at all times.
    mtd adopt(job: *CaptureSaveJob)
        where .pending keeps job
    {
        Swag.assert(not .pending)
        .pending = job
    }

    // Frees a finished save and returns the file it failed to write, empty on success
    // or when nothing finished. A save still running is left alone.
    mtd collect()->String
    {
        if not .pending
        {
            return ""
        }

        let job = .pending
        if not job.task.isDone()
        {
            return ""
        }

        var result: #returntype
        if job.failed
        {
            result = job.file
        }
        else if job.newFile
        {
            g_Library.addFile(job.file)
        }

        .pending = null
        Memory.delete(job)
        .startMetadata()
        return result
    }

    // Waits for the automatic save and queued metadata edits that precede `file` (all files when
    // null). Returns the automatic save's failed file, empty otherwise; metadata failures are
    // reported by their owner.
    mtd flush(file: maybe string = null)->String
    {
        var failed: String
        if .pending and (file == null or .pending.file == file or .metadataTargets(file))
        {
            .pending.task.wait()
            failed = .collect()
        }

        while .metadataPending or not .metadataWaiting.isEmpty()
        {
            if file != null and not .metadataTargets(file)
            {
                break
            }

            .startMetadata()
            let job = unwrap .metadataPending
            job.task.wait()
            .finishMetadata()
        }

        return failed
    }
}

// Visits the forms listed in `selection` (an array of slots in capture.forms) that
// match T; `BaseForm` matches every form. The injected block sees the typed form as
// `form`, its interface as `itf`, and a visit counter as `idx`. `continue` skips a
// form without advancing `idx` — the exact contract needed to pair `idx` with arrays
// built by a previous, identically-filtered pass — and `break` stops the visit.
#[Swag.Macro]
func foreachSelected!{T}(capture: *Capture, selection: Array!{u64}, stmt: #code(form: *T, itf: IForm, idx: u64))
{
    var visitIdx = 0_u64
    for s in selection
    {
        let f = capture.forms[s]
        #static if T != BaseForm
        {
            if Swag.kindOf(f) != T
            {
                continue
            }
        }

        #inject(stmt, form = assume cast(*T, f), itf = f, idx = visitIdx)
        visitIdx += 1
    }
}

// Which field of a `CaptureClipboardForm` holds the copied form.
enum CaptureClipboardFormKind
{
    None
    Arrow
    Draw
    Image
    Line
    Polygon
    Shape
    Step
    Text
    Callout
}

// One form copied to the clipboard, stored by value in the field its kind names.
struct CaptureClipboardForm
{
    kind:    CaptureClipboardFormKind
    arrow:   FormArrow
    draw:    FormDraw
    image:   FormImage
    line:    FormLine
    polygon: FormPolygon
    shape:   FormShape
    step:    FormStep
    text:    FormText
    callout: FormCallout
}

// The forms a copy puts on the clipboard, as a typed value only Swag Capture reads back.
struct CaptureClipboardForms
{
    forms: Array!{CaptureClipboardForm}
}

impl CaptureClipboardForm
{
    // Stores a copy of `itf` in the field its kind names.
    mtd add(itf: IForm)
    {
        switch itf
        {
        case FormArrow as form:
            .kind  = .Arrow
            .arrow = deref form

        case FormDraw as form:
            .kind = .Draw
            .draw = deref form

        case FormImage as form:
            .kind  = .Image
            .image = deref form

        case FormLine as form:
            .kind = .Line
            .line = deref form

        case FormPolygon as form:
            .kind    = .Polygon
            .polygon = deref form

        case FormShape as form:
            .kind  = .Shape
            .shape = deref form

        case FormStep as form:
            .kind = .Step
            .step = deref form

        case FormText as form:
            .kind = .Text
            .text = deref form

        case FormCallout as form:
            .kind    = .Callout
            .callout = deref form

        default:
            .kind = .None
        }
    }

    // Creates a new form from the stored copy, set up for `capture`.
    mtd toForm(capture: *Capture)->maybe IForm
    {
        var result: #returntype

        switch .kind
        {
        case .Arrow: let form = Memory.new!{FormArrow}()
            deref form = .arrow
            result     = form

        case .Draw: let form = Memory.new!{FormDraw}()
            deref form = .draw
            result     = form

        case .Image: let form = Memory.new!{FormImage}()
            deref form = .image
            result     = form

        case .Line: let form = Memory.new!{FormLine}()
            deref form = .line
            result     = form

        case .Polygon: let form = Memory.new!{FormPolygon}()
            deref form = .polygon
            result     = form

        case .Shape: let form = Memory.new!{FormShape}()
            deref form = .shape
            result     = form

        case .Step: let form = Memory.new!{FormStep}()
            deref form = .step
            result     = form

        case .Text: let form = Memory.new!{FormText}()
            deref form = .text
            result     = form

        case .Callout: let form = Memory.new!{FormCallout}()
            deref form = .callout
            result     = form

        case .None: return result
        }

        result!.setup(capture)
        return result
    }
}

impl CaptureClipboardForms
{
    mtd add(itf: IForm)
        where ends .forms
    {
        var item: CaptureClipboardForm
        item.add(itf)
        if item.kind != .None
        {
            .forms.add(#move item)
        }
    }

    mtd toForms(capture: *Capture)->Array!{IForm}
    {
        var result: #returntype
        for ref item in .forms
        {
            let form = item.toForm(capture)
            if form
            {
                result.add(form)
            }
        }

        return result
    }
}

impl Capture
{
    // Marks the background or its original as changed: the texture is uploaded again and the
    // next save encodes the pixels instead of reusing the chunks of an earlier save.
    mtd backgroundChanged()
    {
        .dirtyBackImg = true
        .backRevision += 1
    }

    // Records the source of a screen capture. The native backend supplies as much window
    // identity as Windows allows; empty values deliberately mean "not available".
    mtd setScreenSource(window: CaptureWindowInfo)
    {
        .sourceKind        = .Screen
        .capturedAt        = Time.DateTime.now()
        .sourceApplication = window.application
        .sourceExecutable  = window.executable
        .sourceWindowTitle = window.title
        .sourceWindowClass = window.className
    }

    // Returns whether this capture owns `tag`, without making tag spelling case-sensitive.
    mtd const hasTag(tag: String)->bool
    {
        for own in .tags where Utf8.compare(own.toSlice(), tag, .Latin1NoCase) == 0
        {
            return true
        }

        return false
    }

    func freeForms(forms: Array!{IForm})
    {
        for it in forms
        {
            Memory.delete(it.buffer, Swag.kindOf(it))
        }
    }

    mtd opDrop()
    {
        if .backTexture.isValid()
        {
            .editView!.app().renderer.removeTexture(ref .backTexture)
        }

        freeForms(.forms)
        .closeMedia()
    }

    // A recent capture keeps its decoded pixels, but no surface-owned GPU resources or view.
    mtd detachView()
    {
        if let view = .editView
        {
            .releaseTextures(view.app())
        }

        .editView = null
    }

    // Releases what painting the capture left in the renderer of `app`.
    mtd releaseTextures(app: *Application)
    {
        if .backTexture.isValid()
        {
            app.renderer.removeTexture(ref .backTexture)
        }

        while .formCaches.count
        {
            .formCaches.deleteAt(.formCaches.count - 1)
        }

        for form in .forms where Swag.kindOf(form) == FormImage
        {
            (assume cast(*FormImage, form)).releaseTexture()
        }
    }

    // Attaches the capture to `view`, and makes a drag of the canvas gizmo resize the canvas as
    // one undo step.
    mtd setup(view: *EditView)
        where .editView keeps view
    {
        .editView         = view
        .gizmo.sigChanged = func|capture = me|(g, _, _)
        {
            let editView  = unwrap capture.editView
            with let undo = capture.newUndo(.MoveCapture)
            {
                .newPosX  = cast(s32, ((g.rect.x - g.movingRect.x) / editView.zoom))
                .newPosY  = cast(s32, ((g.rect.y - g.movingRect.y) / editView.zoom))
                .newSizeX = cast(s32, ((g.movingRect.width - g.rect.width) / editView.zoom))
                .newSizeY = cast(s32, ((g.movingRect.height - g.rect.height) / editView.zoom))
            }

            capture.pushUndo(undo)
            editView.invalidate()
        }
    }
}
