using Core, Core.Errors, Gui, Pixel, Video

// What becomes of a finished recording export.
enum CaptureExportOutcome
{
    File          // Published at the chosen destination.
    Linked        // Published over the linked media of its document.
    Clipboard     // Published in the temporary folder, then offered as a file to paste.
    Library       // One item of an ordered library export.
}

// Asks the interface thread for the frame the export thread waits for.
struct CaptureFrameRequestEvent
{
    using base: Event
}

impl IEvent for CaptureFrameRequestEvent {}

// Hands one frame at a time from the export thread to the interface thread, whose renderer draws
// the annotations.
//
// The export thread owns the exported capture, and only lends it while it waits here: the two
// threads never read it together, and no more than one composed frame exists.
#[Swag.NoCopy]
struct CaptureFrameExchange
{
    private mutex:   Swag.Mutex
    private served:  Swag.Condition
    private waiting: bool     // The export thread waits for `image`.
    private image:   Image
    request:         maybe func||()     // Tells the interface thread that a frame is wanted.
}

impl CaptureFrameExchange
{
    // Waits on the export thread until the interface composed the frame its capture shows.
    mtd compose()->Image fail
    {
        .mutex.lock()
        defer .mutex.unlock()
        .waiting = true
        .request!()
        while .waiting and not Swag.isCancelled()
        {
            .served.wait(ref .mutex)
        }

        if .waiting
        {
            .waiting = false
            fail Mp4.SoftwareTrimCancelledError{}
        }

        return #move .image
    }

    // Returns whether the export thread waits for a frame.
    mtd isWaiting()->bool
    {
        .mutex.lock()
        defer .mutex.unlock()
        return .waiting
    }

    // Composes the requested frame of `capture` on the interface thread. The capture knows `view`
    // only meanwhile, so nothing on the export thread reaches a window.
    mtd serve(capture: *Capture, view: *EditView)
    {
        if not .isWaiting()
        {
            return
        }

        capture.editView = view
        var image = capture.toImage()
        capture.editView = null

        .mutex.lock()
        .image   = #move image
        .waiting = false
        .mutex.unlock()
        .served.wakeAll()
    }

    // Wakes the export thread after its task was asked to stop.
    mtd interrupt()
    {
        // Taking the lock waits for a thread between its check of the request and its wait.
        .mutex.lock()
        .mutex.unlock()
        .served.wakeAll()
    }
}

// Owns a detached copy of the exported capture, its settings, progress and unpublished result
// independently of the editor.
//
// The export runs on a thread of its own: a frame that waits for the interface must not hold a
// worker of the shared pool.
struct CaptureMediaExportJob
{
    task:         Swag.Task
    late capture: *Capture
    target:       String
    staged:       File.StagedFile     // Target of the export, published once complete.
    quality:      VideoQuality
    outcome:      CaptureExportOutcome
    frames:       CaptureFrameExchange
    progress:     CaptureVideoExportProgress
    stamp:        u64     // Matches `Capture.exportStamp` until the document is edited.
    revision:     File.FileInfo     // The document file when the export started.
    error:        Swag.Error
    landed:       bool     // Finished, but the document it replaces is held by a modal command.
    executor:     Swag.Executor
}

impl CaptureMediaExportJob
{
    mtd cancel()
    {
        .task.cancel()
        .frames.interrupt()
    }
}

// Writes the picture of `job` on a worker. An item of a library export stands on its own: it is a
// compact PNG that does not name the document it came from.
private func writeImage(job: *CaptureImageWriteJob) fail
{
    if job.libraryItem
    {
        let encoded = try Png.encodeToBytes(job.image)
        try File.writeAllBytesAtomic(job.target.toString(), encoded.toSlice())
        return
    }

    try saveCaptureImageFile(ref job.image, job.source, job.target, job.origin)
}

// Returns whether `file` was not written since its `revision` was read.
private func isUnchangedSince(file: String, revision: File.FileInfo)->bool
{
    let current = catch File.info(file) orelse File.FileInfo{}
    return current.size == revision.size and current.lastWriteTime == revision.lastWriteTime
}

private var g_LastExportStamp: u64

private func newExportStamp()->u64
{
    g_LastExportStamp += 1
    return g_LastExportStamp
}

impl Capture
{
    // Copies what an export of the recording reads. The copy opens the media itself, on the
    // thread that exports it, so later edits and a closed editor leave the export alone.
    internal mtd exportCopy()->*Capture
    {
        let result = Memory.new!{Capture}()
        with result
        {
            result.file          = me.file
            result.linkedImage   = me.linkedImage
            result.privateSource = me.privateSource
            result.media         = me.media
            result.timeline      = me.timeline
            result.width         = me.width
            result.height        = me.height
            result.widthOrg      = me.widthOrg
            result.heightOrg     = me.heightOrg
            result.backImagePos  = me.backImagePos
        }

        var forms: CaptureClipboardForms
        for form in .forms
        {
            forms.add(form)
        }

        result.forms = forms.toForms(result)
        return result
    }

