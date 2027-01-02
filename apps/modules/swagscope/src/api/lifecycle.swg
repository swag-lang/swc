#global public
#global namespace Viewer

using Core, Gui

// How often a viewer polls a background operation that does not tell it when it ends.
const BackgroundPollInterval: Time.Duration = 16_ms

// Reports whether a view is still doing work whose result has not reached the screen.
alias IsLoading = func||()->bool

// Reports whether unfinished work has left the viewer with no useful content to present.
alias NeedsLoadingOverlay = func||()->bool

// Names a phase of a viewer's opening work.
enum LoadingPhase
{
    Opening                  // The viewer is preparing to open its content.
    CopyingDocument          // The source is being copied into a readable snapshot.
    IndexingDocument         // The document structure is being read.
    ReadingFirstPage         // The first page is being decoded.
    ReadingImagePreview      // An early preview is being read.
    DecodingImage            // The image is being decoded.
    ExtractingResources      // The reader is preparing local resources from the document package.
    ReadingModel             // The 3D model file is being imported.
    PreparingGraphics        // The graphics device and renderer are opening.
    PreparingShaders         // The renderer is preparing shaders and graphics pipelines.
    PreparingEnvironment     // The renderer is baking the scene's lighting environment.
    PreparingMeshes          // The renderer is cooking mesh resources.
    PreparingTextures        // The renderer is cooking texture resources.
    PreparingFirstFrame      // The renderer is preparing the scene and its first visible frame.
}

// The current opening phase and its known progress.
struct LoadingProgress
{
    public
    {
        phase:   LoadingPhase     // The operation currently in progress.
        percent: s32 = -1         // Completed percentage from 0 to 100, or −1 without a known total.
        detail:  String           // Localized viewer text to show below Loading, or empty to use the phase's text.
    }
}

// Reads one consistent progress value without waiting for the worker or entering the GUI.
alias ReadLoadingProgress = func||()->LoadingProgress

// Requests release of a viewer's external resources without blocking the GUI thread.
//
// A false result means work is still stopping. That work must end with a [[Gui.TaskEvent]]
// delivered to the view or to one of its windows: the host asks again once such an event has
// been delivered, and never polls. The host destroys the document and its contributed chrome
// only after this callback returns true.
alias Retire = func||()->bool

// Configures optional progressive-loading and retirement behavior.
//
// Capture the concrete viewer pointer by value in each callback. The capture borrows the
// attached view; the host stops invoking these callbacks before destroying that view.
struct LifecycleApi
{
    public
    {
        isLoading:           maybe IsLoading               // Reports unfinished viewer work.
        needsLoadingOverlay: maybe NeedsLoadingOverlay     // Reports whether useful content is unavailable.
        readLoadingProgress: maybe ReadLoadingProgress     // Reports the phase and progress of the active wait.
        retire:              maybe Retire                  // Releases external resources before destruction.
    }
}

// Returns the lifecycle of a viewer whose background work is its one polled `load`.
//
// The viewer is loading, and has nothing to show yet, while that load is pending; it retires
// through its own `retire`, which must retire the load.
func loadLifecycle!{T}(view: *T)->LifecycleApi
{
    with var result: #returntype
    {
        .isLoading = func|view|()->bool => view.load.isPending()
        .needsLoadingOverlay = func|view|()->bool => view.load.isPending()
        .retire    = func|view|()->bool => view.retire()
    }

    return result
}

// The half of a background operation that does not depend on what it produces.
//
// Whether work is running, and waiting for it to end, are the same questions whatever the worker
// loads. Naming them separately lets the host presentation and a deterministic test hold an
// operation without naming the value behind it.
//
// An operation submitted for an owner window tells that window when the work ends: the window
// receives a [[Gui.TaskEvent]], which [[Viewer.BackgroundOperation.claim]] recognizes. Nothing
// polls.
struct BackgroundOperation
{
    task:    Swag.Task      // The scheduled work; borrowed by the runtime until it completes.
    started: bool           // Whether the runtime owns this operation, or its result is not collected yet.
    owner:   maybe *Wnd     // The window waiting for the end of the work; null when nobody waits for it.
}

impl BackgroundOperation
{
    // Submits `body`. When `owner` is given, it receives a [[Gui.TaskEvent]] once the work ends.
    //
    // `Background` priority shares the runtime's adaptive admission budget; use it for speculative
    // work such as thumbnails. Work the reader explicitly requested keeps normal priority.
    // `executor` keeps work on its own thread; its owner starts it before submission and closes it
    // after this operation has finished.
    mtd submit(body: func||(), owner: maybe *Wnd = null, priority = Swag.TaskPriority.Normal, executor: maybe *Swag.Executor = null)
        where .owner keeps owner
        where .task keeps body
        where .task keeps owner
        where executor keeps me
    {
        Swag.assert(not .started)
        .started = true
        .owner   = owner
        .task.submit(body, owner ? owner.taskNotifier(ref .task) : null, priority: priority, executor: executor)
    }

    // Reports whether a started operation has finished running on its worker.
    mtd const isDone()->bool => .started and .task.isDone()

