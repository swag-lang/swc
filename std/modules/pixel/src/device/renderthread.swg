#global public

using Core, Core.Math

// Reports a backend failure with a message copied into the calling thread's error storage.
//
// The original backend type is named in the message; its thread-local error object is not exposed.
struct RenderThreadError
{
    public using base: Swag.BaseError     // Message owned by the calling thread's error allocator.
}

// Executes renderer operations on one dedicated thread, with at most one pending presentation.
//
// Call `start` before creating contexts, and access the borrowed backend only through this
// adapter until `close`. The backend and this nonmoving adapter must outlive their contexts.
// Drawing and resource operations are synchronous: painter commands, fonts, and image data
// are never retained after those calls. Only `end` returns before the backend has finished.
// Before recording another frame, poll `isReady` and coalesce invalidations while it is false.
// Other operations wait for the pending presentation; destruction therefore drains it too.
// The backend's `end` must not access its font cache, which the caller may use while presenting.
// Fallible backend calls report [[Pixel.RenderThreadError]], with an owned message transferred
// to the caller's error storage instead of exposing the backend's thread-local error object.
//
// ```swag
// var backend: RenderCpu
// var worker: RenderThread
// worker.start(ref backend)
// defer worker.close()
// let renderer: IRenderer = ref worker
// var context = try renderer.createContext(null, 32, 32)
// defer renderer.deleteContext(ref context)
// renderer.init()
// renderer.begin(context)
// renderer.end()
// worker.wait()
// ```
#[Swag.Opaque, Swag.NoCopy, Swag.ReflectPublic]
struct RenderThread
{
    private
    {
        late backend:        IRenderer
        thread:              Threading.Thread
        requested:           Sync.Event
        completed:           Sync.Event
        callback:            maybe func||()
        requestSerial:       u64
        completedSerial:     Swag.AtomicValue!{u64}
        completionStatus:    Sync.EventStatus
        stopping:            bool
        nativeWindow:        bool
        late fonts:          *FontCache
        presentMicroseconds: u64
    }
}

impl RenderThread
{
    // Starts the worker before the borrowed `backend` has created any native contexts.
    //
    // The caller must serialize all adapter calls on its own thread. The backend must support
    // creation and use on a worker thread. Failure to start a native thread raises a panic.
    mtd start(backend: IRenderer)
        where .backend keeps backend
        where ends .thread
    {
        Swag.assert(not .thread.isValid(), "render worker is already running")
        .backend          = backend
        .nativeWindow     = backend.needsNativeWindow()
        .fonts            = backend.fontCache()
        .stopping         = false
        .requestSerial    = 0
        .completionStatus = {}
        .completedSerial.store(0)
        .requested.init()
        .completed.init(manual: true, initState: true)
        expect .thread.init(ref worker, me)
        expect .thread.start()
    }

    // Reports whether the worker has been started and not yet closed.
    mtd const isStarted()->bool => .thread.isValid()

    // Reports whether another frame can start without waiting for presentation.
    //
    // Before start and after close this returns true. It never consumes the completion signal.
    public mtd isReady()->bool => not .isStarted() or .completedSerial.load() == .requestSerial

    // Waits until the pending presentation is complete; does nothing before start or after close.
    //
    // A native wait or completion-signal failure is consumed once, after the worker releases
    // borrowed state, then panics in every build configuration.
    // When both fail, the wait failure takes precedence.
    mtd wait()
    {
        if not .isStarted()
        {
            return
        }

        var status: Sync.EventStatus
        if .completedSerial.load() != .requestSerial
        {
            status = .completed.waitStatus()

            // The ticket is published after the native completion signal. Even a failed wait
            // cannot release the caller while this request still uses its borrowed state.
            while .completedSerial.load() != .requestSerial {}
        }

        .reportCompletion(status)
    }

    // Returns and clears the accumulated backend presentation duration, in microseconds.
    //
    // Returns zero without clearing the value while busy. The value sums backend `end` calls since
    // the previous ready read; it does not measure input-to-display latency.
    mtd takePresentMicroseconds()->u64
    {
        if not .isReady()
        {
            return 0
        }

        let result = .presentMicroseconds
        .presentMicroseconds = 0
        return result
    }

    // Drains pending work and joins the worker. Delete all renderer contexts before calling it.
    //
    // Repeated calls do nothing. The adapter may subsequently be started with another backend.
    mtd close()
        where ends .thread
    {
        if not .isStarted()
        {
            return
        }

        .wait()
        .stopping = true
        .requested.signal()
        .thread.wait()
        .requested.release()
        .completed.release()
    }

    // Drains and joins any worker still owned by this adapter.
    mtd opDrop() { .close() }
}