    // Writes the recording from the export thread, borrowing the interface through `exchange` for
    // the frames that show an annotation.
    internal mtd exportMediaOnWorker(path: string, quality: VideoQuality, progress: *CaptureVideoExportProgress, exchange: *CaptureFrameExchange) fail
        where ends any TimedReader
    {
        .openMedia()
        if .media == .Video
        {
            try .exportVideo(path, quality, progress, exchange)
        }
        else
        {
            try .exportAnimation(path, progress, exchange)
        }
    }

    // Returns the frame on the canvas with its annotations. A frame that shows nothing but its
    // opaque recorded pixels is returned as it is; any other is composed into `composed`, by the
    // interface thread when `exchange` is given.
    internal mtd exportedFrame(composed: *Image, exchange: maybe *CaptureFrameExchange = null)->*const Image fail
        where result from me or composed
    {
        if .showsRecordedPixels()
        {
            return ref .backImg
        }

        deref composed = exchange ? try exchange.compose() : .toImage()
        if not composed.isValid()
        {
            fail InvalidFormatError{"the recording frame could not be rendered"}
        }

        return composed
    }

    // Returns whether the canvas shows exactly the pixels of the current frame.
    private mtd showsRecordedPixels()->bool
    {
        if .backImagePos != {} or .backImg.width != .width or .backImg.height != .height
        {
            return false
        }

        for form in .forms where .isFormShown(form)
        {
            let base: *BaseForm = form
            if base.subKind != .PixSel
            {
                return false
            }
        }

        // Video frames have no transparency. An animation can, and shows the white canvas there.
        return .media == .Video or isOpaque(.backImg)
    }

    private func isOpaque(image: Image)->bool
    {
        if image.pixelFormat != .BGRA8 and image.pixelFormat != .RGBA8
        {
            return image.pixelFormat == .BGR8 or image.pixelFormat == .RGB8
        }

        for y in cast(u64, image.height)
        {
            let row = cast([*] const u8, image.pixels.storage() + y * cast(u64, image.rowStride))
            for x in cast(u64, image.width) where row[x * 4 + 3] != 255
            {
                return false
            }
        }

        return true
    }
}

impl MainWnd
{
    // Returns whether an export still loads, composes or writes: another one waits for its end.
    mtd const exportBusy()->bool
        => .mediaExportJob != null or
           .imageWriteJob != null or
           .exportJob != null or
           not .exportSource.isEmpty() or
           (.libWnd != null and .libWnd.exporting)

    // Names the state of `capture` an export writes. The editor's saved copy of the same document
    // takes the stamp for a capture loaded by the library.
    private mtd stampExport(capture: *Capture)->u64
    {
        let stamp = newExportStamp()
        capture.exportStamp = stamp
        let editor = .editWnd.getCapture()
        if editor and editor != capture and editor.isStoredIn(capture.file) and not editor.changed
        {
            editor.exportStamp = stamp
        }

        return stamp
    }

    // Records that `destination` now holds the picture or the recording of the document `file`.
    //
    // The link is up to date only when the document is still what was exported: `stamp` tells it
    // for the editor's copy, and the unchanged file for a document that is not open.
    private mtd linkExported(file, destination: String, stamp: u64, revision: File.FileInfo)
    {
        let editor = .editWnd.getCapture()
        if editor and editor.isStoredIn(file)
        {
            editor.linkedImage    = destination
            editor.linkedUpToDate = editor.exportStamp == stamp
            editor.changed        = true
            .saveCapture(editor)
        }
        else
        {
            let fresh = isUnchangedSince(file, revision)
            .queueCaptureMetadata(file, link: destination, linkUpToDate: fresh)
            if .libWnd != null and .libWnd.view != null
            {
                for it in .libWnd.view.items where it.capture and it.fi.fullName == file
                {
                    it.capture.linkedImage    = destination
                    it.capture.linkedUpToDate = fresh
                }

                .libWnd.view.invalidate()
            }
        }

        .updateRecent()
    }

