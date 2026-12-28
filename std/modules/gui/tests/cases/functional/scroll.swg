#global private

using Swag, Core

// A responsive view republishes its extent when a bar reserves a gutter.
struct ResponsiveScrollView
{
    using wnd:  Wnd
    resizing:   u32
    visits:     u32
    horizontal: bool
    threshold:  f32
}

impl IWnd for ResponsiveScrollView
{
    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        let scroll = assume cast(*ScrollWnd, unwrap .parent)
        if scroll.view == null
        {
            return
        }

        .resizing += 1
        defer .resizing -= 1
        .visits += 1
        Swag.require(.resizing == 1 and .visits < 8)
        if .threshold > 0
        {
            scroll.setScrollSize(0, .position.width < .threshold ? 300 : 100)
        }
        else if .horizontal
        {
            scroll.setScrollSize(.position.height, 0)
        }
        else
        {
            scroll.setScrollSize(0, .position.width)
        }
    }
}

// A grid that fits at full width must shed an old bar before measuring its columns.
#test
{
    var host: Testing.HeadlessHost
    host.setup(300, 300)
    let scroll = Wnd.create!{ScrollWnd}(ref host.root, "", {0, 0, 200, 200})
    scroll.updateFlags(.DisableHorizontal)
    let view = scroll.createView!{ResponsiveScrollView}()
    view.threshold = 190
    scroll.setScrollSize(0, 300)
    Swag.require(scroll.showBarV and view.position.width < 190)

    view.visits = 0
    scroll.resize(220, 200)
    Swag.require(not scroll.showBarV and view.position.width == 220 and scroll.scrollSize.y == 100)
}

// A vertical bar reserves width and gives it back when the view fits again.
#test
{
    var host: Testing.HeadlessHost
    host.setup(300, 300)
    let scroll = Wnd.create!{ScrollWnd}(ref host.root, "", {0, 0, 200, 196})
    scroll.updateFlags(.DisableHorizontal)
    let view = scroll.createView!{ResponsiveScrollView}()
    scroll.setScrollSize(0, 200)
    Swag.require(view.position.width == 200 - host.theme.metrics.scrollBar_HitSize - host.theme.metrics.scrollBar_EdgeInset)
    Swag.require(scroll.scrollSize.y == view.position.width and scroll.showBarV)
    scroll.setScrollPos(0, 100)
    Swag.require(scroll.scrollPosition() == Math.Point{0, 0} and scroll.showBarV)

    view.visits = 0
    scroll.resize(200, 220)
    Swag.require(view.position.width == 200 and not scroll.showBarV)
    Swag.require(scroll.scrollSize.y == 200)
}

// A responsive view measures its original width even while its old bar is using
// borrowed padding. A wider parent can therefore remove that bar again.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 300)
    let parent = Wnd.create!{Wnd}(ref host.root, "", {0, 0, 240, 240})
    parent.padding = {24, 24, 24, 24}
    let scroll = Wnd.create!{ScrollWnd}(parent)
    scroll.dockStyle = .Center
    scroll.updateFlags(.DisableHorizontal)
    let view = scroll.createView!{ResponsiveScrollView}()
    view.threshold = 200
    parent.applyLayout()
    scroll.setScrollSize(0, 300)
    Swag.require(scroll.showBarV and view.position.width == 192)

    parent.resize(260, 240)
    parent.applyLayout()
    Swag.require(not scroll.showBarV and scroll.scrollSize.y == 100)
    Swag.require(scroll.position.x == 24 and scroll.position.width == 212 and view.position.width == 212)
}

// A horizontal bar reserves height and gives it back when the view fits again.
#test
{
    var host: Testing.HeadlessHost
    host.setup(300, 300)
    let scroll = Wnd.create!{ScrollWnd}(ref host.root, "", {0, 0, 196, 200})
    let view   = scroll.createView!{ResponsiveScrollView}()
    view.horizontal = true
    scroll.setScrollSize(200, 0)
    Swag.require(view.position.height == 200 - host.theme.metrics.scrollBar_HitSize - host.theme.metrics.scrollBar_EdgeInset)
    Swag.require(scroll.scrollSize.x == view.position.height and scroll.showBarH)
    scroll.setScrollPos(100, 0)
    Swag.require(scroll.scrollPosition() == Math.Point{0, 0} and scroll.showBarH)

    view.visits = 0
    scroll.resize(220, 200)
    Swag.require(view.position.height == 200 and not scroll.showBarH)
    Swag.require(scroll.scrollSize.x == 200)
}

