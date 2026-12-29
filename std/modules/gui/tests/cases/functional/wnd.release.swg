#global private

using Core

var g_Released: u32     // Counted fields that were dropped.

// Counts its own release.
struct Counted { value: u32 }

impl Counted
{
    mtd opDrop() { g_Released += 1 }
}

// A window type without its own `IWnd`, which takes the one of the window that it embeds.
struct PlainWindow
{
    using frame: FrameWnd
    counted:     Counted
}

struct OwnWindow
{
    using frame: FrameWnd
    counted:     Counted
}

impl IWnd for OwnWindow {}

// The window is not at the start of the object that has it.
struct LateWindow
{
    counted:   Counted
    using wnd: Wnd
}

// A window is released with all the fields of its type, whatever type answers its events.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 120)
    g_Released = 0
    Wnd.create!{PlainWindow}(ref host.root).destroy()
    Swag.require(g_Released == 0)
    host.app.runFrame()
    Swag.require(g_Released == 1)

    Wnd.create!{OwnWindow}(ref host.root).destroy()
    host.app.runFrame()
    Swag.require(g_Released == 2)

    Wnd.create!{LateWindow}(ref host.root).destroy()
    host.app.runFrame()
    Swag.require(g_Released == 3)

    // A child goes with its parent.
    let parent = Wnd.create!{PlainWindow}(ref host.root)
    discard Wnd.create!{PlainWindow}(parent)
    parent.destroy()
    host.app.runFrame()
    Swag.require(g_Released == 5)
}

var g_Gate:       Swag.AtomicFlag     // Lets the task of a `Worker` end.
var g_TaskEvents: u32

// A window whose task only ends while the window is being released.
struct Worker
{
    using wnd: Wnd
    task:      Swag.Task
}

impl Worker
{
    mtd opDrop() { discard g_Gate.raise() }
}

impl IWnd for Worker
{
    mtd impl onTaskEvent(_: *TaskEvent) { g_TaskEvents += 1 }
}

func startWorker(host: *Testing.HeadlessHost)->*Worker
{
    g_Gate       = {}
    g_TaskEvents = 0
    let worker = Wnd.create!{Worker}(ref host.root)
    worker.task.submit(func()
    {
        while not g_Gate.isRaised()
        {
            Threading.Thread.sleep(1_ms)
        }
    },
                       worker.taskNotifier(ref worker.task))
    return worker
}

// A task that ends while its window is released tells nobody.
#test
{
    if Swag.workerCount() == 0
    {
        return
    }

    var host: Testing.HeadlessHost
    host.setup(200, 120)
    let worker = startWorker(ref host)
    worker.destroy()
    host.app.runFrame()
    Swag.require(g_Gate.isRaised() and host.app.pendingTaskNotifications.load() == 0)
    Swag.require(host.app.postedEvents.isEmpty() and host.app.taskTargets.isEmpty())
    host.app.runFrame()
    Swag.require(g_TaskEvents == 0)
}

// The end of one window forgets its own tasks only.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 120)
    g_TaskEvents = 0
    let first        = Wnd.create!{Worker}(ref host.root)
    let second       = Wnd.create!{Worker}(ref host.root)
    let notifyFirst  = first.taskNotifier(ref first.task)
    let notifySecond = second.taskNotifier(ref second.task)
    first.destroy()
    host.pumpDestroyEvents()
    notifyFirst()
    notifySecond()
    Swag.require(host.app.postedEvents.count == 1 and host.app.taskTargets.isEmpty())
    host.pumpPostedEvents()
    Swag.require(g_TaskEvents == 1)

    // A hidden window still learns that its task ended.
    let notifyHidden = second.taskNotifier(ref second.task)
    second.hide()
    notifyHidden()
    host.pumpPostedEvents()
    Swag.require(g_TaskEvents == 2)
}

// A handler that waits keeps what closes meanwhile. The cycle that sent its event releases it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 120)
    g_Released = 0
    let window = Wnd.create!{PlainWindow}(ref host.root)
    window.destroy()
    for _ in 3
    {
        host.app.runModalFrame()
        Swag.require(g_Released == 0 and window.isPendingDestroy)
        Swag.require(not host.app.isInModalLoop())
    }

    host.app.runFrame()
    Swag.require(g_Released == 1)
}

// A window that is replaced while a command waits gives up the mouse at once, and its release still
// waits: the pointer goes to what took its place.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 120)
    g_Released = 0
    let window = Wnd.create!{PlainWindow}(ref host.root)
    let child  = Wnd.create!{PlainWindow}(window)
    host.app.setMouseCaptureRaw(child)

    window.destroy()
    Swag.require(not host.app.mouseCapture())
    host.app.runModalFrame()
    Swag.require(g_Released == 0 and not host.app.mouseCapture())

    host.app.runFrame()
    Swag.require(g_Released == 2)
}

// A closed surface gives up its picture at once, although its window waits for the outer cycle.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 120)
    let surface = expect host.app.createSurface(0, 0, 80, 60, .ToolWindow)
    surface.setView(Wnd.create!{PlainWindow}(surface.wnd))
    surface.show()
    host.app.runFrame()
    Swag.require(surface.rt.colorBuffer.isValid())

    surface.destroy()
    host.app.runModalFrame()
    Swag.require(not surface.rt.colorBuffer.isValid() and host.app.surfaces.contains(surface))
    Swag.require(not surface.captureFrame(0, 0, 8, 8).isValid())

    host.app.runFrame()
    Swag.require(not host.app.surfaces.contains(surface))
}
