#global namespace ToolTip

using Core

// One tool tip request, counting down toward the tip it will become.
//
// Public only because [[Gui.ToolTip.State]] holds one and a module API cannot export a type
// through a private field. Nothing outside builds or reads one.
#[Swag.Opaque]
struct Request
{
    #[Swag.View]
    late owner: *Wnd           // Window that requested the tooltip.
    surfacePos: Math.Point     // Anchor in surface coordinates.
    str:        String         // Text to display.
    isMarkup:   bool           // Whether `str` is an inline markup sentence rather than literal text.
    shortcut:   String         // Shortcut drawn after the text.
    hints:      Array!{HintLineItem}     // Keys taught under the text.
    delay:      f32            // Remaining delay in seconds.
    startDelay: f32            // Full delay restored after pointer movement.
}

// The live tool tip of one application.
//
// [[Gui.Application]] owns one, for the same reason it owns the focus and the drag: a tip is one
// pointer's state over one window tree. Held per process instead, two applications in a process
// would share a single tip, and one left open at the end of a test would reach the next test and
// destroy a window whose surface has already gone.
public struct State
{
    public sigLinkActivated: SigArray!{func||(*Wnd, string)}     // Emitted when the reader activates a link inside the visible tip.

    #[Swag.Owns]
    pending:       maybe *Request      // Request still counting down.
    #[Swag.View]
    current:       maybe *FrameWnd     // Tip on screen.
    #[Swag.View]
    currentOwner:  maybe *Wnd          // Window the visible tip annotates.
    pointerInside: bool                // Whether the pointer is over the visible tip.
}

impl State
{
    // Releases the request still waiting on its delay.
    //
    // The visible tip is a window of the application's own tree and is destroyed with it, so it is
    // deliberately not touched here: by the time an application drops, its surfaces are gone.
    mtd opDrop()
    {
        Memory.delete(.pending)
    }

    // Counts the pending request down, and turns it into a tip when its delay runs out.
    mtd update(dt: f32)
        where ends .pending.shortcut
        where ends .pending.str
    {
        let pending = .pending
        if not pending
        {
            return
        }

        pending.delay -= dt
        if pending.delay < 0
        {
            // Detach the request before `show` clears this state, and keep its text alive until the
            // tip has read it: `show` starts by hiding, which is what frees `pending`.
            .pending = null
            defer Memory.delete(pending)
            .present(pending.owner, pending.surfacePos, pending.str, pending.isMarkup, 0_s, pending.shortcut, pending.hints.toSlice())
        }
    }

    // Hides the visible tip and drops any request waiting on its delay.
    public mtd hide()
        where ends .pending
    {
        .current?.destroy()

        .current       = null
        .currentOwner  = null
        .pointerInside = false

        Memory.delete(.pending)
        .pending = null
    }

    // Hides the tip if `owner` is the window it belongs to.
    mtd hideOwnedBy(owner: *Wnd)
        where ends .pending
    {
        let pending = .pending
        if pending and pending.owner == owner
        {
            .hide()
        }
        else if owner == .currentOwner
        {
            .hide()
        }
    }

    // Lets go of `wnd` as it is destroyed: a request it made never becomes a tip, and the tip it
    // annotates or holds goes with it. A request outliving its owner would show its tip over a
    // freed window once its delay ran out.
    mtd forget(wnd: *Wnd)
        where ends .pending
    {
        if .current and (wnd == .current or wnd.isOwnerOf(.current))
        {
            .current       = null
            .currentOwner  = null
            .pointerInside = false
        }

        let owner = .currentOwner
        if owner and (wnd == owner or wnd.isOwnerOf(owner))
        {
            .hide()
        }

        let pending = .pending
        if pending and (wnd == pending.owner or wnd.isOwnerOf(pending.owner))
        {
            Memory.delete(pending)
            .pending = null
        }
    }

    // Reports whether `wnd` is the visible tip or part of it.
    public mtd contains(wnd: maybe *Wnd)->bool
    {
        let current = .current
        if not current or not wnd
        {
            return false
        }

        return current == wnd or current.isAncestorOf(wnd)
    }