// Each gutter belongs outside the view, and a second axis can need its own gutter.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 260)
    let scroll = Wnd.create!{ScrollWnd}(ref host.root, "", {0, 0, 200, 200})
    let view   = scroll.createView!{Wnd}()
    let room   = view.position

    scroll.setScrollSize(100, 300)
    Swag.require(scroll.showBarV and not scroll.showBarH and view.position.width < room.width)
    scroll.setScrollSize(300, 100)
    Swag.require(scroll.showBarH and not scroll.showBarV and view.position.height < room.height)
    scroll.setScrollSize(300, 300)
    Swag.require(scroll.showBarV and
                 scroll.showBarH and
                 view.position.width < room.width and
                 view.position.height < room.height)
    scroll.setScrollSize(100, 100)
    Swag.require(not scroll.showBarV and not scroll.showBarH and view.position == room)
}

// A padded parent lends a full gutter to the scrolling child. Its leading edges and
// the viewport dimensions remain unchanged when either bar appears or disappears.
#test
{
    var host: Testing.HeadlessHost
    host.setup(300, 300)
    let parent = Wnd.create!{Wnd}(ref host.root, "", {0, 0, 240, 240})
    parent.padding = {24, 24, 24, 24}
    let scroll = Wnd.create!{ScrollWnd}(parent)
    scroll.dockStyle = .Center
    let view = scroll.createView!{Wnd}()
    parent.applyLayout()
    let original = scroll.position
    let room     = view.position
    Swag.require(original.x == 24 and original.y == 24)

    scroll.setScrollSize(0, 1000)
    Swag.require(scroll.position.x == original.x and scroll.position.y == original.y)
    Swag.require(scroll.position.width == original.width + 24 and scroll.position.height == original.height)
    Swag.require(view.position == room)

    scroll.setScrollSize(1000, 1000)
    Swag.require(scroll.position.x == original.x and scroll.position.y == original.y)
    Swag.require(scroll.position.width == original.width + 24 and scroll.position.height == original.height + 24)
    Swag.require(view.position == room)

    scroll.setScrollSize(0, 0)
    Swag.require(scroll.position == original and view.position == room)
}

// The gutter takes the bar gesture without covering the child or the resize edge.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 260)
    host.setReducedMotion(false)
    let scroll = Wnd.create!{ScrollWnd}(ref host.root, "", {0, 0, 200, 200})
    let view   = scroll.createView!{Wnd}()
    scroll.setScrollSize(200, 1000)
    let edge = Math.Point{180, 100}
    Swag.require(host.mouseTargetAt(edge) == scroll)
    host.moveMouse(edge)
    host.advanceAnimations(host.theme.metrics.motion_QuickSeconds * 0.5)
    Swag.require(scroll.barExpansionV > 0 and scroll.barExpansionV < 1)
    host.finishAnimations()
    Swag.require(scroll.isHotBarV and scroll.barExpansionV == 1)
    host.mouseDown(edge)
    Swag.require(host.app.mouseCaptureWnd == scroll and scroll.scrollPosition().y > 0)
    host.mouseUp(edge)
    Swag.require(host.app.mouseCaptureWnd == null)
    host.fireTimers()
    host.finishAnimations()
    Swag.require(scroll.barExpansionV == 1)

    let resizeEdge = Math.Point{197, 100}
    host.moveMouse(resizeEdge)
    Swag.require(not scroll.isHotBarV)
    host.mouseDown(resizeEdge)
    Swag.require(host.app.mouseCaptureWnd == null)
    host.mouseUp(resizeEdge)

    scroll.setScrollSize(1000, 1000)
    let bottom = Math.Point{100, 180}
    Swag.require(host.mouseTargetAt(bottom) == scroll)
    host.moveMouse(bottom)
    Swag.require(scroll.isHotBarH)
    host.mouseDown(bottom)
    Swag.require(host.app.mouseCaptureWnd == scroll and scroll.scrollPosition().x > 0)
    host.mouseUp(bottom)
    Swag.require(view.position.width < 200 and view.position.height < 200)

    scroll.setScrollSize(100, 100)
    host.moveMouse(edge)
    Swag.require(not scroll.isHotBarV and not scroll.isHotBarH)
}

// An explicit hint exposes existing scrollbars without moving content or changing its viewport.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 260)
    let scroll = Wnd.create!{ScrollWnd}(ref host.root, "", {0, 0, 200, 200})
    scroll.createView!{Wnd}()
    scroll.setScrollSize(100, 1000)
    let viewport = scroll.view.position
    let position = scroll.scrollPosition()
    scroll.revealScrollBars()
    Swag.require(scroll.barPresence == 1)
    Swag.require(scroll.view.position == viewport and scroll.scrollPosition() == position)
    host.fireTimers()
    host.finishAnimations()
    Swag.require(scroll.barPresence == host.theme.metrics.scrollBar_RestPresence)
}