private impl RenderThread
{
    func worker(thread: *const Threading.Thread)
    {
        let owner = cast(*RenderThread, unwrap thread.userParam)
        while true
        {
            owner.requested.wait()
            if owner.stopping
            {
                return
            }

            let serial = owner.requestSerial
            if owner.callback
            {
                owner.callback()
            }
            else
            {
                var watch: Time.Stopwatch
                watch.start()
                owner.backend.end()
                owner.presentMicroseconds += watch.elapsedMicroseconds()
            }

            // Clear borrowed captures before publishing completion. The caller can immediately
            // reuse their storage or reset the event for the next request after this signal.
            owner.callback = null
            Memory.releaseTemporaryAllocations()
            owner.publishCompletion(serial, ref owner.completed)
        }
    }

    mtd publishCompletion(serial: u64, completion: *Sync.Event)
    {
        .completionStatus = completion.signalStatus()

        // Publish the status with the ticket, after the native signal. No worker-side hook
        // may run afterward: the caller can already have published its next borrowed callback.
        .completedSerial.store(serial)
    }

    mtd reportCompletion(waitStatus: Sync.EventStatus)
    {
        let signalStatus = .completionStatus
        .completionStatus = {}

        // Consume before reporting so the panic hook observes the retired request.
        if not waitStatus.isSuccess()
        {
            expect waitStatus.raise()
        }
        else
        {
            expect signalStatus.raise()
        }
    }

    mtd execute(callback: func||())
    {
        .execute(callback, ref .completed)
    }

    #[Swag.Trusted("The worker drops the callback before this call returns, and the interface says what its methods do")]
    mtd execute(callback: func||(), completion: *Sync.Event)
    {
        Swag.assert(.isStarted(), "render worker has not been started")
        .wait()
        .completed.reset()
        .requestSerial += #wrap 1
        let serial = .requestSerial
        .callback = callback
        let signalStatus = .requested.signalStatus()
        if signalStatus.isSuccess()
        {
            let waitStatus = completion.waitStatus()
            while .completedSerial.load() != serial {}
            .callback = null
            .reportCompletion(waitStatus)
        }
        else
        {
            .callback = null

            // No request was published. Restore the completed ticket and native signal so
            // a later wait or close cannot wait forever for work the worker never received.
            .requestSerial    -= #wrap 1
            .completionStatus = {}

            // The request failure takes precedence if restoring the native signal also fails.
            discard .completed.signalStatus()
        }

        expect signalStatus.raise()
    }

    // Runs setup or dispatch synchronously on the backend's owner thread.
    internal mtd executeFallible(callback: func||() fail) fail
    {
        var message: String
        var failed = false
        .execute(func|ref callback, ref message, ref failed|()
        {
            catch callback() as e
            {     // Never transfer a borrowed message or error-allocator pointer between contexts.
                message = Format.toString("%: %", Swag.kindOf(e).name orelse "backend", Errors.message(e))
                failed  = true
            }
        })
        if failed
        {
            fail RenderThreadError{Errors.mkString(message.toString())}
        }
    }
}

impl IRenderer for RenderThread
{
    mtd const impl needsNativeWindow()->bool => .nativeWindow
    mtd impl fontCache()->*FontCache         => .fonts

    mtd impl createContext(renderHandle: maybe *const void, width, height: s32, shared: maybe *RenderContext = null)->RenderContext fail
        where result from renderHandle
        where me keeps renderHandle
    {
        var result: #returntype
        try .executeFallible(func|me, renderHandle, width, height, shared, ref result|() fail { result = try me.backend.createContext(renderHandle, width, height, shared) })
        return result
    }

    mtd impl deleteContext(context: *RenderContext)
        where ends context.data
    {
        .execute(func|me, context|() { me.backend.deleteContext(context) })
    }

    mtd impl init() { .execute(func|me|() { me.backend.init() }) }
    mtd impl setCurrentContext(rc: RenderContext) { .execute(func|me, ref rc|() { me.backend.setCurrentContext(rc) }) }
    mtd impl begin(rc: RenderContext) { .execute(func|me, ref rc|() { me.backend.begin(rc) }) }

    mtd impl end()
    {
        Swag.assert(.isStarted(), "render worker has not been started")
        .wait()
        .completed.reset()
        .requestSerial += #wrap 1

        // An empty callback is an owned present request: no stack capture survives this call.
        let status = .requested.signalStatus()
        if not status.isSuccess()
        {
            .requestSerial    -= #wrap 1
            .completionStatus = {}
            discard .completed.signalStatus()
        }

        expect status.raise()
    }

    mtd impl clear() { .execute(func|me|() { me.backend.clear() }) }

    mtd impl targetSize()->{ width, height: s32 }
    {
        var result: #returntype
        .execute(func|me, ref result|() { result = me.backend.targetSize() })
        return result
    }

    mtd impl setScissorRect(rect: Math.Rectangle) { .execute(func|me, ref rect|() { me.backend.setScissorRect(rect) }) }
    mtd impl resetScissorRect() { .execute(func|me|() { me.backend.resetScissorRect() }) }

    mtd impl draw(painter: *Painter) fail
    {
        try .executeFallible(func|me, painter|() fail { try me.backend.draw(painter) })
        painter.markSubmitted()
    }

