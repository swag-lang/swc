#global private

using Swag, Core

// Forwards to the default allocator and counts the blocks that were not given back.
struct LiveAllocator
{
    inner: Swag.IAllocator
    live:  s64
}

impl Swag.IAllocator for LiveAllocator
{
    mtd impl alloc(request: *Swag.AllocatorRequest)
    {
        .live += 1
        .inner.alloc(request)
    }

    mtd impl realloc(request: *Swag.AllocatorRequest)
    {
        if not request.address
        {
            .live += 1
        }

        .inner.realloc(request)
    }

    mtd impl free(request: *Swag.AllocatorRequest)
    {
        if request.address
        {
            .live -= 1
        }

        .inner.free(request)
    }
}

func retiredCount(app: *Application)->u32
{
    var result: u32
    var scan = app.themeQueue().retired
    while scan
    {
        result += 1
        scan   = scan.next
    }

    return result
}

// A theme that a window replaces stays readable until the frame ends, and is then released.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 120)
    let styled = Wnd.create!{Wnd}(ref host.surfaceWnd)
    styled.style.setStyleSheetColors("btn_Text $white")
    styled.computeStyle()
    host.pump()
    Swag.require(retiredCount(ref host.app) == 0)

    let before = styled.theme()
    let width  = before.metrics.comboBox_Width
    styled.style.setStyleSheetMetrics("comboBox_Width 7")
    styled.computeStyle()
    Swag.require(styled.theme() != before)
    Swag.require(before.metrics.comboBox_Width == width)
    Swag.require(styled.theme().metrics.comboBox_Width == 7)
    Swag.require(retiredCount(ref host.app) == 1)

    host.pump()
    Swag.require(retiredCount(ref host.app) == 0)

    // The theme of a destroyed window goes with the window.
    let refCount = host.app.themeQueue().refCount
    styled.destroy()
    host.pump()
    Swag.require(retiredCount(ref host.app) == 0)
    Swag.require(host.app.themeQueue().refCount == refCount - 1)
}

// A modal loop runs inside an event, which can still read the themes that were replaced.
#test
{
    var app:   Application
    var style: ThemeStyle
    style.own(Memory.new!{Theme}(), ref app)
    let first = style.refr!.theme
    style.own(Memory.new!{Theme}(), ref app)
    app.inModalLoop = 1
    app.deletePointers()
    Swag.require(retiredCount(ref app) == 1)
    Swag.require(app.themeQueue().retired!.theme == first)
    app.inModalLoop = 0
    app.deletePointers()
    Swag.require(retiredCount(ref app) == 0)
    style.release()
    Swag.require(app.themeQueue().refCount == 1)
}

// A style can take a theme again as long as the theme waits for its release.
#test
{
    var app:   Application
    var style: ThemeStyle
    let first  = Memory.new!{Theme}()
    let second = Memory.new!{Theme}()
    first.metrics.comboBox_Width = 11
    style.own(first, ref app)
    style.own(second, ref app)
    style.own(first, ref app)
    Swag.require(style.refr!.theme == first)
    Swag.require(style.refr.count == 1)
    Swag.require(app.themeQueue().refCount == 2)
    app.deletePointers()
    Swag.require(app.themeQueue().refCount == 1)
    Swag.require(style.refr.theme.metrics.comboBox_Width == 11)

    // The same theme can also be given to the style that holds it.
    style.own(first, ref app)
    app.deletePointers()
    Swag.require(style.refr.theme.metrics.comboBox_Width == 11)
}

// Every theme is released: without an application, with one, and when a style outlives it.
#test
{
    func withoutApplication()
    {
        var style, copy: ThemeStyle
        style.own(Memory.new!{Theme}())
        let first = style.refr!.theme
        first.metrics.comboBox_Width = 5
        copy.share(ref style)
        style.own(Memory.new!{Theme}())
        copy.create(ref style)

        // No event ends here: the theme waits for the style that held it last.
        Swag.require(first.metrics.comboBox_Width == 5)
        copy.own(first)
        Swag.require(copy.refr!.theme == first)
    }

    func withApplication()
    {
        var app:         Application
        var style, copy: ThemeStyle
        app.style.own(Memory.new!{Theme}(), ref app)
        style.share(ref app.style)
        copy.create(ref style)
        style.create(ref copy)
    }

    func outlived()
    {
        var style, other: ThemeStyle
        scope
        {
            var app: Application
            app.style.own(Memory.new!{Theme}(), ref app)
            app.style.refr!.theme.metrics.comboBox_Width = 9
            style.share(ref app.style)
            other.create(ref style)
        }

        Swag.require(style.refr!.theme.metrics.comboBox_Width == 9)
        style.create(ref other)
        other.share(ref style)
        Swag.require(other.refr!.theme.metrics.comboBox_Width == 9)
    }

    // The style of one application can hold the theme of another one, and either can end first.
    func twoApplications()
    {
        var second: Application
        scope
        {
            var first: Application
            first.style.own(Memory.new!{Theme}(), ref first)
            first.style.refr!.theme.metrics.comboBox_Width = 3
            second.style.share(ref first.style)
            Swag.require(second.style.refr!.queue == first.themeQueue())
            second.style.own(Memory.new!{Theme}(), ref second)
            second.deletePointers()
            Swag.require(first.style.refr!.theme.metrics.comboBox_Width == 3)
            second.style.share(ref first.style)
        }

        Swag.require(second.style.refr!.theme.metrics.comboBox_Width == 3)
    }

    let runs: [4] func() = [ref withoutApplication, ref withApplication, ref outlived, ref twoApplications]
    for run in runs
    {
        // The first run also fills what the process keeps.
        run()
        var allocator = LiveAllocator{unwrap Swag.getContext().allocator, 0}
        Memory.withAllocator(ref allocator)
        {
            run()
        }

        Swag.require(allocator.live == 0, Format.toString("% blocks stay", allocator.live))
    }
}