    // Reports whether the visible tip carries a link, and so has something to be reached for.
    private mtd isInteractive()->bool
    {
        let current = .current
        if not current or current.view == null
        {
            return false
        }

        let label = assume cast (*Label, current.view)
        return label.name.hasUrl
    }

    // Follows the pointer off `from` and `onto` another window, deciding whether the tip survives.
    //
    // A tip carrying a link is the only one the pointer may enter: it stays while the pointer is
    // over it, so the link can be reached, and goes as soon as the pointer leaves it. Every other
    // tip belongs to the window it annotates and goes when that window is left — which is what
    // stops a tip from following the pointer across the interface.
    //
    // `from` is only ever compared, never read: the window the pointer left may already be on its
    // way out by the time this runs.
    mtd pointerMoved(from: maybe *Wnd, onto: maybe *Wnd)
        where ends .pending
    {
        if .contains(onto)
        {
            if .isInteractive()
            {
                .pointerInside = true
                return
            }
        }
        else if .pointerInside
        {
            .hide()
            return
        }

        if from
        {
            .hideOwnedBy(from)
        }
    }

    // Restarts the delay of the pending request from a new pointer position.
    mtd resetTimer(mousePos: Math.Point)
    {
        let pending = .pending
        if pending
        {
            pending.surfacePos = mousePos
            pending.delay      = pending.startDelay
        }
    }

    // Shows the literal text `str` near `surfacePos`, after `delay`, for `owner`.
    //
    // The tip is exactly as large as the text it holds. Past [[Gui.ThemeMetrics.toolTip_MaxWidth]]
    // it wraps rather than grow, past [[Gui.ThemeMetrics.toolTip_MaxHeight]] it ends its last line
    // with an ellipsis rather than grow, and it never scrolls — so a caller can hand it any length
    // knowing the reader is shown a box, not a viewport onto something longer. Keep a tip to what
    // fits: text the height cap truncates is text nobody reads.
    //
    // `shortcut` is drawn as key caps after the words, and `hints` one to a line under them.
    public mtd show(owner: *Wnd, surfacePos: Math.Point, str: maybe string, delay: Time.Duration = 500_ms, shortcut: string = "", hints: [..] const HintLineItem = [])
    {
        .present(owner, surfacePos, str, false, delay, shortcut, hints)
    }

    // Shows the inline markup sentence `markup` near `surfacePos`, after `delay`, for `owner`.
    //
    // The sentence follows [[Pixel.RichString.setMarkup]], so a tip is not limited to one flat
    // sentence: it can set bold, italic and underline, reach the three palette colors, and carry
    // links the reader can click. A tip holding a link stays while the pointer is over it and
    // reports the activation through [[Gui.ToolTip.State.sigLinkActivated]]; one holding none is
    // passive and goes as soon as the pointer reaches it. Size and wrapping are those of
    // [[Gui.ToolTip.State.show]].
    public mtd showMarkup(owner: *Wnd, surfacePos: Math.Point, markup: maybe string, delay: Time.Duration = 500_ms)
    {
        .present(owner, surfacePos, markup, true, delay)
    }