// Only the gutter under the pointer gains contrast. A stationary pointer keeps its state.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 260)
    host.setReducedMotion(false)
    let scroll = Wnd.create!{ScrollWnd}(ref host.root, "", {0, 0, 200, 200})
    let view   = scroll.createView!{Wnd}()
    scroll.setScrollSize(1000, 1000)

    let content    = view.localToSurface(view.clientRect().center())
    let thumb      = scroll.localToSurface(scroll.verticalThumbRect().center())
    let horizontal = scroll.localToSurface(scroll.horizontalThumbRect().center())
    for point, index in [content, thumb, horizontal, content]
    {
        host.moveMouse(point)
        host.finishAnimations()
        for _ in 3
        {
            host.moveMouse(point)
        }

        Swag.require(scroll.restTimer == null and host.app.animator.activeCount() == 0)
        Swag.require(scroll.barPresence == 0)
        Swag.require(scroll.barExpansionV == (index == 1 ? 1 : 0))
        Swag.require(scroll.barExpansionH == (index == 2 ? 1 : 0))
    }
}

// Exercise dispatch with motion enabled, including a reversal before the first frame.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 260)
    host.setReducedMotion(false)
    let scroll = Wnd.create!{ScrollWnd}(ref host.root, "", {0, 0, 200, 200})
    scroll.createView!{Wnd}()
    scroll.setScrollSize(2000, 2000)
    scroll.setScrollPos(200, 200)
    host.mouseWheel({80, 80}, -1)
    host.mouseWheel({80, 80}, -1)
    Swag.require(scroll.scrollPosition().y == 200)
    Swag.require(scroll.scrollTarget().y == 200 + 2 * scroll.verticalScrollStep)
    host.mouseWheel({80, 80}, 1)
    host.mouseWheel({80, 80}, -1, .Shift)
    Swag.require(scroll.scrollTarget() == Math.Point{200 + scroll.horizontalScrollStep, 200 - scroll.verticalScrollStep})
    host.advanceAnimations(0.04)
    Swag.require(scroll.scrollPosition().y < 200 and scroll.scrollPosition().x > 200)
    scroll.setScrollPos(10, 20)
    host.finishAnimations()
    Swag.require(scroll.scrollPosition() == Math.Point{10, 20})
    host.setReducedMotion(true)
    host.mouseWheel({80, 80}, -1)
    Swag.require(scroll.scrollPosition().y == 20 + scroll.verticalScrollStep)
}

// Sampling frequency cannot change the destination, and taking hold of the
// thumb must stop the glide even before the first drag event.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 260)
    defer host.shutdown()
    host.setReducedMotion(false)
    let scroll = Wnd.create!{ScrollWnd}(ref host.root, "", {0, 0, 200, 200})
    scroll.createView!{Wnd}()
    scroll.setScrollSize(200, 5000)
    for hz in [60, 120, 144]
    {
        scroll.setScrollPos(0, 0)
        host.mouseWheel({80, 80}, -3)
        var last = 0_f32
        for _ in hz
        {
            host.advanceAnimations(1.0_f32 / cast(f32, hz))
            let y = scroll.scrollPosition().y
            Swag.require(y >= last and y <= 3 * scroll.verticalScrollStep)
            last = y
        }

        Swag.require(last == 3 * scroll.verticalScrollStep and not host.app.animator.isActive(scroll.scrollAnimation))
    }

    host.mouseWheel({80, 80}, -5)
    host.advanceAnimations(0.04)
    let thumb = scroll.localToSurface(scroll.verticalThumbRect().center())
    host.mouseDown(thumb)
    let held = scroll.scrollPosition()
    host.finishAnimations()
    Swag.require(scroll.mouseCapture() == scroll and scroll.scrollPosition() == held)
    host.mouseUp(thumb)
    scroll.wheelStep(-0.5, false)
    Swag.require(scroll.scrollPosition().y == held.y + scroll.verticalScrollStep * 0.5)
    Swag.require(not host.app.animator.isActive(scroll.scrollAnimation))
}