    // Composes `capture` here, where its forms can use the renderer, then encodes and writes the
    // picture to `destination` on a worker. Writes requested meanwhile follow in order.
    internal mtd startImageWrite(capture: *Capture, destination: String, linked = false, libraryItem = false)
        where ends .imageWritesWaiting
        where ends any Application
        where ends any LibraryWnd.exportFiles
    {
        var image = capture.toImage()
        if not image.isValid()
        {
            if not libraryItem or not .libWnd.completeAsyncExport(capture.file, true)
            {
                .reportFailure(appStrings().msg_FailedSaveFile, destination)
            }

            return
        }

        let job = Memory.new!{CaptureImageWriteJob}()
        job.image       = #move image
        job.source      = capture.file
        job.target      = destination
        job.linked      = linked
        job.libraryItem = libraryItem
        if capture.isPrivate()
        {
            job.origin = CapturePrivateOrigin{capture.linkedImage, capture.privateSource}
        }

        if linked
        {
            job.stamp    = .stampExport(capture)
            job.revision = catch File.info(capture.file) orelse File.FileInfo{}
        }

        if .imageWriteJob
        {
            .imageWritesWaiting.add(job)
            return
        }

        .submitImageWrite(job)
    }

    private mtd submitImageWrite(job: *CaptureImageWriteJob)
    {
        .imageWriteJob = job
        job.task.submit(func|job|()
        {
            catch writeImage(job) into job.error
        },
                        .taskNotifier(ref job.task))
    }

    internal mtd finishImageWrite(job: *CaptureImageWriteJob)
    {
        .imageWriteJob = null
        defer Memory.delete(job)
        let failed = not job.error.isEmpty()
        if not .imageWritesWaiting.isEmpty()
        {
            let next = .imageWritesWaiting[0]
            .imageWritesWaiting.removeAtOrdered(0)
            .submitImageWrite(next)
        }

        if job.libraryItem and .libWnd.completeAsyncExport(job.source, failed)
        {
            return
        }

        if job.origin.isPrivate()
        {
            .finishPrivateImage(job, failed)
            return
        }

        if failed
        {
            .reportFailure(appStrings().msg_FailedSaveFile, job.target)
            return
        }

        if job.linked
        {
            .linkExported(job.source, job.target, job.stamp, job.revision)
        }

        .confirmSaved(job.target)
    }

    // Reports a private picture without a trace of its path. Its document exists only in the editor.
    private mtd finishPrivateImage(job: *CaptureImageWriteJob, failed: bool)
    {
        if failed
        {
            if job.origin.isAvailable()
            {
                .reportFailure(appStrings().msg_FailedSaveFile, job.target)
            }

            return
        }

        let editor = .editWnd.getCapture()
        if job.linked and editor and editor.exportStamp == job.stamp
        {
            editor.linkedUpToDate = true
        }

        .confirm(appStrings().msg_Saved)
    }

    // Finishes the pictures already composed when the window closes: the capture they came from may
    // exist nowhere else. The editor is gone by then, so a new link goes to the saved document.
    internal mtd finishImageWritesNow()
    {
        // Writes wait only behind one the worker has begun.
        let running = .imageWriteJob
        if not running
        {
            return
        }

        .imageWriteJob = null
        running.task.wait()
        .imageWritesWaiting.insertAt(0, running)
        discard g_CaptureSaves.flush()
        for job in .imageWritesWaiting
        {
            if job != running
            {
                catch writeImage(job) into job.error
            }

            if job.linked and not job.origin.isPrivate() and job.error.isEmpty()
            {
                discard catch Capture.updateFileMetadata(job.source, link: job.target, linkUpToDate: isUnchangedSince(job.source, job.revision))
            }

            Memory.delete(job)
        }

        .imageWritesWaiting.clear()
    }

    // Exports the recording of `capture` to `target` on a thread of its own.
    //
    // The interface thread only composes the frames that show an annotation, one per event. The
    // result is published when the whole export succeeded.
    internal mtd startMediaExport(capture: *Capture, target: String, outcome: CaptureExportOutcome = .File)
        where ends any Application
    {
        if .mediaExportJob
        {
            return
        }

        let job = Memory.new!{CaptureMediaExportJob}()
        job.capture     = capture.exportCopy()
        job.target      = target
        job.staged      = File.stage(target.toString())
        job.quality     = .captureOptions.recordVideoQuality
        job.outcome     = outcome
        .mediaExportJob = job
        if outcome == .Linked
        {
            job.stamp    = .stampExport(capture)
            job.revision = catch File.info(capture.file) orelse File.FileInfo{}
        }

        if not .hookOnEvent
        {
            .hookOnEvent = func|main = me|(_, event)->bool
            {
                if not (event is CaptureFrameRequestEvent)
                {
                    return false
                }

                if let export = main.mediaExportJob
                {
                    export.frames.serve(export.capture, main.editWnd.editView)
                }

                return true
            }
        }

        let app = .app()
        job.frames.request = func|main = me, app|()
        {
            let event = Event.create!{CaptureFrameRequestEvent}()
            event.target = ref main.wnd
            app.postEvent(event)
        }

        job.executor.start("Capture Export")
        job.task.submit(func|job|()
        {
            catch job.capture.exportMediaOnWorker(job.staged.path.toString(), job.quality, ref job.progress, ref job.frames) into job.error
        },
                        .taskNotifier(ref job.task),
                        executor: ref job.executor)

        .updateCommandState()
        .placeTimeline()
        .mediaExportTimer = .addTimer(100_ms)
    }