    mtd present(owner: *Wnd, surfacePos: Math.Point, str: maybe string, isMarkup: bool, delay: Time.Duration, shortcut: string = "", hints: [..] const HintLineItem = [])
    {
        if str == null or str.count == 0
        {
            return
        }

        if not .current and delay.seconds > 0
        {
            if not .pending
            {
                .pending = Memory.new!{Request}()
            }

            let pending = .pending
            pending.owner      = owner
            pending.surfacePos = surfacePos
            pending.str        = str
            pending.isMarkup   = isMarkup
            pending.shortcut   = shortcut
            pending.hints.clear()
            pending.hints.add(hints)
            pending.startDelay = cast(f32, delay.seconds)
            pending.delay      = cast(f32, delay.seconds)
            return
        }

        let copy:   String = str
        let keys:   String = shortcut
        var taught: Array!{HintLineItem}
        taught.add(hints)
        .hide()

        let top     = owner.surface!.wnd
        let metrics = top.themeMetrics()

        var pos = top.surfaceToLocal(surfacePos)
        pos.offset(metrics.toolTip_Offset)

        // The theme says how large a tip may grow; the window says how large one can be shown. A
        // tip wider or taller than what holds it would only be pushed back inside by
        // `fitPosInParent`, losing the edge it was placed against.
        let room = Math.Point{Math.min(metrics.toolTip_MaxWidth, top.position.width), Math.min(metrics.toolTip_MaxHeight, top.position.height)}

        // A tip is a passive annotation, so it is a frame and a label and nothing else: no editor,
        // no viewport, no scroll bar, and nothing the keyboard or the wheel can reach. The frame
        // opens at its cap and `fitToText` cuts it down before anything paints.
        let cur = Wnd.create!{FrameWnd}(top, Math.Rectangle{pos.x, pos.y, room.x, room.y})
        .current      = cur
        .currentOwner = owner
        cur.setFrameForm(.Square)
        cur.wndFlags.add(.TopMost)
        cur.style.addStyleSheetColors("frameWnd_Bk     $toolTip_Bk")
        cur.style.addStyleSheetColors("frameWnd_Border $toolTip_Border")
        cur.setAllPaddings(metrics.toolTip_Padding)

        let label = cur.createView!{Label}()
        label.updateFlags(.WordWrap | .Ellipsis)
        label.setTextAlignment(.Left, .Center)
        label.style.setFont(cur.theme().createDefaultFontFamily(metrics.toolTip_FontSize))

        // The tip repaints the label's palette rather than flattening it to one ink: markup keeps
        // its colors and a link still looks like one, each answered against the tip's inverted
        // ground. An explicit `textColor` would collapse all six into the same value.
        label.style.addStyleSheetColors("label_Text  $toolTip_Text")
        label.style.addStyleSheetColors("url_Text    $toolTip_Link")
        label.style.addStyleSheetColors("url_HotText $toolTip_HotLink")
        label.style.addStyleSheetColors("richColor1  $toolTip_Rich1")
        label.style.addStyleSheetColors("richColor2  $toolTip_Rich2")
        label.style.addStyleSheetColors("richColor3  $toolTip_Rich3")

        // Resolve the sheet now rather than at the first paint: the tip is measured, sized and
        // placed before anything paints, and a caller reading its colors in between would read the
        // colors of the surface underneath.
        label.computeStyle()
        if isMarkup
        {
            label.setMarkup(copy.toString())
        }
        else
        {
            label.setText(copy.toString())
        }

        // The label reports the link; the tip reports which annotation it came from, because the
        // owner is what a handler can act on and the label is gone a moment later.
        label.sigLinkActivated += func|state = me, owner|(_, link)
        {
            state.sigLinkActivated.call(owner, link)
        }

        // The keys stand after the first line of the words, and the hints under them all.
        let inset      = metrics.toolTip_Padding
        let keysWidth  = keyCapsWidth(top, keys)
        let keysRoom   = keysWidth > 0 ? keysWidth + metrics.hintLine_KeyGap * 1.5 : 0
        let hintsRoom  = cast(f32, taught.count) * metrics.hintLine_Height
        var hintsWidth = 0_f32
        for ref hint in taught
        {
            hintsWidth = Math.max(hintsWidth, hintWidth(top, hint))
        }

        var place = fitToText(label, pos, {room.x - keysRoom, room.y - hintsRoom}, inset)
        place.width = Math.max(place.width + keysRoom, Math.ceil(hintsWidth) + inset.x + inset.z + 1)
        if keysWidth > 0
        {
            place.height = Math.max(place.height, metrics.keycap_Height + inset.y + inset.w)
        }

        let wordsHeight = place.height
        place.height += hintsRoom
        cur.setPosition(place)
        if keysWidth > 0 or not taught.isEmpty()
        {
            label.margin.z = keysRoom
            label.margin.w = hintsRoom
            with let words = Wnd.create!{ToolTipKeys}(cur, {0, 0, place.width, place.height})
            {
                .dockStyle       = .Float
                .backgroundStyle = .Transparent
                .shortcut        = keys
                .hints           = #move taught
                .wordsHeight     = Math.min(wordsHeight, label.font().regular!.height * 1.6 + inset.y + inset.w)
                .keysWidth       = keysWidth
            }

            cur.applyLayout()
        }

        cur.fitPosInParent()
        cur.bringToFront()

        // It arrives with a short fade rather than a pop; it goes at once, since the pointer that
        // dismissed it is already elsewhere.
        discard top.app().animator.arrive(cur)
    }
}

