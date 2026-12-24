#global private

using Core, Gui

func lifecycleTestLoad(fileName: string)->s32 fail
{
    if fileName == "success"
    {
        return 42
    }

    fail Errors.InvalidFormatError{Errors.mkString(fileName)}
}

// The worker's caught value has ended before finish reads its independently owned message.
#test
{
    var load: Viewer.BackgroundLoad!{s32}
    load.start("worker-owned failure", ref lifecycleTestLoad)
    load.task.wait()
    var value: s32
    let failure = load.finish(ref value)
    Swag.require(failure == failureShape(appStrings().ui_FailureFormat, "worker-owned failure"))
    Swag.require(not load.started)

    load.start("success", ref lifecycleTestLoad)
    load.task.wait()
    let success = load.finish(ref value)
    Swag.require(success.isEmpty() and value == 42)

    load.start("replacement failure", ref lifecycleTestLoad)
    load.task.wait()
    let replacement = load.finish(ref value)
    Swag.require(replacement == failureShape(appStrings().ui_FailureFormat, "replacement failure"))
    Swag.require(failure == failureShape(appStrings().ui_FailureFormat, "worker-owned failure"))

    load.start("typed failure", ref lifecycleTestLoad)
    load.task.wait()
    let diagnostic = load.finishDiagnostic(ref value)
    Swag.require(diagnostic.kind == .InvalidContent and diagnostic.detail == "typed failure" and value == 42)

    load.start("success", ref lifecycleTestLoad)
    load.task.wait()
    let completed = load.finishDiagnostic(ref value)
    Swag.require(completed.kind == .None and completed.text().isEmpty() and value == 42)
    Swag.require(diagnostic.detail == "typed failure")
}

struct SnapshotRetirementGate
{
    entered:   Sync.Event
    release:   Sync.Event
    cancelled: u32
}

// The 3D viewer reports actual cook activity and returns to the first-frame wait when it ends.
#test
{
    var model: Viewers.Model.ModelView
    Swag.require(model.rendererLoadingProgress(.None, {}).phase == .PreparingGraphics)
    Swag.require(model.rendererLoadingProgress(.Shaders, {}).phase == .PreparingShaders)
    Swag.require(model.rendererLoadingProgress(.Upload, {environment: {cooking: 1}}).phase == .PreparingEnvironment)

    let hardware = model.rendererLoadingProgress(.None, {pipelines: {cooking: 1}, pipelineName: String.from("Probe trace (hardware)")})
    Swag.require(hardware.percent == -1 and hardware.detail == appStrings().ui_PreparingHardwareProbePipeline)
    let bvh = model.rendererLoadingProgress(.None, {pipelines: {cooking: 1}, pipelineName: String.from("Ray tracing acceleration structures")})
    Swag.require(bvh.detail == appStrings().ui_PreparingAccelerationStructures)
    let other = model.rendererLoadingProgress(.None, {pipelines: {cooking: 1}, pipelineName: String.from("material depth")})
    Swag.require(other.detail == Format.toString(appStrings().ui_PreparingNamedPipeline, "material depth"))
    let rendering = model.rendererLoadingProgress(.None, {pipelines: {cooked: 2}})
    Swag.require(rendering.phase == .PreparingFirstFrame and
                 rendering.percent == -1 and
                 rendering.detail.isEmpty())
}

// A PDF publishes its real phase. Replacement retires its worker and clears the old wait.
#test
{
    if Swag.jit()
    {
        return
    }

    var gate: SnapshotRetirementGate
    gate.entered.init(manual: true)
    gate.release.init(manual: true)
    var host: Testing.HeadlessHost
    host.setup(720, 520)
    registerAppStrings(ref host.app.resources)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openFile(scopeTestFixturePath("pdf/sample.pdf"), remember: false)
    completeQueuedViewerFile(ref host, window)

    let active   = ref window.instances[window.activeChoiceIndex]
    let progress = unwrap active.readLoadingProgress
    let decoded  = progress()
    Swag.require(decoded.phase == .ReadingFirstPage and decoded.percent == -1)

    let panel = assume cast(*Viewers.PdfDocument.Panel, window.currentView)
    let held  = ref gate
    panel.load.start(func|held|()->Viewers.PdfDocument.ViewerContent fail
    {
        held.entered.signal()
        held.release.wait()
        if Swag.isCancelled()
        {
            Atomic.set(ref held.cancelled, 1)
            fail File.SnapshotCopyCancelledError{}
        }

        return {}
    },
                     panel)
    defer gate.release.signal()
    gate.entered.wait()

    var reads:  u32
    var detail: String
    active.readLoadingProgress = func|ref reads, ref detail|()->Viewer.LoadingProgress
    {
        reads += 1
        return {phase: .CopyingDocument, percent: 42, detail}
    }

    window.updateLoadingIndicator()
    expireViewerLoadingDelay(window)
    let overlay = window.loadingOverlay
    Swag.require(overlay.isLocallyVisible())
    Swag.require(overlay.label.text() == "Loading")
    Swag.require(overlay.detail.text() == Format.toString("Copying the file %", Viewer.zoomText(42)))
    Swag.require(overlay.detail.isLocallyVisible() and overlay.detail.position.y > overlay.label.position.bottom())
    Swag.require(overlay.detail.position.right() <= overlay.card.clientRect().right())
    expect window.appearanceButton.setAppearanceLanguage("fr", notify: true)
    Swag.require(overlay.label.text() == "Chargement")
    Swag.require(overlay.detail.text() == "Copie du fichier 42 %", overlay.detail.text())
    detail = "Ouverture de la copie du fichier..."
    window.updateLoadingIndicator()
    Swag.require(overlay.detail.text() == "Ouverture de la copie du fichier 42 %", overlay.detail.text())
    overlay.cover({0, 0, 144, 120})
    Swag.require(overlay.card.position.x >= 0 and overlay.card.position.right() <= 144)
    Swag.require(overlay.card.position.y >= 0 and overlay.card.position.bottom() <= 120)
    Swag.require(overlay.detail.position.right() <= overlay.card.clientRect().right())
    Swag.require(overlay.detail.position.bottom() <= overlay.card.clientRect().bottom())
    expect window.appearanceButton.setAppearanceLanguage(ReferenceLanguage, notify: true)

    let polls = reads
    window.openFile(scopeTestFixturePath("md/sample.md"), remember: false)
    window.updateLoadingIndicator()
    Swag.require(reads == polls, "the replacement must not poll the retiring viewer")
    Swag.require(overlay.label.text() == "Opening sample.md", overlay.label.text())
    Swag.require(not overlay.detail.text().count and not overlay.detail.isLocallyVisible())

    host.fireTimer(window.startupTimer)
    window.choiceLoad.task.wait()
    host.pump()
    Swag.require(window.awaitingRetirement and panel.load.task.isCancelled() and panel.load.task.isPending())
    Swag.require(reads == polls)

    gate.release.signal()
    completeQueuedViewerFile(ref host, window)
    Swag.require(Atomic.get(ref gate.cancelled) == 1 and reads == polls)
    Swag.require(window.currentView != null and not (window.currentView is ViewerErrorView))
    Swag.require(overlay.progress.phase == .Opening and overlay.progress.percent == -1)
}