    mtd impl bindRenderTarget(target: *RenderTarget, vp: maybe *Math.Rectangle = null)
        where me keeps target
    {
        .execute(func|me, target, vp|() { me.backend.bindRenderTarget(target, vp) })
    }

    mtd impl readRenderTarget(target: *const RenderTarget, x, y, width, height: s32)->Image
    {
        var result: #returntype
        .execute(func|me, target, x, y, width, height, ref result|() { result = me.backend.readRenderTarget(target, x, y, width, height) })
        return result
    }

    mtd impl unbindRenderTargetToImage(x, y, width, height: s32)->Image
    {
        var result: #returntype
        .execute(func|me, x, y, width, height, ref result|() { result = me.backend.unbindRenderTargetToImage(x, y, width, height) })
        return result
    }

    mtd impl unbindRenderTarget() { .execute(func|me|() { me.backend.unbindRenderTarget() }) }

    mtd impl createRenderTarget(width, height: s32)->RenderTarget
    {
        var result: #returntype
        .execute(func|me, width, height, ref result|() { result = me.backend.createRenderTarget(width, height) })
        return result
    }

    mtd impl deleteRenderTarget(target: *RenderTarget) { .execute(func|me, target|() { me.backend.deleteRenderTarget(target) }) }

    mtd impl addImage(image: Image)->Texture
    {
        var result: #returntype
        .execute(func|me, ref image, ref result|() { result = me.backend.addImage(image) })
        return result
    }

    mtd impl importExternalImage(image: ExternalImage)->Texture fail
    {
        var result: #returntype
        try .executeFallible(func|me, ref image, ref result|() fail { result = try me.backend.importExternalImage(image) })
        return result
    }

    mtd impl acquireExternalImage(texture: Texture, hold: bool = false) fail
    {
        try .executeFallible(func|me, ref texture, hold|() fail { try me.backend.acquireExternalImage(texture, hold) })
    }

    mtd impl releaseExternalImage(texture: Texture) fail
    {
        try .executeFallible(func|me, ref texture|() fail { try me.backend.releaseExternalImage(texture) })
    }

    mtd impl addImage(view: *const YuvPlanarView)->Texture
    {
        var result: #returntype
        .execute(func|me, view, ref result|() { result = me.backend.addImage(view) })
        return result
    }

    mtd impl updateTexture(texture: Texture, view: *const YuvPlanarView)->bool
    {
        var result: bool
        .execute(func|me, ref texture, view, ref result|() { result = me.backend.updateTexture(texture, view) })
        return result
    }

    mtd impl addImage(view: *const HdrPlanarView)->Texture
    {
        var result: #returntype
        .execute(func|me, view, ref result|() { result = me.backend.addImage(view) })
        return result
    }

    mtd impl updateTexture(texture: Texture, view: *const HdrPlanarView)->bool
    {
        var result: bool
        .execute(func|me, ref texture, view, ref result|() { result = me.backend.updateTexture(texture, view) })
        return result
    }

    mtd impl updateTexture(texture: Texture, pixels: *const u8)->bool
    {
        var result: bool
        .execute(func|me, ref texture, pixels, ref result|() { result = me.backend.updateTexture(texture, pixels) })
        return result
    }

    mtd impl readTexturePixels(texture: Texture, pixelFormat: PixelFormat)->Array!{u8}
    {
        var result: #returntype
        .execute(func|me, ref texture, pixelFormat, ref result|() { result = me.backend.readTexturePixels(texture, pixelFormat) })
        return result
    }

    mtd impl removeTexture(texture: *Texture) { .execute(func|me, texture|() { me.backend.removeTexture(texture) }) }
    mtd impl translateTransform(x, y: f32) { .execute(func|me, x, y|() { me.backend.translateTransform(x, y) }) }
    mtd impl rotateTransform(angle: Angle) { .execute(func|me, ref angle|() { me.backend.rotateTransform(angle) }) }
    mtd impl rotateTransform(angle: Angle, centerX, centerY: f32) { .execute(func|me, ref angle, centerX, centerY|() { me.backend.rotateTransform(angle, centerX, centerY) }) }
    mtd impl scaleTransform(x, y: f32) { .execute(func|me, x, y|() { me.backend.scaleTransform(x, y) }) }
    mtd impl scaleTransform(scale: f32) { .execute(func|me, scale|() { me.backend.scaleTransform(scale) }) }
    mtd impl resetTransform() { .execute(func|me|() { me.backend.resetTransform() }) }

    mtd impl acquireRenderTarget(width, height: s32)->*RenderTarget
    {
        var result: maybe *RenderTarget
        .execute(func|me, width, height, ref result|() { result = me.backend.acquireRenderTarget(width, height) })
        return unwrap result
    }

    mtd impl releaseRenderTarget(target: maybe *RenderTarget)
        where me keeps target
        where ends target
    {
        .execute(func|me, target|() { me.backend.releaseRenderTarget(target) })
    }
}