// Repeated wheel destinations preserve speed instead of kicking a fresh ease-out each time.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 260)
    host.setReducedMotion(false)
    let scroll = Wnd.create!{ScrollWnd}(ref host.root, "", {0, 0, 200, 200})
    scroll.createView!{Wnd}()
    scroll.setScrollSize(100000, 100000)
    scroll.smoothScrollTo({10000, 10000})
    host.advanceAnimations(0.079)
    let before = scroll.scrollPosition()
    host.advanceAnimations(0.001)
    let current      = scroll.scrollPosition()
    let previousStep = current - before
    scroll.smoothScrollTo({20000, 20000})
    Swag.require(scroll.scrollPosition() == current)
    host.advanceAnimations(0.001)
    let nextStep = scroll.scrollPosition() - current
    Swag.require(Math.abs(nextStep.x - previousStep.x) <= 2)
    Swag.require(Math.abs(nextStep.y - previousStep.y) <= 2)
    let beforeGrowth = scroll.scrollPosition()
    scroll.setScrollSize(120000, 120000)
    Swag.require(scroll.scrollTarget() == Math.Point{20000, 20000})
    host.advanceAnimations(0.001)
    let growthStep = scroll.scrollPosition() - beforeGrowth
    Swag.require(Math.abs(growthStep.x - nextStep.x) <= 2)
    Swag.require(Math.abs(growthStep.y - nextStep.y) <= 2)
    host.finishAnimations()
    Swag.require(scroll.scrollPosition() == Math.Point{20000, 20000})

    // Reversal must not carry forward momentum past the point where the request changed.
    scroll.smoothScrollTo({30000, 30000})
    host.advanceAnimations(0.04)
    let reversal = scroll.scrollPosition()
    scroll.smoothScrollTo({0, 0})
    host.advanceAnimations(0.01)
    Swag.require(scroll.scrollPosition().x < reversal.x and scroll.scrollPosition().y < reversal.y)
    host.finishAnimations()
    Swag.require(scroll.scrollPosition() == Math.Point{0, 0})

    scroll.smoothScrollTo({10000, 10000})
    host.advanceAnimations(0.04)
    scroll.setScrollPos({123, 456})
    host.finishAnimations()
    Swag.require(scroll.scrollPosition() == Math.Point{123, 456})
    host.setReducedMotion(true)
    scroll.smoothScrollTo({789, 987})
    Swag.require(scroll.scrollPosition() == Math.Point{789, 987})
}

var ScrollHeadlessPosCount:  u32
var ScrollHeadlessSizeCount: u32

// Counts one scroll-position notification.
func scrollHeadlessPos(_: *ScrollWnd, _, _: Math.Point)
{
    ScrollHeadlessPosCount += 1
}

// Counts one scroll-size notification.
func scrollHeadlessSize(_: *ScrollWnd, _, _: Math.Point)
{
    ScrollHeadlessSizeCount += 1
}

// Scroll position is clamped to [0 .. scrollSize - visibleSize].
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 260)
    ScrollHeadlessPosCount  = 0
    ScrollHeadlessSizeCount = 0

    let scroll = Wnd.create!{ScrollWnd}(ref host.root, "", {0, 0, 200, 200})
    scroll.createView!{Wnd}()
    scroll.sigScrollPositionChanged += ref scrollHeadlessPos
    scroll.sigScrollSizeChanged     += ref scrollHeadlessSize

    scroll.setScrollSize(1000, 1000)
    Swag.require(ScrollHeadlessSizeCount == 1)
    Swag.require(scroll.scrollPosition() == Math.Point{0, 0})

    let vc = scroll.view.clientRect()

    // Negative clamps to zero (no change → no signal).
    scroll.setScrollPos(-100, -100)
    Swag.require(scroll.scrollPosition() == Math.Point{0, 0})

    // Beyond the end clamps to scrollSize - visible size.
    scroll.setScrollPos(99999, 99999)
    let sp = scroll.scrollPosition()
    Swag.require(sp.x == 1000 - vc.width)
    Swag.require(sp.y == 1000 - vc.height)
    Swag.require(ScrollHeadlessPosCount >= 1)
}

// Content smaller than the view cannot be scrolled.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 260)
    let scroll = Wnd.create!{ScrollWnd}(ref host.root, "", {0, 0, 200, 200})
    scroll.createView!{Wnd}()
    scroll.setScrollSize(50, 50)

    scroll.setScrollPos(100, 100)
    Swag.require(scroll.scrollPosition() == Math.Point{0, 0})
}