// Shows a tip for `owner`, in the application `owner` belongs to.
//
// `str` is literal text. See [[Gui.ToolTip.State.show]] for how large a tip may become,
// and for what `shortcut` and `hints` draw.
public func show(owner: *Wnd, surfacePos: Math.Point, str: maybe string, delay: Time.Duration = 500_ms, shortcut: string = "", hints: [..] const HintLineItem = [])
{
    owner.app().toolTip.show(owner, surfacePos, str, delay, shortcut, hints)
}

// Shows a tip written in inline markup for `owner`, in the application `owner` belongs to.
//
// See [[Gui.ToolTip.State.showMarkup]] for what the sentence may contain.
public func showMarkup(owner: *Wnd, surfacePos: Math.Point, markup: maybe string, delay: Time.Duration = 500_ms)
{
    owner.app().toolTip.showMarkup(owner, surfacePos, markup, delay)
}

// Hides `owner`'s tip, if it is the one showing.
public func hide(owner: *Wnd)
    where ends any Application.toolTip
{
    owner.app().toolTip.hideOwnedBy(owner)
}

// The keys of a tip, drawn over the room its words leave.
private struct ToolTipKeys
{
    using wnd:   Wnd
    shortcut:    String
    hints:       Array!{HintLineItem}
    wordsHeight: f32     // Height of the band holding the first line of the words.
    keysWidth:   f32
}

impl IWnd for ToolTipKeys
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let metrics = .themeMetrics()
        let inset   = metrics.toolTip_Padding
        let body    = .clientRect()
        let ink     = .themeColors().toolTip_Text
        if .keysWidth > 0
        {
            paintKeyCaps(me, painter, body.right() - inset.z - .keysWidth, .wordsHeight * 0.5, .shortcut, ink)
        }

        var top = body.bottom() - inset.w - cast(f32, .hints.count) * metrics.hintLine_Height
        for index in .hints.count
        {
            HintLabel.paint(me, painter, {inset.x, top, body.width - inset.x - inset.z, metrics.hintLine_Height}, .hints.toSlice()[index until index + 1], ink)
            top += metrics.hintLine_Height
        }
    }
}

// Returns the rectangle at `pos` that shows `label` whole, or as much of it as `room` allows.
//
// The text is measured against the width left inside `room`, so a long tip wraps instead of
// running off the screen. Past its height the label is given the line budget that height affords
// and ends its last line with an ellipsis, which is what replaces the scroll bar a tip must
// never show.
private func fitToText(label: *Label, pos, room: Math.Point, inset: Math.Vector4)->Math.Rectangle
{
    let roomX = Math.max(room.x - inset.x - inset.z, 1)
    let roomY = Math.max(room.y - inset.y - inset.w, 1)

    // Both axes are handed to the text: `Wnd.measure` asks a window for its content only on an
    // axis carrying no authored size, and creating the label authored both.
    label.preferredSize = {}

    var need = label.measure(Math.Point{roomX, 0}).preferred
    if need.y > roomY
    {
        let lineHeight = Math.max(label.font().regular!.height, 1)
        label.setMaxLines(cast(u32, Math.max(Math.floor(roomY / lineHeight), 1)))
        need = label.measure(Math.Point{roomX, 0}).preferred
    }

    // Both axes round up. `Wnd.resize` rounds the size it is committed, and a dropped fraction is
    // a line the box no longer holds — which is exactly how the previous tip earned a scroll bar.
    // Text advances end on the last device-pixel boundary while clipping rectangles are half-open.
    // Keep one physical pixel after the run so the final antialiased edge never becomes the clip
    // edge, which is especially visible on short accented labels at fractional display scales.
    let rasterGuard = 1.0 / Math.max(label.deviceScale(), 1.0)

    var result: #returntype
    result.x      = pos.x
    result.y      = pos.y
    result.width  = Math.ceil(Math.min(need.x + rasterGuard, roomX) + inset.x + inset.z)
    result.height = Math.ceil(Math.min(need.y, roomY) + inset.y + inset.w)
    return result
}