    // Blocks until the worker has released the operation.
    //
    // The owner window waits for its [[Gui.TaskEvent]] instead; this is for a caller that has
    // nothing to do until the result exists, such as teardown or a test.
    mtd wait()
    {
        if not .started
        {
            return
        }

        .task.wait()
        .started = false
    }

    // Cancels the work and blocks until the worker has released the operation.
    //
    // `executor` runs this work alone. A file operation that holds it, such as a path on a drive that
    // does not answer, is abandoned rather than waited for.
    mtd stop(executor: *Swag.Executor)
    {
        if not .started
        {
            return
        }

        .task.cancel()
        while not .task.isDone()
        {
            discard executor.interrupt()
            Threading.Thread.sleep(1_ms)
        }

        .wait()
    }

    // Reports whether the owner still waits for the operation, which is what a viewer reports as
    // loading.
    mtd const isPending()->bool => .owner != null

    // Returns whether `evt` reports the end of this operation; the owner then stops waiting for it.
    mtd claim(evt: *TaskEvent)->bool
    {
        if evt.task != ref .task or .owner == null or not .isDone()
        {
            return false
        }

        .owner = null
        return true
    }

    // Stops waiting for the operation, whatever the worker still does.
    mtd abandon()
    {
        .owner = null
    }
}

// Owns the result of one scheduled value-producing operation.
//
// The worker borrows this object until the work is done. Its owner therefore exposes the
// operation through [[Viewer.Retire]] and is destroyed only after `retire` succeeds.
// [[Swag.Task]] may run the work during submission or while waiting; a separate worker
// thread is not guaranteed.
struct BackgroundLoad!{T}
{
    task:      Swag.Task!{T}     // The scheduled work and its outcome.
    started:   bool              // Whether the runtime owns this load, or its result is not collected yet.
    owner:     maybe *Wnd        // The window waiting for the end of the load; null when nobody waits for it.
    retiring:  bool              // Whether the owner has requested cancellation and will discard the outcome.
    fileName:  String
    late load: func(string)->T fail
}

impl BackgroundLoad
{
    // Starts `load` for `fileName` after any previous load has been collected.
    //
    // When `owner` is given, it receives a [[Gui.TaskEvent]] once the load ends, which
    // [[Viewer.BackgroundLoad.claim]] recognizes. [[Viewer.BackgroundLoad.finish]] then hands over
    // the value, or the failure as a message.
    mtd start(fileName: string, load: func(string)->T fail, owner: maybe *Wnd = null)
    {
        Swag.assert(not .started)
        .fileName = fileName
        .load     = load

        let operation = me
        .start(func|operation|()->T fail => try operation.load(operation.fileName), owner)
    }

    // Starts a fallible load that captures its own inputs. The owner receives the completion
    // event and takes the result through [[Viewer.BackgroundLoad.finish]]. An optional executor
    // runs the load on its own started thread.
    mtd start(body: func||()->T fail, owner: maybe *Wnd = null, executor: maybe *Swag.Executor = null)
    {
        Swag.assert(not .started)
        .started  = true
        .owner    = owner
        .retiring = false
        .task.submit(body, owner ? owner.taskNotifier(ref .task) : null, executor: executor)
    }

    // Reports whether a started load has finished running on its worker.
    mtd const isDone()->bool => .started and .task.isDone()

    // Reports whether the load still has an owner, including while cancellation is pending.
    mtd const isPending()->bool => .owner != null

    // Returns whether `evt` reports the end of this load; the owner then stops waiting for it.
    mtd claim(evt: *TaskEvent)->bool
    {
        if evt.task != ref .task or .owner == null or .retiring or not .isDone()
        {
            return false
        }

        .owner = null
        return true
    }

    // Moves the loaded value into `value` and returns the failure message.
    //
    // The load must be done. The message is empty when the load succeeded.
    mtd finish(value: *T)->String => .finishDiagnostic(value).text()

    // Takes the completed value or its owned diagnostic.
    //
    // The load must be done. On success the method moves the result into `value` and returns
    // [[Viewer.FailureKind.None]]. A failure leaves `value` alone.
    mtd finishDiagnostic(value: *T)->FailureDiagnostic
    {
        Swag.assert(.isDone())
        .started = false
        .owner   = null
        var loadError: Swag.Error
        catch { deref value = try .task.take() } into loadError
        return FailureDiagnostic.fromError(loadError.value())
    }

    // Asks the load to stop, and reports when the worker has let go of this object so it can be
    // destroyed without waiting on the GUI thread.
    //
    // Suppresses results immediately and clears the owner once retirement completes.
    mtd retire()->bool
    {
        .retiring = true
        .task.cancel()
        if .task.isPending()
        {
            return false
        }

        .started = false
        .owner   = null
        return true
    }

    mtd opDrop()
    {
        .task.cancel()
        .task.wait()
    }
}

// Creates a centered loading message that fills its parent until the reader has content.
func createLoadingLabel(parent: *Wnd, message: string)->*Label
    where result from nothing
    where ends parent.children
{
    with let label = Label.create(parent, message, {}, null, .WordWrap)
    {
        .dockStyle       = .Center
        .backgroundStyle = .View
        .setTextAlignment(.Center, .Center)
    }

    return label
}