// Disabling horizontal scrolling still allows the vertical axis to move.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 260)
    let scroll = Wnd.create!{ScrollWnd}(ref host.root, "", {0, 0, 200, 200})
    scroll.updateFlags(.DisableHorizontal)
    scroll.createView!{Wnd}()
    scroll.setScrollSize(1000, 1000)
    Swag.require(not scroll.showBarH and scroll.showBarV)

    scroll.setScrollPos(1000, 1000)
    Swag.require(scroll.scrollPosition().x == 0)
    Swag.require(scroll.scrollPosition().y > 0)
}

// Disabling horizontal scrolling also clears an existing horizontal offset.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 260)
    let scroll = Wnd.create!{ScrollWnd}(ref host.root, "", {0, 0, 200, 200})
    scroll.createView!{Wnd}()
    scroll.setScrollSize(1000, 1000)
    scroll.setScrollPos(1000, 1000)
    Swag.require(scroll.scrollPosition().x > 0 and scroll.scrollPosition().y > 0)

    scroll.updateFlags(.DisableHorizontal)
    Swag.require(scroll.scrollPosition().x == 0)
    Swag.require(scroll.scrollPosition().y > 0)
}

// Focus reveals a nested control through both viewports, and can return to the first control.
#test
{
    var host: Testing.HeadlessHost
    host.setup(360, 260)
    let outer = Wnd.create!{ScrollWnd}(ref host.root, "", {0, 0, 300, 200})
    outer.createView!{Wnd}()
    outer.setScrollSize(900, 900)
    let first = PushButton.create(outer.view, "First", {0, 0, 80, 26})
    let inner = Wnd.create!{ScrollWnd}(outer.view, "", {500, 500, 200, 140})
    inner.createView!{Wnd}()
    inner.setScrollSize(800, 800)
    let last = PushButton.create(inner.view, "Last", {600, 600, 80, 26})
    host.pump()

    first.setFocus()
    Swag.require(outer.scrollPosition() == Math.Point{0, 0})
    last.setFocus()
    Swag.require(host.app.keyboardFocusWnd == last)
    Swag.require(inner.scrollPosition().x > 0 and inner.scrollPosition().y > 0)
    Swag.require(outer.scrollPosition().x > 0 and outer.scrollPosition().y > 0)
    Swag.require(inner.view.surfaceRect().contains(last.surfaceRect()))
    Swag.require(outer.view.surfaceRect().contains(last.surfaceRect()))

    let position = outer.scrollPosition()
    last.setFocus()
    Swag.require(outer.scrollPosition() == position)
    first.setFocus()
    Swag.require(outer.scrollPosition() == Math.Point{0, 0})
    Swag.require(outer.view.surfaceRect().contains(first.surfaceRect()))
}

// A viewport type built by composition over a `ScrollWnd`.
struct ScrollHeadlessViewport
{
    using scrollWnd: ScrollWnd
}

// A viewport type built by composition is still a scrolling viewport: focus reveals through it
// exactly as it does through a `ScrollWnd` created by its own type. The reveal walk names the
// ancestor by its runtime type, so an exact comparison would silently skip every derived
// viewport, which is what the standard applications and gui10 are made of.
#test
{
    var host: Testing.HeadlessHost
    host.setup(360, 260)
    let outer = Wnd.create!{ScrollHeadlessViewport}(ref host.root, "", {0, 0, 300, 200})
    outer.createView!{Wnd}()
    outer.setScrollSize(900, 900)
    let last = PushButton.create(outer.view, "Last", {600, 600, 80, 26})
    host.pump()

    last.setFocus()
    Swag.require(host.app.keyboardFocusWnd == last)
    Swag.require(outer.scrollPosition().x > 0 and outer.scrollPosition().y > 0)
    Swag.require(outer.view.surfaceRect().contains(last.surfaceRect()))
}

// Scrolling the content moves the thumbs without highlighting either gutter.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 260)
    host.setReducedMotion(false)
    let scroll = Wnd.create!{ScrollWnd}(ref host.root, "", {0, 0, 200, 200})
    scroll.createView!{Wnd}()
    scroll.setScrollSize(1000, 1000)
    host.finishAnimations()
    Swag.require(scroll.barPresence == 0)

    host.mouseWheel({80, 80}, -1)
    host.advanceAnimations(0.04)
    Swag.require(scroll.scrollPosition().y > 0 and scroll.scrollPosition().y < scroll.scrollTarget().y)
    scroll.setScrollPos({100, 100})
    host.finishAnimations()
    Swag.require(scroll.scrollPosition() == Math.Point{100, 100})
    Swag.require(scroll.barPresence == 0 and scroll.barExpansionV == 0 and scroll.barExpansionH == 0)
}