    // Stops the running recording export and releases what it owns, without publishing anything.
    internal mtd abandonMediaExport()
    {
        .stopTimer(ref .mediaExportTimer)
        if let job = .mediaExportJob
        {
            .mediaExportJob = null
            job.cancel()
            job.task.wait()
            .releaseMediaExport(job)
        }
    }

    private mtd releaseMediaExport(job: *CaptureMediaExportJob)
    {
        job.executor.close()
        job.capture.releaseTextures(.app())
        Memory.delete(job.capture)
        Memory.delete(job)
    }

    // Follows the running export: shows its progress, stops it when the private recording it reads
    // left its mount, and finishes one that waited for a modal command.
    internal mtd superviseMediaExport()
        where ends any Application
        where ends any TimedReader
    {
        let job = .mediaExportJob
        if not job
        {
            .stopTimer(ref .mediaExportTimer)
            return
        }

        if job.landed
        {
            .landMediaExport(job)
            return
        }

        if job.capture.isPrivate() and
           not job.task.isCancelled() and
           not job.capture.privateSourceAvailable()
        {
            job.cancel()
        }

        .timeline?.layoutTrimControls()
    }

    // Finishes an export whose task ended. Replacing a private recording opens its document again,
    // which must wait for a modal command that may hold it.
    internal mtd landMediaExport(job: *CaptureMediaExportJob)
        where ends any TimedReader
    {
        // The export has read what it needs: its reader must not hold the recording, nor its mount.
        job.capture.closeMedia()
        job.landed = job.outcome == .Linked and job.capture.isPrivate() and .app().isInModalLoop()
        if not job.landed
        {
            .finishMediaExport(job)
        }
    }

    // Replaces the private recording with its export, and opens the result when the editor still
    // holds the recording. Edits made meanwhile would be lost with it: they keep the file as it is.
    private mtd replacePrivateSource(job: *CaptureMediaExportJob)
    {
        let current  = .editWnd.getCapture()
        let document = current and current.isPrivate() and Path.equals(current.linkedImage, job.target) ? current : null
        if document and (document.exportStamp != job.stamp or .editWnd.editView.textForm)
        {
            .reportFailure(appStrings().msg_RecordingEdited)
            return
        }

        // Every reader of the original closes before it is replaced.
        if document
        {
            .timeline?.forgetPrivateCapture()
            document.closeMedia()
        }

        catch job.staged.commit()
        {
            document?.openMedia()
            .reportFailure(appStrings().msg_FailedSaveFile, job.target)
            return
        }

        if document
        {
            .loadExternalMedia(job.target)
        }

        .confirm(appStrings().msg_Saved)
    }

    private mtd finishMediaExport(job: *CaptureMediaExportJob)
    {
        .mediaExportJob = null
        .stopTimer(ref .mediaExportTimer)
        defer
        {
            .releaseMediaExport(job)
            .updateCommandState()
            .placeTimeline()
        }

        let capture = job.capture
        if job.task.isCancelled()
        {
            if job.outcome == .Library
            {
                .libWnd.cancelExport()
            }

            return
        }

        // A private recording is not published once its source left the mount it came from.
        if capture.isPrivate() and not capture.privateSourceAvailable()
        {
            return
        }

        var failed = not job.error.isEmpty()
        if not failed and capture.isPrivate() and job.outcome == .Linked
        {
            .replacePrivateSource(job)
            return
        }

        if not failed
        {
            catch job.staged.commit()
            {
                failed = true
            }
        }

        if job.outcome == .Library and .libWnd.completeAsyncExport(capture.file, failed)
        {
            return
        }

        if failed
        {
            let message = job.outcome == .Clipboard ? appStrings().msg_FailedCopyCapture : appStrings().msg_FailedSaveFile
            .reportFailure(message, job.target)
            return
        }

        if job.outcome == .Clipboard and capture.isPrivate()
        {
            catch .offerPrivateFile(capture.linkedImage, job.target, capture.privateSource, temporary: true)
            {
                .reportFailure(appStrings().msg_FailedCopyCapture)
            }

            return
        }

        if job.outcome == .Clipboard
        {
            Clipboard.setFiles([job.target])
            .confirm(appStrings().msg_Copied)
            return
        }

        if capture.isPrivate()
        {
            .confirm(appStrings().msg_Saved)
            return
        }

        if job.outcome == .Linked
        {
            .linkExported(capture.file, job.target, job.stamp, job.revision)
        }

        .confirmSaved(job.target)
    }
}
