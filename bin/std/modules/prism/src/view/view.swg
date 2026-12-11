#global public

using Core, Core.Math

// What the owner of a view last asked to see.
private struct FrameRequest
{
    camera:     OrbitCamera
    width:      u32
    height:     u32
    background: Vector4
    serial:     u64
}

// Renders one scene on a dedicated thread with its own device, for a user interface.
//
// The owner hands over a scene with [[Prism.View.setScene]], asks for frames with
// [[Prism.View.request]], and collects them with [[Prism.View.takeFrame]] without ever waiting
// for the GPU. Only the latest request is drawn: a request made while a frame renders replaces
// any earlier one still waiting. The device lives on the view's thread, so the view never
// touches the graphics context of the caller. Call every method from one thread.
#[Swag.Opaque, Swag.NoCopy]
struct View
{
    thread: Threading.Thread
    wake:   Sync.Event          // Signaled when the owner leaves work for the worker.
    ready:  Sync.Event          // Signaled when the worker started, or published a frame.
    mutex:  Swag.Mutex          // Guards every field below.

    stopping:     bool
    scene:        maybe *Scene     // Scene waiting to be uploaded, owned.
    wanted:       FrameRequest
    requested:    bool
    serial:       u64
    frame:        Pixel.Image
    frameSerial:  u64
    framePending: bool
    failure:      String           // Why the device or the last frame failed.
}

impl View
{
    // Starts the view's thread and opens its device there.
    //
    // Fails, without leaving a thread behind, when no device can be opened.
    func open()->*View fail
    {
        let result = Memory.new!{View}()
        defer #fail Memory.delete(result)
        result.wake.init()
        result.ready.init()
        try result.thread.init(ref worker, result)
        try result.thread.start()

        result.ready.wait()
        if not result.failure.isEmpty()
        {
            result.thread.wait()
            fail Swag.SystemError{Errors.mkString(result.failure)}
        }

        return result
    }

    // Stops the thread, releases the device, and deletes the view.
    func close(view: *View)
    {
        scope
        {
            Sync.scopedLock(ref view.mutex)
            view.stopping = true
        }

        view.wake.signal()
        view.thread.wait()
        Memory.delete(view)
    }

    mtd opDrop()
    {
        if .scene
        {
            Memory.delete(.scene)
        }
    }

    // Hands `scene` to the view's thread, which uploads it before the next frame.
    mtd setScene(scene: #move Scene)
    {
        let owned = Memory.new!{Scene}()
        deref owned = #move scene

        Sync.scopedLock(ref .mutex)
        if .scene
        {
            Memory.delete(.scene)
        }

        .scene = owned
        .wake.signal()
    }

    // Asks for a frame of `width` by `height` pixels seen from `camera`, cleared to `background`.
    //
    // Returns at once with the serial number the frame will carry. `background` is a display color.
    #[Swag.Discardable]
    mtd request(camera: OrbitCamera, width, height: u32, background: Vector4)->u64
    {
        Sync.scopedLock(ref .mutex)
        .serial    += 1
        .wanted    = {camera, Math.max(width, 1), Math.max(height, 1), background, .serial}
        .requested = true
        .wake.signal()
        return .serial
    }

    // Returns the newest frame rendered since the last call, or an empty image when there is none.
    mtd takeFrame()->Pixel.Image
    {
        Sync.scopedLock(ref .mutex)
        if not .framePending
        {
            return {}
        }

        .framePending = false
        return #move .frame
    }

    // Requests a frame and waits for it, for callers that can block.
    //
    // Fails with the renderer's message when the frame cannot be drawn.
    mtd render(camera: OrbitCamera, width, height: u32, background: Vector4)->Pixel.Image fail
    {
        let serial = .request(camera, width, height, background)
        while true
        {
            .ready.wait()
            Sync.scopedLock(ref .mutex)
            if .frameSerial >= serial
            {
                if not .failure.isEmpty()
                {
                    fail Swag.SystemError{Errors.mkString(.failure)}
                }

                .framePending = false
                return #move .frame
            }
        }

        unreachable
    }
}

private impl View
{
    func worker(thread: *const Threading.Thread)
    {
        let view = cast(*View, unwrap thread.userParam)
        let device = catch openDevice() as error
        {
            view.failure = Format.toString("cannot open a graphics device: %", Errors.message(error))
            view.ready.signal()
            return
        }

        defer closeDevice(device)

        var renderer = catch Renderer.create(device) as error
        {
            view.failure = Format.toString("cannot prepare the 3D renderer: %", Errors.message(error))
            view.ready.signal()
            return
        }

        view.ready.signal()

        var scene:  Scene
        var target: TargetHandle
        var width, height: u32
        defer device.destroyTarget(target)

        while true
        {
            view.wake.wait()

            // Take the work out of the shared fields, then render without the lock.
            var newScene: maybe *Scene
            var request:  FrameRequest
            var requested = false
            scope
            {
                Sync.scopedLock(ref view.mutex)
                if view.stopping
                {
                    return
                }

                newScene       = view.scene
                view.scene     = null
                request        = view.wanted
                requested      = view.requested
                view.requested = false
            }

            var failure: String
            if newScene
            {
                scene = #move deref newScene
                Memory.delete(newScene)
                catch renderer.upload(ref scene) as error
                {
                    failure = Format.toString("cannot upload the scene: %", Errors.message(error))
                }
            }

            if not requested
            {
                continue
            }

            var frame: Pixel.Image
            if failure.isEmpty()
            {
                catch
                {
                    if request.width != width or request.height != height
                    {
                        // Forget the old target first: a failed creation must not leave it named.
                        device.destroyTarget(target)
                        target = {}
                        width  = 0
                        height = 0
                        target = try device.createTarget({width: request.width, height: request.height, samples: 4})
                        width  = request.width
                        height = request.height
                    }

                    let aspect = cast(f32, request.width) / request.height
                    try renderer.render(ref scene, request.camera, target, aspect, request.background)
                    frame = try device.readTarget(target)
                } as error
                {
                    failure = Format.toString("cannot render the scene: %", Errors.message(error))
                }
            }

            Sync.scopedLock(ref view.mutex)
            view.frame        = #move frame
            view.frameSerial  = request.serial
            view.framePending = true
            view.failure      = #move failure
            view.ready.signal()
        }
    }
}
