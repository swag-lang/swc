#global public

using Core, Pixel, Swag

// Intercepts an event before a window processes it, and returns `true` to consume it.
alias HookEvent = func||(*Wnd, IEvent)->bool

// Selects automatic placement within the parent's padded client rectangle.
enum DockStyle
{
    None       // Leaves the explicit position unchanged.
    Top        // Takes the remaining top strip and keeps its height.
    Left       // Takes the remaining left strip and keeps its width.
    Right      // Takes the remaining right strip and keeps its width.
    Bottom     // Takes the remaining bottom strip and keeps its height.
    Center     // Fills the remaining rectangle.
    CenterKeepSizeVert     // Fills remaining width while preserving and centering its height.

    // Stays out of the docking flow and places itself over the parent.
    //
    // The window takes no room from its siblings; its [[Gui.IWnd.onLayout]] runs each time the
    // parent arranges its children, after every docked sibling, so it can follow the parent's
    // client rectangle. The floating components of the charter — the dock, the information
    // sheet, the inspector, the hint line, the lens — are placed this way.
    Float
}

// Selects which edges or dimensions follow a parent's size delta.
#[Swag.EnumFlags]
enum AnchorStyle
{
    None       // Keeps the explicit rectangle unchanged.
    Right      // Preserves the distance from the parent's right edge.
    Bottom     // Preserves the distance from the parent's bottom edge.
    Width      // Adds the parent's horizontal size delta to the width.
    Height     // Adds the parent's vertical size delta to the height.
}

// Selects a semantic theme background for a window.
enum BackgroundStyle
{
    Transparent          // Leaves the background transparent.
    Window               // Uses the standard top-level window background.
    Surface              // Uses the ground of a floating sheet or other floating control surface.
    Dialog               // Uses the dialog content background.
    View                 // Uses the document or content-view background.
    Panel                // Uses the raised window ground with the theme's standalone-panel geometry.
    Application          // Uses the application ground behind its content and chrome.
    InformationBar       // Uses a band reporting identity, context, or status.
    InformationPanel     // Uses the information ground with standalone-panel geometry.
    CommandBar           // Uses the application-wide command-bar ground.
    ToolBar              // Uses the contextual tool-bar ground.
}

// Selects how a window takes part in keyboard focus.
//
// One policy answers both questions a window has about the focus: whether a pointer press gives
// it the focus, and what the keyboard traversal of [[Gui.FocusOrder]] does when it reaches it.
//
// A composite stands in the traversal once, as one control, however many windows it is built
// from: it declares `Tab` on itself, points [[Gui.Wnd.focusDelegate]] at the window that reads
// the keys, and declares `Inner` on that window so nothing it builds below shows up as a second
// stop beside it.
enum FocusPolicy
{
    None      // Never takes focus; pointer and programmatic requests are ignored, and traversal walks through its children.
    Click     // Takes the focus when pressed, without being a stop; the traversal walks through.
    Tab       // Takes the focus when pressed, and is one stop of the traversal.
    Inner     // Takes the focus when pressed, and hides itself and its children from the traversal.
}

internal enum FocusReason
{
    Programmatic
    Pointer
    Navigation
    Restore
}

private enum FocusTransfer
{
    Accepted
    RejectedTarget
    Cancelled
}

// Selects how a layout container may size a window along one axis.
enum SizePolicy
{
    Fixed       // Forces minimum and maximum to the preferred size.
    Content     // Keeps the preferred size unless explicit bounds clamp it.
    Expand      // May shrink toward minimum or receive weighted surplus space.
}

// Selects placement within the cross-axis space assigned by a container.
enum LayoutAlign
{
    Start       // Aligns to the leading edge.
    Center      // Centers without changing the measured size.
    End         // Aligns to the trailing edge.
    Stretch     // Stretches to the available cross-axis size within bounds.
}

// Describes the minimum, preferred, and maximum size produced by measurement.
struct SizeHint
{
    public
    {
        min:       Math.Point     // Smallest valid width and height.
        preferred: Math.Point     // Natural width and height before surplus distribution.
        max:       Math.Point = {Swag.F32.Max, Swag.F32.Max}     // Largest valid width and height.
    }
}

// Configures container-driven sizing and alignment for one child window.
struct LayoutSpec
{
    public
    {
        policyX: SizePolicy  = SizePolicy.Content      // Horizontal size policy.
        policyY: SizePolicy  = SizePolicy.Content      // Vertical size policy.
        weightX: f32         = 1                       // Relative horizontal share of surplus space.
        weightY: f32         = 1                       // Relative vertical share of surplus space.
        alignX:  LayoutAlign = LayoutAlign.Stretch     // Horizontal alignment inside assigned space.
        alignY:  LayoutAlign = LayoutAlign.Stretch     // Vertical alignment inside assigned space.
        margin:  Math.Vector4                          // Additional left, top, right, and bottom layout margins.
    }
}

// Records the most recent measure and arrange decisions for diagnostics.
struct LayoutDebugInfo
{
    public
    {
        measuredMin:       Math.Point         // Minimum size reported by measurement.
        measuredPreferred: Math.Point         // Preferred size reported by measurement.
        measuredMax:       Math.Point         // Maximum size reported by measurement.
        contentSize:       Math.Point         // Size the window's own content reported, or zero when it reported none.
        arrangedRect:      Math.Rectangle     // Rectangle requested by the container after clamping.
        clippedX:          bool               // Whether assigned width was below the measured minimum.
        clippedY:          bool               // Whether assigned height was below the measured minimum.
        clampedByMinX:     bool               // Whether minimum width enlarged the requested rectangle.
        clampedByMinY:     bool               // Whether minimum height enlarged the requested rectangle.
        clampedByMaxX:     bool               // Whether maximum width reduced the requested rectangle.
        clampedByMaxY:     bool               // Whether maximum height reduced the requested rectangle.
    }
}

// Routes a key combination to a command identifier and optional target window.
struct KeyShortcut
{
    public
    {
        modifiers: Input.KeyModifiers = None     // Required modifier-key combination.
        key:       Input.Key = None     // Required non-modifier key.
        id:        WndId     = ""       // Command identifier sent on a match.
        #[Swag.View]
        target:    maybe *Wnd           // Explicit command target, or `null` to use normal routing.
    }
}

// Receives lifecycle, input, paint, command, and notification events for a [[Gui.Wnd]].
interface IWnd
{
    // Dispatches an arbitrary event to its typed callback.
    mtd onEvent(evt: IEvent)

    // Observes an event registered through the application's global hook list.
    mtd onHookEvent(evt: IEvent)
        where ends any Application.hookOnEvent
        where ends any Application.timersToDelete

    // Handles attachment to a surface and completion of construction.
    mtd onCreateEvent(evt: *CreateEvent)

    // Handles destruction before owned resources and storage are released.
    mtd onDestroyEvent(evt: *DestroyEvent)

    // Handles visibility or enabled-state changes.
    mtd onStateEvent(evt: *StateEvent)
        where ends any Application.hookOnEvent

    // Handles a change to the window's logical size.
    mtd onResizeEvent(evt: *ResizeEvent)

    // Rearranges content during a deferred layout pass.
    mtd onLayout()

    // Paints content scheduled before child windows.
    mtd onBeforePaint(evt: *PaintEvent)
        where ends any Painter

    // Paints the window's primary content.
    mtd onPaint(evt: *PaintEvent)

    // Paints overlays scheduled after child windows.
    mtd onAfterPaint(evt: *PaintEvent)

    // Handles keyboard presses, releases, and character input.
    mtd onKeyEvent(evt: *KeyEvent)

    // Handles pointer buttons, movement, wheel input, and cursor queries.
    mtd onMouseEvent(evt: *MouseEvent)

    // Handles a drag and drop gesture passing over, or released on, this window.
    //
    // A window claims the gesture by setting [[Gui.DragDropEvent.effect]]; leaving it at `None`
    // lets the event bubble to the parent the way an unhandled mouse event does.
    mtd onDragDropEvent(evt: *DragDropEvent)

    // Handles a platform window-system command.
    mtd onSysCommandEvent(evt: *SysCommandEvent)

    // Handles an application-defined platform message.
    mtd onSysUserEvent(evt: *SysUserEvent)

    // Handles a resolved-theme change.
    mtd onThemeEvent(evt: *ThemeEvent)

    // Handles expiration of a timer owned by this window.
    mtd onTimerEvent(evt: *TimerEvent)

    // Handles the end of a task this window watches through [[Gui.Wnd.taskNotifier]].
    mtd onTaskEvent(evt: *TaskEvent)

    // Handles keyboard-focus negotiation and changes.
    mtd onFocusEvent(evt: *FocusEvent)
        where me keeps evt
        where ends any Application.timers
        where ends any Application.timersToDelete

    // Handles a command not consumed by an attached action.
    mtd onCommandEvent(evt: *CommandEvent)

    // Supplies current enabled, checked, visible, and text state for a command.
    mtd onComputeStateEvent(evt: *CommandStateEvent)

    // Applies command state to a presentation window.
    mtd onApplyStateEvent(evt: *CommandStateEvent)

    // Handles the start of a rendered application frame.
    mtd onFrameEvent(evt: *FrameEvent)

    // Reads or writes persistent UI state through the supplied serializer.
    mtd onSerializeStateEvent(evt: *SerializeStateEvent)

    // Handles framework notifications such as theme changes.
    mtd onNotifyEvent(evt: *NotifyEvent)

    // Returns the size this window's own content needs, or zero on an axis it cannot answer.
    //
    // A window that draws text, an icon, or items answers with what showing them whole
    // costs, so a caption never has to be measured by hand at the call site. `available`
    // is the space the container can offer, which is what a window whose height follows
    // its width — wrapped text — answers against; a zero component means the container
    // has no constraint to give on that axis.
    //
    // This is a query, not a routed event: it is asked of one window and never bubbles.
    // [[Gui.Wnd.measure]] uses the answer only on an axis the author left unsized, so an
    // explicit size always wins.
    mtd measureContent(available: Math.Point)->Math.Point
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
}

// Configures window state, clipping, paint order, sibling ordering, and keyboard role.
#[Swag.EnumFlags]
enum WndFlags
{
    None = 0                // No flags are enabled.
    NoScroll                // Ignores the immediate parent's scroll offset and paints its own content without scrolling.
    ClipChildren            // Clips child painting to this window's client rectangle.
    Disabled                // Rejects user input and uses disabled presentation.
    Hidden                  // Excludes the window from painting, input, and layout visibility.
    BeforeChildrenPaint     // Enables the before-children paint phase.
    AfterChildrenPaint      // Enables the after-children overlay paint phase.
    TopMost                 // Keeps the window after normal siblings in paint order.
    NoFocusRing             // Suppresses the keyboard-focus ring, for a control that shows the focus its own way.

    // Acts on the keyboard activation key rather than merely holding the focus.
    //
    // Every button says so: it presses, it toggles, it selects. A box never opens the keyboard on
    // such a control, because the first key its reader pressed would act instead of answering the
    // question; see [[Gui.Dialog.keyboardEntry]].
    ActivatesOnKey
    NoPointerFocus     // Keeps pointer presses from assigning focus; explicit keyboard focus still works.
    FocusRing          // Draws the automatic outer ring for a keyboard-focusable widget; views and panels leave it off.
    NoFocusPaint       // Keeps the painted content when the focus arrives or leaves, for a view that looks the same either way.
}

// Forms one node in a retained GUI tree and provides layout, event, and painting services.
#[Swag.DynCast]
struct Wnd
{
    public
    {
        late itf: IWnd                       // Dynamic event receiver implemented by the concrete window type.
        #[Swag.View]
        surface:  maybe *Surface             // Surface containing this window, or `null` while detached.
        style:    ThemeStyle                 // Local style and inherited theme reference.
        wndFlags = WndFlags.ClipChildren     // Active state, clipping, and paint-order flags.
        userData: maybe *void                // Opaque application-owned payload; never dereferenced by GUI.

        position:      Math.Rectangle     // Logical rectangle relative to the parent client origin.
        preferredSize: Math.Point         // Natural layout size; non-positive components fall back to `position`.
        minSize:       Math.Point         // Inclusive minimum layout size.
        maxSize:       Math.Point         // Inclusive maximum layout size; zero components mean unbounded.
        scrollPos:     Math.Point         // Logical content offset applied to descendants.

        invalidatePadding: Math.Vector4     // Extra repaint extent around the logical rectangle.

        // Presentation-only state changes painting without moving layout, hit testing, or focus.

        readonly
        {
            presentationOpacity: f32        = 1              // Opacity of this window and its descendants, from zero through one.
            presentationOffset:  Math.Point                  // Paint-only displacement in logical pixels.
            presentationScale:   Math.Point = {1, 1}         // Paint-only horizontal and vertical scale factors, both positive.
            presentationPivot:   Math.Point = {0.5, 0.5}     // Fixed point of the scale, normalized inside the logical rectangle.
            presentationClip:    Math.Rectangle              // Local reveal rectangle when presentation clipping is enabled.
            hasPresentationClip: bool                        // Whether `presentationClip` limits painting.
        }

        #[Swag.View]
        parent: maybe *Wnd     // Structural parent responsible for position, layout, and lifetime.
        #[Swag.View]
        owner:  maybe *Wnd     // Logical owner used by popup and command routing when distinct from `parent`.

        // Child windows in paint order, back to front.
        //
        // The list is maintained by the window itself: attach through [[Gui.Wnd.setParent]] and
        // detach through [[Gui.Wnd.detachChild]] so parent, surface, style, and layout state stay
        // consistent.
        readonly children: Array!{*Wnd}

        name:      RichString     // Display text with optional rich spans.
        accessKey: rune = 0       // Case-insensitive access key; zero means none, and Alt mode reveals its underline.
        // Optional stable command, lookup, and persistence identifier. `Wnd.create` copies this
        // value; assignments made directly to the public field remain caller-owned.
        id:      maybe WndId
        cursor:  Cursor     // Cursor requested while the pointer is over this window.
        toolTip: String     // Plain tooltip text; empty disables the tooltip.

        toolTipShortcut: String     // Shortcut of the action the tooltip names, drawn as key caps after its words.
        toolTipHints:    Array!{HintLineItem}     // Other keys the tooltip teaches, one line each under its words.

        keyShortcuts: Array!{KeyShortcut}     // Key combinations routed from this subtree.
        actions:      Array!{IActionUI}       // Command actions exposed or consumed by this window.

        margin:      Math.Vector4           // Left, top, right, and bottom spacing outside the window.
        padding:     Math.Vector4           // Left, top, right, and bottom inset of the client area.
        dockStyle:   DockStyle   = None     // Legacy parent-relative docking behavior.
        anchorStyle: AnchorStyle = None     // Legacy response to parent-size deltas.
        layoutSpec:  LayoutSpec             // Container-driven measurement and arrangement policy.

        focusPolicy:     FocusPolicy = None     // Pointer and traversal focus policy.
        tabIndex:        s32         = -1       // Sibling Tab rank. Nonnegative ranks precede automatic reading order.
        arrowNavigation: bool     // Lets bare arrow keys move focus between this window's children.

        // Corner of the shape this window paints, which the keyboard-focus ring follows so the two
        // never cross. A widget that draws a themed tile publishes it from that tile while painting —
        // see [[Gui.ThemeImageRect.radius]] — because the tile a palette points a control at is the
        // only thing that knows whether the control is a pill or a square this frame.
        //
        // Left at zero the ring keeps the soft corner of [[Gui.ThemeMetrics.focusRing_Radius]], which
        // is what a control with no shape of its own — a check box and its label, a slider, a tab —
        // should be marked with.
        focusRingRadius: f32

        // Window the focus lands on when this one is given the focus, or `null` to take it.
        //
        // A composite declares the policy on itself and delegates the focus to the inner window
        // that actually handles the keys, so a caller holding the composite never has to know
        // which part of it edits, scrolls, or draws a caret.
        #[Swag.View]
        focusDelegate: maybe *Wnd

        backgroundStyle: BackgroundStyle = Transparent     // Semantic theme background painted before content.

        // Material applied to the already painted backdrop, before this window fades.
        //
        // Zero opacity disables it, which is the default. Call `invalidate` after changing it.
        // The owning surface repaints the complete scene
        // while a backdrop is active so filtering never accumulates across partial repaints.
        backdrop: BackdropEffect = {opacity: 0}
    }

    tabSequence:          u64                // Attachment order among siblings, independent of paint order.
    nextTabSequence:      u64                // Attachment order to assign to the next child.
    releasingFocus:       bool               // Excludes this subtree while it hands the keyboard off.
    hiddenAtPaint:        u32                // Value of 'Surface.completePaints' when destruction hid the window.
    allocation:           maybe *void        // Object that destruction releases, which has this window; `null` when a value holds it.
    allocatedType:        maybe typeinfo     // Type of `allocation`. The one of `itf` can be a window that this type embeds.
    paintsWhenHidden:     bool               // Whether a transition keeps this logically hidden subtree in the paint order.
    paintsBehindSiblings: bool               // Whether the hidden subtree is the outgoing page behind its replacement.

    // Layout bookkeeping. The layout pass owns it: reading it tells what the window is doing,
    // writing it from outside would desynchronize the pass from the tree.

    public readonly
    {
        isPendingDestroy: bool     // Whether the window is scheduled for destruction.
        managedByLayout:  bool     // Whether a layout container places this window.
        layoutDebug:      LayoutDebugInfo     // Last layout decision, for diagnostics.
    }

    #[Swag.View]
    internal shortcutLens: maybe *Lens.View

    private
    {
        cachedSizeHint:  SizeHint        // Memoized measure result, refreshed by the layout pass.
        createEventDone: bool            // Whether the create event was already delivered.
        layoutDirty:     bool = true     // Whether the next frame must re-run layout.
        idStorage:       String          // Owns the identifier passed to `Wnd.create`; `id` views this value.
    }

    public
    {
        hookOnEvent:      maybe HookEvent     // Runs before this window processes an event; returning `true` consumes it.
        hookOnChildEvent: maybe HookEvent     // Runs before a descendant or owned window processes an event; returning `true` consumes it.
    }
}

impl IWnd for Wnd
{
    // Routes each concrete event to the corresponding typed callback.
    mtd impl onEvent(evt: IEvent)
    {
        switch evt
        {
        case CreateEvent as ptr:
            .itf.onCreateEvent(ptr)

        case DestroyEvent as ptr:
            .itf.onDestroyEvent(ptr)

        case StateEvent as ptr:
            .itf.onStateEvent(ptr)

        case ResizeEvent as ptr:
            .itf.onResizeEvent(ptr)

        case PaintEvent as ptr where ptr.kind == .Before:
            .itf.onBeforePaint(ptr)

        case PaintEvent as ptr where ptr.kind == .Content:
            .itf.onPaint(ptr)

        case PaintEvent as ptr where ptr.kind == .After:
            .itf.onAfterPaint(ptr)

        case SysCommandEvent as ptr:
            .itf.onSysCommandEvent(ptr)

        case SysUserEvent as ptr:
            .itf.onSysUserEvent(ptr)

        case KeyEvent as ptr:
            .itf.onKeyEvent(ptr)

        case MouseEvent as ptr where ptr.kind != .Accept:
            .itf.onMouseEvent(ptr)

        case DragDropEvent as ptr:
            .itf.onDragDropEvent(ptr)

        case ThemeEvent as ptr:
            .itf.onThemeEvent(ptr)

        case TimerEvent as ptr:
            .itf.onTimerEvent(ptr)

        case TaskEvent as ptr:

            // The notification ran just before its task read as done; let that moment pass.
            let state = cast(*const Swag.TaskState, ptr.task)
            state.waitSubmission(ptr.submission)
            .itf.onTaskEvent(ptr)

        case FocusEvent as ptr:
            .itf.onFocusEvent(ptr)

        case CommandEvent as ptr:
            if not .executeAction(ptr)
            {
                .itf.onCommandEvent(ptr)
            }

        case CommandStateEvent as ptr where ptr.kind == .Compute:
            if not .updateAction(ptr)
            {
                .itf.onComputeStateEvent(ptr)
            }

        case CommandStateEvent as ptr where ptr.kind == .Apply:
            .itf.onApplyStateEvent(ptr)

        case FrameEvent as ptr:
            .itf.onFrameEvent(ptr)

        case SerializeStateEvent as ptr:
            .itf.onSerializeStateEvent(ptr)

        case NotifyEvent as ptr:
            .itf.onNotifyEvent(ptr)
        }
    }

    // Ignores global hook events by default.
    mtd impl onHookEvent(_: IEvent) {}

    // Reports no content size by default, which keeps the authored size on both axes.
    mtd impl measureContent(_: Math.Point)->Math.Point
    {
        return {}
    }

    // Performs no additional creation work by default.
    mtd impl onCreateEvent(_: *CreateEvent) {}

    // Releases no additional resources by default.
    mtd impl onDestroyEvent(_: *DestroyEvent) {}

    // Ignores state changes by default.
    mtd impl onStateEvent(_: *StateEvent) {}

    // Ignores size changes by default.
    mtd impl onResizeEvent(_: *ResizeEvent) {}

    // Performs no type-specific work during a deferred layout pass.
    mtd impl onLayout() {}

    // Paints no before-children content by default.
    mtd impl onBeforePaint(_: *PaintEvent) {}

    // Paints no primary content by default.
    mtd impl onPaint(_: *PaintEvent) {}

    // Paints no after-children overlay by default.
    mtd impl onAfterPaint(_: *PaintEvent) {}

    // Invalidates painting and requests layout after a theme change.
    mtd impl onThemeEvent(_: *ThemeEvent)
    {
        .invalidate()
        .sendResizeEvent()
    }

    // Ignores timers by default.
    mtd impl onTimerEvent(_: *TimerEvent) {}

    // Ignores finished tasks by default.
    mtd impl onTaskEvent(_: *TaskEvent) {}

    // Declines state serialization by default.
    mtd impl onSerializeStateEvent(_: *SerializeStateEvent) {}

    // Ignores frame callbacks by default.
    mtd impl onFrameEvent(_: *FrameEvent) {}

    // Declines platform commands by default.
    mtd impl onSysCommandEvent(evt: *SysCommandEvent)
    {
        evt.accepted = false
    }

    // Declines application-defined platform messages by default.
    mtd impl onSysUserEvent(evt: *SysUserEvent)
    {
        evt.accepted = false
    }

    // Declines keyboard input by default.
    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = false
    }

    // Declines pointer input by default.
    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        evt.accepted = false
    }

    // Declines dropped payloads by default.
    mtd impl onDragDropEvent(evt: *DragDropEvent)
    {
        evt.accepted = false
    }

    // Declines focus events by default.
    mtd impl onFocusEvent(evt: *FocusEvent)
    {
        evt.accepted = false
    }

    // Declines unhandled commands by default.
    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = false
    }

    // Declines command-state computation by default.
    mtd impl onComputeStateEvent(evt: *CommandStateEvent)
    {
        evt.accepted = false
    }

    // Declines command-state application by default.
    mtd impl onApplyStateEvent(evt: *CommandStateEvent)
    {
        evt.accepted = false
    }

    // Declines framework notifications by default.
    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        evt.accepted = false
    }
}

impl Wnd
{
    // How far outside its logical rectangle a window is allowed to paint, in logical units.
    // Borders, focus rings and shadows all sit in this margin.
    private const PaintExtentMargin = 32_f32

    // Popups belong above any chrome painted after the content view's children.
    internal mtd popupParent()->*Wnd
    {
        let view = .topView()
        if (me == view or view.isAncestorOf(me)) and not view.wndFlags.has(.AfterChildrenPaint)
        {
            return view
        }

        return .topWindow()
    }

    // Setup

    #[Swag.Inline]
    {
        // Returns the application that owns this window.
        mtd app()->*Application => .surface!.app

        // Returns the root content view of this window's surface.
        mtd topView()->*Wnd => .surface!.wnd.view

        // Returns the root surface window.
        mtd topWindow()->*SurfaceWnd => .surface!.wnd

        // Returns the resolved theme.
        mtd theme()->*Theme => .style.refr!.theme

        // Returns the resolved theme metrics.
        mtd themeMetrics()->*ThemeMetrics => ref .style.refr!.theme.metrics

        // Returns the resolved theme colors.
        mtd themeColors()->*ThemeColors => ref .style.refr!.theme.colors

        // Returns the resolved theme image rectangles.
        mtd themeRects()->*ThemeImageRects => ref .style.refr!.theme.rects

        // Returns the current frame timing.
        mtd timing()->*const Time.FrameTiming => ref .surface!.app.timing

        // Returns the time between the last two painted frames of the surface, in seconds.
        mtd paintDeltaSeconds()->f32 => .surface!.paintDeltaSeconds

        // Returns the resolved font family.
        mtd font()->FontFamily => .style.resolvedFont()
    }

    // Returns how much of the top of this window the top strip of its surface covers.
    //
    // The strip of an application window floats over the view (see [[Gui.SurfaceWnd]]). A part of
    // the content that must keep clear of the glyph, the title and the window buttons — a band of
    // controls, a page header, a form — insets its top by this amount; a document, an image or a
    // list scrolled under the title ignores it. The result is zero when the surface has no
    // floating strip or when this window starts below it.
    //
    // The view receives a resize event whenever the strip appears or goes, so a layout that reads
    // this value on resize stays in step with full screen and caption changes.
    mtd stripInset()->f32
    {
        let srfn = .surface
        if not srfn
        {
            return 0
        }

        let frame = srfn.wnd
        let strip = frame.stripHeight()
        if strip <= 0 or frame.padding.y >= strip
        {
            return 0
        }

        return Math.max(frame.surfaceRect().y + strip - .surfaceRect().y, 0)
    }

    // Allocates a concrete window with an empty name and rectangle.
    #[Swag.Inline]
    func create!{T}(parent: maybe *Wnd = null, id: maybe WndId = null, hook: maybe HookEvent = null)->*T
        where result keeps hook
        where result keeps parent
        where ends parent.children => create!{T}(parent, "", {}, id, hook)

    // Allocates a concrete window with an empty name at `position`.
    #[Swag.Inline]
    func create!{T}(parent: maybe *Wnd, position: Math.Rectangle, id: maybe WndId = null, hook: maybe HookEvent = null)->*T
        where result keeps hook
        where result keeps parent
        where ends parent.children => create!{T}(parent, "", position, id, hook)

    // Allocates a concrete window of type `T` named `name` at `position`.
    //
    // With a `parent`, the window is attached at once and receives its create and resize
    // events; without one, it waits for [[Gui.Wnd.setParent]]. `position` also becomes the
    // preferred layout size. The application releases the window after [[Gui.Wnd.destroy]].
    func create!{T}(parent: maybe *Wnd, name: maybe string, position: Math.Rectangle, id: maybe WndId = null, hook: maybe HookEvent = null)->*T
        where result keeps hook
        where result keeps parent
        where ends parent.children
    {
        with let res = Memory.new!{T}()
        {
            .allocation    = res
            .allocatedType = #typeof(T)
            .itf           = deref res
            .name.set(name)
            .idStorage     = id orelse ""
            .id            = id ? .idStorage.toString() : null
            .position      = position
            .preferredSize = Math.Point{position.width, position.height}
            .hookOnEvent   = hook

            if parent
            {
                .setParent(parent)
                .sendCreateEvent()
                .sendResizeEvent()
            }
        }

        return res
    }

    // Replaces the identifier with one copied into storage owned by this window.
    internal mtd setId(id: maybe WndId)
    {
        .idStorage = id orelse ""
        .id        = id ? .idStorage.toString() : null
    }

    // Destroys this window and its subtree immediately.
    //
    // Every window of the subtree receives its destroy event before this returns; storage is
    // still released at the end of the frame. Prefer [[Gui.Wnd.destroy]] from an event handler.
    mtd destroyNow()
    {
        let srfn = unwrap .surface
        Swag.assert(not .isPendingDestroy)

        // Each child's destroyWnd removes it from '.children': iterating the array while it
        // shrinks would skip every other child, so always consume the back one.
        while not .children.isEmpty()
        {
            .children.back().destroyNow()
        }

        srfn.app.destroyWnd(me)
    }

    // Schedules this window and its subtree for destruction at the end of the frame.
    //
    // The window is hidden and gives up focus and the mouse capture at once. Its destroy event and
    // storage release follow once dispatch is safe, so this is the form to call from an event handler.
    mtd destroy()
    {
        if not .beginDestruction()
        {
            return
        }

        for c in .children
        {
            c.destroy()
        }

        .surface!.app.postDestroy.add(me)
        .invalidate()

        if .parent and not .parent.isPendingDestroy
        {
            .parent.invalidateLayout()
            .parent.applyLayout()
        }
    }

    // Enters teardown before any child is retired. The headless host shares this transition
    // for its embedded surface window, whose storage and native lifetime it owns itself.
    internal mtd beginDestruction()->bool
        where ends any Application.timersToDelete
    {
        let srfn = unwrap .surface
        if .isPendingDestroy
        {
            .wndFlags.add(.Hidden)
            return false
        }

        // The keyboard does not go down with the window: it continues to the stop that follows,
        // exactly as when the window is hidden. Done while the window is still in the traversal,
        // so where it stood is still known — otherwise the focus is simply dropped when the window
        // is finally unregistered, and the next Tab restarts at the top of the surface.
        .releaseFocus()

        // Nor does it keep the mouse: the release of a window can wait for as long as a command does,
        // and a captured pointer would send every move and click to what the user no longer sees.
        if srfn.app.mouseCaptureWnd == me
        {
            srfn.app.releaseMouse()
        }

        .wndFlags.add(.Hidden)
        .isPendingDestroy = true
        .hiddenAtPaint    = srfn.completePaints

        // A streaming view can still own a short-period timer while it is replaced; retire those
        // timers now, while leaving posted commands and routing registration alive until the end
        // of the frame. A popup, for example, posts its selected command and then destroys itself.
        srfn.app.animator.cancelTarget(me)
        srfn.app.unregisterWndTimers(me)
        return true
    }

    private mtd firstTopMostIndex()->u64
    {
        for c, i in .children
        {
            if c.wndFlags.has(.TopMost)
            {
                return i
            }
        }

        return Swag.U64.Max
    }

    private mtd assignSurface(surface: maybe *Surface)
    {
        .surface = surface
        for child in .children
        {
            child.assignSurface(surface)
        }
    }

    // Reparents this window, or detaches it when `who` is `null`.
    //
    // The complete subtree follows the new surface. Cycles are rejected.
    mtd setParent(who: maybe *Wnd)
        where .parent keeps who
        where who.children keeps me
        where ends who.children
    {
        if who == .parent
        {
            return
        }

        if who
        {
            Swag.assert(who != me)
            Swag.assert(not who.isPendingDestroy, "a window that is being destroyed takes no new child")
            Swag.assert(not .isAncestorOf(who), "cannot parent a window to its descendant")
        }

        if .parent
        {
            let oldParent = .parent
            let keepFocus = who and who.surface == .surface and who.isVisible() and who.isEnabled()
            let detached  = oldParent.detachChildImpl(me, keepFocus)
            Swag.assert(detached)
        }

        if who
        {
            .parent             = who
            .tabSequence        = who.nextTabSequence
            who.nextTabSequence += 1
            .assignSurface(who.surface)

            // Add the window at the back, or before the first topmost window
            if who.children.isEmpty()
            {
                who.children.add(me)
            }
            else
            {
                var idxToInsert = who.children.count
                if not (.wndFlags & .TopMost)
                {
                    idxToInsert = who.firstTopMostIndex()
                    if idxToInsert == Swag.U64.Max
                    {
                        idxToInsert = who.children.count
                    }
                }

                who.children.insertAt(idxToInsert, me)
            }

            who.invalidate()
            who.invalidateLayout()
        }
        else
        {
            .parent = null
            .assignSurface(null)
        }

        .computeStyle()
        .sendCreateEvent()
    }

    // Returns the explicit owner when present, otherwise the structural parent.
    mtd ownerOrParent()->maybe *Wnd => .owner orelse .parent

    // State

    // Shows the window, or hides it when `b` is false.
    mtd show(b = true)
    {
        if not b
        {
            .hide()
            return
        }

        if not .wndFlags.has(.Hidden)
        {
            return
        }

        .wndFlags.remove(.Hidden)
        .parent?.invalidateLayout()
        .parent!.invalidate()
    }

    // Hides the window and releases the keyboard focus held by its subtree.
    //
    // Set `keepActivities` to let this window's timers and queued events continue while hidden.
    mtd hide(keepActivities = false)
    {
        if .wndFlags.has(.Hidden)
        {
            return
        }

        .releaseFocus()
        .sendHideStateEvent()
        .wndFlags.add(.Hidden)
        .app().unregisterWnd(me, keepActivities)
        .parent?.invalidateLayout()
        .parent!.invalidate()
    }

    // Enables the window, or disables it when `state` is false.
    //
    // A disabled window rejects input, gives up the keyboard focus, and paints its disabled
    // presentation, as do its descendants.
    mtd enable(state = true)
    {
        if state
        {
            if not .wndFlags.has(.Disabled)
            {
                return
            }

            .wndFlags.remove(.Disabled)
        }
        else
        {
            if .wndFlags.has(.Disabled)
            {
                return
            }

            .releaseFocus()
            .sendDisableStateEvent()
            .wndFlags.add(.Disabled)
            .app().clearWndInputState(me)
        }

        .invalidate()
    }

    // Disables the window, like `enable(false)`.
    mtd disable()
    {
        .enable(false)
    }

    // Reports whether this window and every structural ancestor are visible.
    mtd isVisible()->bool
    {
        var toCheck: maybe *Wnd = me
        while toCheck
        {
            if toCheck.wndFlags.has(.Hidden)
            {
                return false
            }

            toCheck = toCheck.parent
        }

        return true
    }

    // Reports whether this window or a structural ancestor is hidden.
    mtd isHidden()->bool => not .isVisible()

    // Reports this window's own visibility flag, independently of its ancestors.
    mtd isLocallyVisible()->bool => not .wndFlags.has(.Hidden)

    // Reports whether this window and every structural ancestor are enabled.
    mtd isEnabled()->bool
    {
        var toCheck: maybe *Wnd = me
        while toCheck
        {
            if toCheck.wndFlags.has(.Disabled)
            {
                return false
            }

            toCheck = toCheck.parent
        }

        return true
    }

    // Reports whether this window or a structural ancestor is disabled.
    mtd isDisabled()->bool => not .isEnabled()

    // Reports this window's own enabled flag, independently of its ancestors.
    mtd isLocallyEnabled()->bool => not .wndFlags.has(.Disabled)

    // Paint

    // Resolves the style of this window against its application style.
    //
    // A detached window keeps its current style until it is attached to a surface.
    mtd computeStyle()
    {
        let srf = .surface
        if srf
        {
            .style.compute(me, ref srf.app.style)
        }
    }

    // Resolves the pending styles of this window and of its visible descendants.
    //
    // A style resolved by the paint pass itself resizes and invalidates windows that are being
    // painted, and the surface then paints a second time.
    internal mtd settleStyles()
    {
        .computeStyle()
        for i in .children.count
        {
            // A theme event may destroy or add children.
            if i >= .children.count
            {
                break
            }

            let child = .children[i]
            if not child.isPendingDestroy and not child.wndFlags.has(.Hidden)
            {
                child.settleStyles()
            }
        }

        .style.dirty = false
    }

    // Paints this window and its visible descendants into `bc` in z-order.
    mtd paint(bc: *PaintContext)
    {
        let opacity = Math.saturate(.presentationOpacity)
        if opacity <= 0
        {
            return
        }

        if .backdrop.opacity > 0
        {
            var material = .backdrop
            material.opacity *= opacity
            material.draw(bc.painter, .presentationRect())
        }

        let scaled = .presentationScale != Math.Point{1, 1}
        if opacity >= 1 and .presentationOffset == {} and not .hasPresentationClip and not scaled
        {
            .paintContent(bc)
            return
        }

        // A scale composites through a layer like a fading subtree does: descendants push their
        // clipping rectangles in unscaled parent space, so the transform has to apply once, to
        // the finished image, rather than to every recorded command.
        let painter = bc.painter
        if (opacity < 1 or scaled) and .position.width > 0 and .position.height > 0
        {
            // The layer holds everything the window paints, not only its logical rectangle: a
            // floating surface casts its shadow and a control rings its focus outside it, and a
            // layer cut to the rectangle would drop them for as long as the fade lasts.
            let extent = .paintExtent(.position)
            var layer: Layer
            layer.begin(painter, {
                width: cast(s32, Math.ceil(extent.width)),
                height: cast(s32, Math.ceil(extent.height))})

            // `paintContent` is authored in parent coordinates. Move that parent origin so the
            // painted extent records at the layer origin.
            painter.translateTransform(-extent.x, -extent.y)
            .paintContent(bc)
            layer.end()

            let logical     = .presentationRect()
            let destination = Math.Rectangle{
                logical.x + (extent.x - .position.x) * .presentationScale.x,
                logical.y + (extent.y - .position.y) * .presentationScale.y,
                Math.ceil(extent.width) * .presentationScale.x,
                Math.ceil(extent.height) * .presentationScale.y}

            painter.pushState()
            if .hasPresentationClip
            {
                var clip = .presentationClip
                clip.x, clip.width  *= .presentationScale.x
                clip.y, clip.height *= .presentationScale.y
                clip.offset(logical.x, logical.y)
                painter.pushClippingRect(clip)
            }

            // The layer was cleared to transparent and painted over it, so each colour already
            // carries its coverage: composited with alpha again, the antialiased rim of a panel
            // and its shadow would darken twice and draw a dark outline for as long as the fade
            // lasts. The opacity scales colour and alpha alike, as a premultiplied source wants.
            layer.draw({
                dstRect: destination,
                color: Color.fromArgbF32(opacity, opacity, opacity, opacity),
                blendingMode: .Premultiplied,
                writeAlpha: false})

            if .hasPresentationClip
            {
                painter.popClippingRect()
            }

            painter.popState()
            return
        }

        painter.pushState()
        painter.translateTransform(.presentationOffset.x, .presentationOffset.y)
        if .hasPresentationClip
        {
            var clip = .presentationClip
            clip.offset(.position.x, .position.y)
            painter.pushClippingRect(clip)
        }

        .paintContent(bc)

        if .hasPresentationClip
        {
            painter.popClippingRect()
        }

        painter.popState()
    }

    internal mtd hasBackdrop()->bool
    {
        if .presentationOpacity <= 0
        {
            return false
        }

        if .backdrop.opacity > 0
        {
            return true
        }

        for child in .children where not child.isPendingDestroy and
                                     (not child.wndFlags.has(.Hidden) or child.paintsWhenHidden)
        {
            if child.hasBackdrop()
            {
                return true
            }
        }

        return false
    }

    private mtd paintContent(bc: *PaintContext)
    {
        let painter = bc.painter
        if painter.isEmptyClippingRect()
        {
            return
        }

        // Recompute style if necessary
        .computeStyle()

        // Transmit disabled state to children
        let lastDisabled = bc.isDisabled
        if .wndFlags.has(.Disabled)
        {
            bc.isDisabled = true
        }

        // Background
        let theme = .theme()
        switch .backgroundStyle
        {
        case .Application:      painter.fillRect(.position, theme.colors.ground)
        case .Window:           painter.fillRect(.position, theme.colors.wnd_Bk)
        case .Surface:          painter.fillRect(.position, theme.colors.surface)
        case .Panel:            theme.drawSubRect(painter, .position, ref theme.rects.panel_Bk, .themeColors().wnd_Bk)
        case .Dialog:           painter.fillRect(.position, theme.colors.dlg_Bk)
        case .View:             painter.fillRect(.position, theme.colors.view_Bk)
        case .InformationBar:   painter.fillRect(.position, theme.colors.informationBar_Bk)
        case .InformationPanel: theme.drawSubRect(painter, .position, ref theme.rects.panel_Bk, .themeColors().informationBar_Bk)
        case .CommandBar:       painter.fillRect(.position, theme.colors.commandBar_Bk)
        case .ToolBar:          painter.fillRect(.position, theme.colors.toolBar_Bk)
        case .Transparent:      break
        }

        painter.translateTransform(.position.x, .position.y)
        let curTrs = painter.transform()
        var evt    = PaintEvent{}
        evt.paintContext = bc

        // Pre paint. Clipping is parent. No scroll
        if .wndFlags.has(.BeforeChildrenPaint)
        {
            evt.kind = .Before
            painter.pushState()
            .sendEvent(ref evt)
            painter.popState()
        }

        // Clipping
        if .wndFlags.has(.ClipChildren)
        {
            painter.pushClippingRect(.clientRect())
        }

        if not painter.isEmptyClippingRect()
        {
            // Me
            if not .wndFlags.has(.NoScroll)
            {
                painter.translateTransform(-.scrollPos.x, -.scrollPos.y)
            }

            evt.kind = .Content
            painter.pushState()
            .sendEvent(ref evt)
            painter.popState()
            painter.setTransform(curTrs)

            // An outgoing page is a backdrop. A floating surface fades in its own stacking order.
            for c in .children where c.wndFlags.has(.Hidden) and
                                     c.paintsWhenHidden and
                                     c.paintsBehindSiblings and
                                     not c.isPendingDestroy
            {
                .paintChild(bc, c)
            }

            for c in .children where not c.wndFlags.has(.Hidden) or c.paintsWhenHidden and not c.paintsBehindSiblings and not c.isPendingDestroy
            {
                .paintChild(bc, c)
            }

            if .managedByLayout and .surface and (.surface).app.options.showLayoutRects
            {
                painter.drawRect(.clientRect(), Color.fromArgb(0x66FFCC00), 1)
            }
        }

        // Restore clipping
        if .wndFlags.has(.ClipChildren)
        {
            painter.popClippingRect()
        }

        // Post paint. Clipping is parent. No scroll
        if .wndFlags.has(.AfterChildrenPaint)
        {
            painter.setTransform(curTrs)
            evt.kind = .After
            painter.pushState()
            .sendEvent(ref evt)
            painter.popState()
        }

        // Focus rings sit outside controls. Draw them after the root has left every child clip,
        // so a button touching the edge of a panel keeps all four sides of its ring.
        let surface = .surface
        if not .parent and
           surface and
           (surface.app.options.showFocusRings or
            (surface.app.focusVisible and
             surface.app.keyboardFocusWnd and
             surface.app.keyboardFocusWnd.surface == surface))
        {
            painter.setTransform(curTrs)
            .paintFocusOverlays(painter, .surfaceRect())
        }

        bc.isDisabled = lastDisabled
        .style.dirty  = false
    }

    // Paints traversal rings above the completed surface, beyond the clipping of child panels.
    private mtd paintFocusOverlays(painter: *Painter, root: Math.Rectangle)
    {
        if .isPendingDestroy or not .isLocallyVisible() or not .isLocallyEnabled()
        {
            return
        }

        if .focusPolicy == .Tab and
           .wndFlags.has(.FocusRing) and
           not .wndFlags.has(.NoFocusRing) and
           .showsFocusRing()
        {
            var rect = .surfaceRect()
            rect.offset(-root.x, -root.y)
            .theme().drawFocusRing(painter, rect, .focusRingRadius)
        }

        for child in .children
        {
            if .wndFlags.has(.ClipChildren) and not child.surfaceRect().intersects(.surfaceRect())
            {
                continue
            }

            child.paintFocusOverlays(painter, root)
        }
    }

    private mtd paintChild(bc: *PaintContext, child: *Wnd)
    {
        let painter = bc.painter
        painter.pushState()
        if not child.wndFlags.has(.NoScroll)
        {
            painter.translateTransform(-.scrollPos.x, -.scrollPos.y)
        }

        // A window that cannot reach the region being repainted is skipped whole, rather than
        // recording commands for the painter to clip away. A repaint is usually one control
        // wide -- a caret, a hovered row, the picture of a playing video -- while the tree it
        // sits in is the whole window, so this is most of the frame.
        //
        // Only a window whose subtree stays inside its own rectangle can be rejected on that
        // rectangle: one with no children, and one that clips the children it has. Any other
        // may have a descendant reaching outside it, and nothing here records how far.
        if child.children.isEmpty() or child.wndFlags.has(.ClipChildren)
        {
            var bounds = child.presentationRect()
            bounds.offset(painter.transform().tx, painter.transform().ty)
            if not child.paintExtent(bounds).intersects(painter.clippingRect())
            {
                let srf = .surface
                if srf
                {
                    srf.skippedWnds += 1
                }

                painter.popState()
                return
            }
        }

        let srf = .surface
        if srf
        {
            srf.paintedWnds += 1
        }

        child.paint(bc)
        painter.popState()
    }

    // Grows a rectangle of this window to everything the window may paint into.
    //
    // A window draws a border, a focus ring or a shadow outside its logical rectangle, so the
    // region `invalidate` marks dirty is wider than `position`. A paint pass rejects a window on
    // the same rectangle, and that is why the two share this: rejecting on a tighter bound than
    // the one that was dirtied would leave the difference stale on screen.
    internal mtd const paintExtent(rect: Math.Rectangle)->Math.Rectangle
    {
        var result: #returntype = rect
        result.applyPadding(.invalidatePadding)
        result.applyPadding({-PaintExtentMargin, -PaintExtentMargin, -PaintExtentMargin, -PaintExtentMargin})
        return result
    }

    // Schedules this window, including the margin it may paint outside its rectangle, for repainting.
    mtd invalidate()
    {
        .surface?.invalidateRect(.paintExtent(.surfaceRect()))
    }

    // A containing editor frame can draw the indicator beyond the recipient's own paint extent.
    internal mtd invalidateFocusDecoration()
    {
        if not .wndFlags.has(.NoFocusPaint)
        {
            .invalidate()
        }

        var ancestor = .parent
        while ancestor
        {
            if ancestor is FrameWnd as frame where frame.frameFlags.has(.FocusBorder)
            {
                frame.invalidate()
            }

            ancestor = ancestor.parent
        }
    }

    // Invalidates one local rectangle after converting it to surface coordinates.
    mtd invalidateRect(rect: Math.Rectangle)
    {
        .surface?.invalidateRect(.localToSurface(rect))
    }

    // Returns the rectangle this window paints into, in parent coordinates.
    //
    // Presentation state moves and scales the painted image without moving [[Gui.Wnd.position]],
    // so this is where the window is seen while [[Gui.Wnd.presentationOffset]] or
    // [[Gui.Wnd.presentationScale]] is not at rest. Layout, hit testing, and focus keep using
    // [[Gui.Wnd.position]].
    mtd const presentationRect()->Math.Rectangle
    {
        var result: #returntype = .position
        let pivotX = result.x + result.width * .presentationPivot.x
        let pivotY = result.y + result.height * .presentationPivot.y
        result.x      = pivotX + (result.x - pivotX) * .presentationScale.x
        result.y      = pivotY + (result.y - pivotY) * .presentationScale.y
        result.width  *= .presentationScale.x
        result.height *= .presentationScale.y
        result.offset(.presentationOffset)
        return result
    }

    private mtd invalidatePresentation()
    {
        let anchor = .surfaceRect()
        var rect   = .presentationRect()
        rect.offset(anchor.x - .position.x, anchor.y - .position.y)
        .surface?.invalidateRect(.paintExtent(rect))
    }

    // Keeps a logically hidden window in its parent's paint order during a visual handoff.
    internal mtd setPaintWhenHidden(enabled: bool, behindSiblings = false)
    {
        if .paintsWhenHidden == enabled and .paintsBehindSiblings == behindSiblings
        {
            return
        }

        .paintsWhenHidden     = enabled
        .paintsBehindSiblings = behindSiblings
        .parent?.invalidate()
    }

    // Changes paint-only opacity without changing layout, hit testing, or focus.
    mtd setPresentationOpacity(opacity: f32)
    {
        let value = Math.saturate(opacity)
        if .presentationOpacity == value
        {
            return
        }

        .invalidatePresentation()
        .presentationOpacity = value
        .invalidatePresentation()
    }

    // Changes paint-only displacement without changing the logical window rectangle.
    mtd setPresentationOffset(offset: Math.Point)
    {
        if .presentationOffset == offset
        {
            return
        }

        .invalidatePresentation()
        .presentationOffset = offset
        .invalidatePresentation()
    }

    // Changes the paint-only scale applied around [[Gui.Wnd.presentationPivot]].
    //
    // Both factors must be positive. The subtree is composited once and then resampled, so a
    // factor far above one softens text; scale is meant for arrival, emphasis, and press
    // feedback rather than for zooming a view.
    mtd setPresentationScale(scale: Math.Point)
    {
        Swag.assert(scale.x > 0 and scale.y > 0)
        if .presentationScale == scale
        {
            return
        }

        .invalidatePresentation()
        .presentationScale = scale
        .invalidatePresentation()
    }

    // Changes the fixed point of [[Gui.Wnd.presentationScale]], normalized inside the logical rectangle.
    //
    // `Math.Point{0.5, 0.5}` scales about the center, `Math.Point{0, 0}` about the top-left corner. Values outside
    // the unit square are accepted and place the fixed point beyond the window.
    mtd setPresentationPivot(pivot: Math.Point)
    {
        if .presentationPivot == pivot
        {
            return
        }

        .invalidatePresentation()
        .presentationPivot = pivot
        .invalidatePresentation()
    }

    // Limits painting to `clip`, expressed in local logical coordinates.
    mtd setPresentationClip(clip: Math.Rectangle)
    {
        if .hasPresentationClip and .presentationClip == clip
        {
            return
        }

        .invalidatePresentation()
        .presentationClip    = clip
        .hasPresentationClip = true
        .invalidatePresentation()
    }

    // Removes the paint-only reveal rectangle.
    mtd clearPresentationClip()
    {
        if not .hasPresentationClip
        {
            return
        }

        .invalidatePresentation()
        .hasPresentationClip = false
        .invalidatePresentation()
    }

    // Restores opaque, undisplaced, unscaled, unclipped presentation.
    mtd resetPresentation()
    {
        if .presentationOpacity == 1 and
           .presentationOffset == {} and
           .presentationScale == (Math.Point{1, 1}) and
           not .hasPresentationClip
        {
            return
        }

        .invalidatePresentation()
        .presentationOpacity = 1
        .presentationOffset  = {}
        .presentationScale   = {1, 1}
        .presentationPivot   = {0.5, 0.5}
        .hasPresentationClip = false
        .invalidatePresentation()
    }

    // Layout sizing contract

    // Requests measurement and arrangement before the next paint, propagating to the root.
    mtd invalidateLayout()
    {
        // A dirty descendant has already marked every ancestor on the way here.
        if .layoutDirty
        {
            return
        }

        .layoutDirty = true
        .parent?.invalidateLayout()
    }

    // Drains deferred layout from the root down. Measuring alone does not arrange a container.
    internal mtd flushLayout()
    {
        // A clean node has no dirty descendants: invalidateLayout propagates to the root.
        if .isPendingDestroy or not .layoutDirty
        {
            return
        }

        .layoutDirty = false
        .itf.onLayout()
        .applyLayout()
        .invalidate()

        for child in .children
        {
            child.flushLayout()
        }
    }

    // Returns the component-wise sum of legacy and container layout margins.
    mtd layoutMargin()->Math.Vector4 => .margin + .layoutSpec.margin

    // Resolves local style and minimum, preferred, and maximum size for the available space.
    //
    // An axis the author left unsized is answered by [[Gui.IWnd.measureContent]], so a
    // button widens with its caption and a wrapped paragraph grows taller in a language
    // that says the same thing in more words. An axis carrying an explicit size keeps it.
    mtd measure(available: Math.Point)->SizeHint
    {
        .computeStyle()
        var result: #returntype

        result.min   = .minSize
        result.max.x = .maxSize.x > 0 ? .maxSize.x : Swag.F32.Max
        result.max.y = .maxSize.y > 0 ? .maxSize.y : Swag.F32.Max

        result.preferred = .preferredSize

        // The content only answers where nothing was authored, which is what keeps every
        // hand-sized surface of the repository arranged exactly as before.
        var content: Math.Point
        if result.preferred.x <= 0 or result.preferred.y <= 0
        {
            // Content measures in fractional units, text above all, while layouts place windows
            // on whole units. Rounded to the nearest one, a paragraph measured 401.2 wide is
            // given 401 and wraps a word its measure fitted, so the room content asks for is the
            // next whole unit. The tolerance is the 1/64 precision of font metrics.
            const MetricPrecision = 1.0_f32 / 64
            content   = .itf.measureContent(available)
            content.x = Math.max(Math.ceil(content.x - MetricPrecision), 0)
            content.y = Math.max(Math.ceil(content.y - MetricPrecision), 0)
            if result.preferred.x <= 0
            {
                result.preferred.x = content.x
            }

            if result.preferred.y <= 0
            {
                result.preferred.y = content.y
            }
        }

        if result.preferred.x <= 0
        {
            result.preferred.x = .position.width
        }

        if result.preferred.y <= 0
        {
            result.preferred.y = .position.height
        }

        if result.preferred.x <= 0
        {
            result.preferred.x = result.min.x
        }

        if result.preferred.y <= 0
        {
            result.preferred.y = result.min.y
        }

        result.min.x = Math.max(result.min.x, 0)
        result.min.y = Math.max(result.min.y, 0)

        if .layoutSpec.policyX == SizePolicy.Fixed
        {
            result.min.x = Math.max(result.min.x, result.preferred.x)
        }

        if .layoutSpec.policyY == SizePolicy.Fixed
        {
            result.min.y = Math.max(result.min.y, result.preferred.y)
        }

        result.max.x       = Math.max(result.max.x, result.min.x)
        result.max.y       = Math.max(result.max.y, result.min.y)
        result.preferred.x = Math.clamp(result.preferred.x, result.min.x, result.max.x)
        result.preferred.y = Math.clamp(result.preferred.y, result.min.y, result.max.y)

        if .layoutSpec.policyX == SizePolicy.Fixed
        {
            result.max.x = result.preferred.x
        }

        if .layoutSpec.policyY == SizePolicy.Fixed
        {
            result.max.y = result.preferred.y
        }

        .cachedSizeHint = result
        .layoutDebug.measuredMin       = result.min
        .layoutDebug.measuredPreferred = result.preferred
        .layoutDebug.measuredMax       = result.max
        .layoutDebug.contentSize       = content
        return result
    }

    // Clamps and applies a container-assigned rectangle, recording diagnostics.
    mtd arrange(rect: Math.Rectangle)
    {
        var pos    = rect
        let before = pos
        .clampSize(ref pos)

        .managedByLayout = true
        .setPosition(pos, false)

        .layoutDebug.arrangedRect  = pos
        .layoutDebug.clippedX      = pos.width < .cachedSizeHint.min.x
        .layoutDebug.clippedY      = pos.height < .cachedSizeHint.min.y
        .layoutDebug.clampedByMinX = before.width < pos.width
        .layoutDebug.clampedByMinY = before.height < pos.height
        .layoutDebug.clampedByMaxX = before.width > pos.width
        .layoutDebug.clampedByMaxY = before.height > pos.height
    }

    // Prints this subtree's last measure and arrange decisions when diagnostics are enabled.
    mtd dumpLayoutTree()
    {
        let srf = .surface
        if srf and not srf.app.options.dumpLayoutTree
        {
            return
        }

        .dumpLayoutTreeNode(0)
    }

    private mtd dumpLayoutTreeNode(depth: u32)
    {
        for _ in depth
        {
            Console.print("  ")
        }

        Console.println(Swag.kindOf(.itf).name,
                        " name=",
                        .name.text,
                        " rect=",
                        .position.x,
                        ",",
                        .position.y,
                        ",",
                        .position.width,
                        ",",
                        .position.height,
                        " min=",
                        .layoutDebug.measuredMin.x,
                        "x",
                        .layoutDebug.measuredMin.y,
                        " pref=",
                        .layoutDebug.measuredPreferred.x,
                        "x",
                        .layoutDebug.measuredPreferred.y,
                        " max=",
                        .layoutDebug.measuredMax.x,
                        "x",
                        .layoutDebug.measuredMax.y,
                        " arranged=",
                        .layoutDebug.arrangedRect.x,
                        ",",
                        .layoutDebug.arrangedRect.y,
                        ",",
                        .layoutDebug.arrangedRect.width,
                        ",",
                        .layoutDebug.arrangedRect.height,
                        " clip=",
                        .layoutDebug.clippedX,
                        "/",
                        .layoutDebug.clippedY,
                        " clampMin=",
                        .layoutDebug.clampedByMinX,
                        "/",
                        .layoutDebug.clampedByMinY,
                        " clampMax=",
                        .layoutDebug.clampedByMaxX,
                        "/",
                        .layoutDebug.clampedByMaxY)

        for c in .children
        {
            c.dumpLayoutTreeNode(depth + 1)
        }
    }

    // Coordinates

    // Moves this window back inside its parent's rectangle, keeping `marginW` and `marginH` of room.
    //
    // An edge crossing the far side of the parent is pulled back, or, with `simX` or `simY`,
    // the window flips to the other side of where it was placed, as a popup does against a
    // screen edge. The near edges are then kept visible too.
    mtd fitPosInParent(marginW: f32 = 0, marginH: f32 = 0, simX = false, simY = false)
    {
        let parent = unwrap .parent
        var pos    = .position
        if pos.x + pos.width > parent.position.width - marginW
        {
            if simX
            {
                pos.x -= (pos.width + marginH)
            }
            else
            {
                pos.x = parent.position.width - pos.width - marginW
            }
        }

        if pos.y + pos.height > parent.position.height - marginH
        {
            if simY
            {
                pos.y -= (pos.height + marginH)
            }
            else
            {
                pos.y = parent.position.height - pos.height - marginH
            }
        }

        // Oversized and anchored popups can start outside the near edges without ever crossing a
        // far edge. Keep those edges visible too; shadow/padding then supplies the visual air.
        pos.x = Math.max(pos.x, marginW)
        pos.y = Math.max(pos.y, marginH)

        if pos != .position
        {
            .setPosition(pos)
        }
    }

    // Converts a physical screen position to logical coordinates of this window's surface.
    mtd const screenToSurface(pos: Math.Point)->Math.Point
    {
        let srfn = unwrap .surface
        return Math.Point{(pos.x - srfn.position.x) / srfn.dpiScale, (pos.y - srfn.position.y) / srfn.dpiScale}
    }

    // Returns the number of physical device pixels covered by one logical unit of this window.
    //
    // Pass it to [[Pixel.Painter.measureStringSnapped]] and
    // [[Pixel.Painter.computeTextDrawInfo]] so measured positions land on the same
    // device grid the text is drawn with. A detached window answers one.
    mtd const deviceScale()->f32
    {
        if not .surface
        {
            return 1
        }

        return .surface.dpiScale
    }

    // Converts a position in surface coordinates to this window's local coordinates.
    mtd const surfaceToLocal(pos: Math.Point)->Math.Point
    {
        let r = .surfaceRect()
        return Math.Point{pos.x - r.x, pos.y - r.y}
    }

    // Converts a position in this window's local coordinates to surface coordinates.
    mtd const localToSurface(pos: Math.Point)->Math.Point
    {
        let r = .surfaceRect()
        return Math.Point{pos.x + r.x, pos.y + r.y}
    }

    // Converts a rectangle in this window's local coordinates to surface coordinates.
    mtd const localToSurface(pos: Math.Rectangle)->Math.Rectangle
    {
        let r = .surfaceRect()
        return Math.Rectangle{pos.x + r.x, pos.y + r.y, pos.width, pos.height}
    }

    // Returns the unpadded local client rectangle.
    mtd const clientRect()->Math.Rectangle => Math.Rectangle{0, 0, .position.width, .position.height}

    // Returns the local client rectangle inset by [[Gui.Wnd.padding]].
    mtd const paddedClientRect()->Math.Rectangle
    {
        var result: #returntype = .clientRect()
        result.applyPadding(.padding)
        return result
    }

    // Returns this window's rectangle in surface coordinates.
    mtd const surfaceRect()->Math.Rectangle
    {
        var result: #returntype = .position
        var p = .parent
        var ignoresParent       = .wndFlags.has(.NoScroll)
        while p
        {
            result.x += p.position.x
            result.y += p.position.y
            if not ignoresParent
            {
                result.x -= p.scrollPos.x
                result.y -= p.scrollPos.y
            }

            ignoresParent = p.wndFlags.has(.NoScroll)
            p = p.parent
        }

        return result
    }

    // Returns this window's rectangle relative to `wnd`, or to the root when `null`.
    mtd const rectRelativeTo(wnd: maybe *Wnd)->Math.Rectangle
    {
        var result: #returntype = .position
        var p = .parent
        while p and p != wnd
        {
            result.x += p.position.x
            result.y += p.position.y
            p        = p.parent
        }

        return result
    }

    // Updates selected outer margins; `Swag.F32.Inf` leaves an edge unchanged.
    mtd setMargin(left: f32 = Swag.F32.Inf, top: f32 = Swag.F32.Inf, right: f32 = Swag.F32.Inf, bottom: f32 = Swag.F32.Inf)
    {
        with me.margin
        {
            if left != Swag.F32.Inf
            {
                .x = left
            }

            if top != Swag.F32.Inf
            {
                .y = top
            }

            if right != Swag.F32.Inf
            {
                .z = right
            }

            if bottom != Swag.F32.Inf
            {
                .w = bottom
            }
        }

        .parent?.sendResizeEvent()
        .invalidateLayout()
    }

    // Replaces all four margins with `value`.
    mtd setAllMargins(value: f32)->void => .setMargin(value, value, value, value)

    // Replaces the left, top, right, and bottom margins from `value`.
    mtd setAllMargins(value: Math.Vector4)->void => .setMargin(value.x, value.y, value.z, value.w)

    // Updates selected inner paddings; `Swag.F32.Inf` leaves an edge unchanged.
    mtd setPadding(left: f32 = Swag.F32.Inf, top: f32 = Swag.F32.Inf, right: f32 = Swag.F32.Inf, bottom: f32 = Swag.F32.Inf)
    {
        with me.padding
        {
            if left != Swag.F32.Inf
            {
                .x = left
            }

            if top != Swag.F32.Inf
            {
                .y = top
            }

            if right != Swag.F32.Inf
            {
                .z = right
            }

            if bottom != Swag.F32.Inf
            {
                .w = bottom
            }
        }

        .sendResizeEvent()
        .invalidateLayout()
    }

    // Replaces all four paddings with `value`.
    mtd setAllPaddings(value: f32)->void => .setPadding(value, value, value, value)

    // Replaces the left, top, right, and bottom paddings from `value`.
    mtd setAllPaddings(value: Math.Vector4)->void => .setPadding(value.x, value.y, value.z, value.w)

    // Removes a child from this window's child list without destroying it.
    //
    // The caller keeps ownership of `child`. A focused child hands the keyboard on before it
    // leaves the surface. Returns whether the child was in the list.
    mtd detachChild(child: *Wnd)->bool => .detachChildImpl(child, false)

    private mtd detachChildImpl(child: *Wnd, keepFocus: bool)->bool
    {
        var idx = Slice.findLinear(.children.toSlice(), child)
        if idx == Swag.U64.Max
        {
            return false
        }

        if not keepFocus
        {
            child.releaseFocus()
            idx = Slice.findLinear(.children.toSlice(), child)
            if idx == Swag.U64.Max
            {
                return true
            }

            child.surface?.app.clearWndInputState(child)
        }

        // A surface laid out and painted whole since the child started to go keeps nothing of it.
        let srfn    = .surface
        let cleared = child.isPendingDestroy and srfn and srfn.completePaints != child.hiddenAtPaint

        .children.removeAtOrdered(idx)
        child.parent = null
        child.assignSurface(null)
        if not cleared
        {
            .invalidateLayout()
            .invalidate()
        }

        return true
    }

    // Moves the last `count` children to `index`, keeping their relative order.
    //
    // Children built by appending can be placed at their final position in one step.
    mtd moveLastChildrenTo(index: u64, count: u64)
        where ends .children
    {
        Swag.assert(count <= .children.count)
        Swag.assert(index + count <= .children.count)

        for i in count
        {
            .children.insertAt(index + i, .children[.children.count - count + i])
        }

        .children.truncate(.children.count - count)
    }

    // Moves this window before all siblings so it is painted behind them.
    mtd sendToBack()
        where ends any Wnd.children
    {
        let parent = unwrap .parent
        if parent.children.front() == me
        {
            return
        }

        let idx = Slice.findLinear(parent.children.toSlice(), me)
        Swag.assert(idx != Swag.U64.Max)

        parent.children.removeAtOrdered(idx)
        parent.children.insertAt(0, me)
    }

    // Moves this window after normal siblings so it is painted in front of them.
    mtd bringToFront()
    {
        let parent = unwrap .parent
        if parent.children.back() == me
        {
            return
        }

        let idx = Slice.findLinear(parent.children.toSlice(), me)
        Swag.assert(idx != Swag.U64.Max)

        // Put the window at the back, or just before the first topmost window
        var idxToReplace = parent.children.count - 1
        if not .wndFlags.has(.TopMost)
        {
            let firstTopMost = parent.firstTopMostIndex()
            if firstTopMost != Swag.U64.Max
            {
                idxToReplace = firstTopMost - 1
            }
        }

        if idx == idxToReplace
        {
            return
        }

        Swag.assert(parent.children.buffer != null)
        swap(parent.children.buffer + idx, parent.children.buffer + idxToReplace)
    }

    // Moves and resizes the window, in logical units relative to the parent client origin.
    //
    // With `computeLayout`, the size also becomes [[Gui.Wnd.preferredSize]] and the children
    // are arranged again. A layout container passes false to place a child without rewriting
    // what that child prefers.
    mtd setPosition(rect: Math.Rectangle, computeLayout = true)
    {
        .move(rect.x, rect.y)
        .resize(rect.width, rect.height, computeLayout)
    }

    // Moves and resizes the window from separate coordinates.
    mtd setPosition(x, y, w, h: f32, computeLayout = true)
    {
        .move(x, y)
        .resize(w, h, computeLayout)
    }

    // Moves the window to `x`, `y` in parent coordinates, rounded to whole logical units.
    mtd move(x, y: f32)
    {
        // The stored position is rounded, so the request is compared once rounded too: a
        // fractional position that rounds to where the window stands moves nothing.
        let newX = Math.round(x)
        let newY = Math.round(y)
        if .position.x == newX and .position.y == newY
        {
            return
        }

        var evt = MoveEvent{}
        evt.oldPos  = Math.Point{.position.x, .position.y}
        .position.x = newX
        .position.y = newY
        .sendEvent(ref evt)
    }

    // Returns the width of a band docked left or right, measured when none was authored.
    //
    // `preferredSize` holds what the author asked for when the window was created and no
    // layout pass ever rewrites it, so it stays the authority across resizes and language
    // switches. Reading `position` instead would freeze the band on its first measured
    // width, and a longer caption would never widen it again.
    private mtd dockedWidth(pos: Math.Rectangle, client: Math.Rectangle)->f32
    {
        if .preferredSize.x > 0
        {
            return pos.width
        }

        return Math.max(.measure(Math.Point{client.width, pos.height}).preferred.x, 0)
    }

    // Returns the height of a band docked top or bottom, measured when none was authored.
    //
    // The band already carries its final width here, so wrapped text answers for the
    // width it will really be drawn at. The authored size is read from `preferredSize`
    // for the same reason as the horizontal case above.
    private mtd dockedHeight(pos: Math.Rectangle, client: Math.Rectangle)->f32
    {
        if .preferredSize.y > 0
        {
            return pos.height
        }

        return Math.max(.measure(Math.Point{pos.width, client.height}).preferred.y, 0)
    }

    private mtd clampSize(pos: *Math.Rectangle)
    {
        if .minSize.x > 0
        {
            pos.width = Math.max(pos.width, .minSize.x)
        }

        if .minSize.y > 0
        {
            pos.height = Math.max(pos.height, .minSize.y)
        }

        if .maxSize.x > 0
        {
            pos.width = Math.min(pos.width, .maxSize.x)
        }

        if .maxSize.y > 0
        {
            pos.height = Math.min(pos.height, .maxSize.y)
        }
    }

    // Resizes the window, rounded to whole logical units and clamped to its size limits.
    //
    // With `computeLayout`, the size also becomes [[Gui.Wnd.preferredSize]] and the children
    // are arranged again when the size changed.
    mtd resize(width, height: f32, computeLayout = true)
    {
        var pos = Math.Rectangle{0, 0, Math.round(width), Math.round(height)}
        .clampSize(ref pos)

        if computeLayout and .preferredSize != (Math.Point{pos.width, pos.height})
        {
            .preferredSize = Math.Point{pos.width, pos.height}
            .invalidateLayout()
        }

        if .position.width == pos.width and .position.height == pos.height
        {
            return
        }

        var evt = ResizeEvent{}
        evt.oldSize      = Math.Point{.position.width, .position.height}
        .position.width  = pos.width
        .position.height = pos.height

        .sendEvent(ref evt)

        if computeLayout
        {
            .applyLayout(evt.oldSize)
        }
    }

    // Places the children by their anchor and dock styles, then lays out each visible child.
    mtd applyLayout()
    {
        .applyLayout(Math.Point{.position.width, .position.height})
    }

    // Places the children after a resize from `oldSize`.
    //
    // Anchored children keep their distance to the right and bottom edges, or grow with the
    // window, by the difference between `oldSize` and the current size.
    mtd applyLayout(oldSize: Math.Point)
    {
        if .children.isEmpty()
        {
            return
        }

        var clientRect = .paddedClientRect()

        var centerLayout: Array!{*Wnd}
        var oldSizes:     Array!{Math.Point}
        oldSizes.reserve(.children.count)

        for c in .children
        {
            if c.anchorStyle == .None
            {
                continue
            }

            var pos = c.position
            if c.anchorStyle & .Right and oldSize.x > 0
            {
                let oldM = oldSize.x - c.position.x
                pos.x = .position.width - oldM
            }

            if c.anchorStyle & .Bottom and oldSize.y > 0
            {
                let oldM = oldSize.y - c.position.y
                pos.y = .position.height - oldM
            }

            if c.anchorStyle & .Width and oldSize.x > 0
            {
                pos.width += .position.width - oldSize.x
            }

            if c.anchorStyle & .Height and oldSize.y > 0
            {
                pos.height += .position.height - oldSize.y
            }

            c.setPosition(pos, false)
        }

        for c in .children
        {
            oldSizes.add(Math.Point{c.position.width, c.position.height})
            if not c.isLocallyVisible()
            {
                continue
            }

            switch c.dockStyle
            {
            case .Left:
                var pos = c.position
                pos.x = clientRect.x + c.margin.x
                pos.y = clientRect.y + c.margin.y
                pos.setBottom(clientRect.bottom() - c.margin.w)
                if c.maxSize.y > 0 and c.maxSize.y < pos.height and not (c.anchorStyle & .Bottom)
                {
                    pos.y = clientRect.vertCenter() - c.maxSize.y * 0.5
                }

                pos.width = c.dockedWidth(pos, clientRect)
                c.setPosition(pos, false)
                let diff = c.margin.x + pos.width + c.margin.z
                clientRect.width -= diff
                clientRect.x     += diff

            case .Right:
                var pos = c.position
                pos.y = clientRect.y + c.margin.y
                pos.setBottom(clientRect.bottom() - c.margin.w)
                if c.maxSize.y > 0 and c.maxSize.y < pos.height and not (c.anchorStyle & .Bottom)
                {
                    pos.y = clientRect.vertCenter() - c.maxSize.y * 0.5
                }

                pos.width = c.dockedWidth(pos, clientRect)
                pos.x     = clientRect.right() - pos.width - c.margin.z
                c.setPosition(pos, false)
                let diff = c.margin.x + pos.width + c.margin.z
                clientRect.width -= diff

            case .Top:
                var pos = c.position
                pos.x = clientRect.x + c.margin.x
                pos.y = clientRect.y + c.margin.y
                pos.setRight(clientRect.right() - c.margin.z)
                if c.maxSize.x > 0 and c.maxSize.x < pos.width and not (c.anchorStyle & .Right)
                {
                    pos.x = clientRect.horzCenter() - c.maxSize.x * 0.5
                }

                pos.height = c.dockedHeight(pos, clientRect)
                c.setPosition(pos, false)
                let diff = c.margin.y + pos.height + c.margin.w
                clientRect.y      += diff
                clientRect.height -= diff

            case .Bottom:
                var pos = c.position
                pos.x = clientRect.x + c.margin.x
                pos.setRight(clientRect.right() - c.margin.z)
                if c.maxSize.x > 0 and c.maxSize.x < pos.width and not (c.anchorStyle & .Right)
                {
                    pos.x = clientRect.horzCenter() - c.maxSize.x * 0.5
                }

                pos.height = c.dockedHeight(pos, clientRect)
                pos.y      = clientRect.bottom() - c.margin.w - pos.height
                c.setPosition(pos, false)
                let diff = c.margin.w + pos.height + c.margin.y
                clientRect.height -= diff

            case .Center, .CenterKeepSizeVert:
                centerLayout.add(c)

            case .None, .Float:
                break
            }
        }

        for c in centerLayout
        {
            var pos = clientRect

            // Fill the remaining room horizontally, but keep vertical size and center
            if c.dockStyle == .CenterKeepSizeVert
            {
                pos.y      = pos.vertCenter() - c.position.height * 0.5
                pos.height = c.position.height
            }
            // Fill the remaining room
            else
            {
                pos.applyPadding(c.margin)
            }

            c.setPosition(pos, false)
        }

        // A floating child places itself once its docked siblings have their room.
        for c in .children where c.dockStyle == .Float and c.isLocallyVisible()
        {
            c.itf.onLayout()
        }

        for c, i in .children
        {
            if not c.isVisible()
            {
                continue
            }

            c.applyLayout(oldSizes[i])
        }
    }

    // Returns the topmost window of this subtree at `x`, `y` in parent coordinates.
    //
    // The result is this window when no child is there, and `null` when the position is outside
    // it. Hidden and disabled children are skipped unless `includeHidden` or `includeDisabled`
    // asks for them.
    mtd windowAt(x, y: f32, includeDisabled = false, includeHidden = false)->maybe *Wnd
    {
        if not .position.contains(x, y)
        {
            return null
        }

        // The last child is painted last, so it is the one on top.
        for i in reversed(.children.count)
        {
            let c = .children[i]
            if c.wndFlags.has(.Hidden) and not includeHidden
            {
                continue
            }

            if c.wndFlags.has(.Disabled) and not includeDisabled
            {
                continue
            }

            var pt = Math.Point{x - .position.x, y - .position.y}
            if not c.wndFlags.has(.NoScroll)
            {
                pt += .scrollPos
            }

            let res = c.windowAt(pt.x, pt.y, includeDisabled, includeHidden)
            if res
            {
                return res
            }
        }

        return me
    }

    // Reports whether `child` is a structural descendant of this window.
    mtd isAncestorOf(child: maybe *Wnd)->bool
    {
        if not child
        {
            return false
        }

        var p = child.parent
        while p
        {
            if p == me
            {
                return true
            }

            p = p.parent
        }

        return false
    }

    // Reports whether `child` reaches this window through owner-or-parent routing.
    mtd isOwnerOf(child: maybe *Wnd)->bool
    {
        if not child
        {
            return false
        }

        var p = child.ownerOrParent()
        while p
        {
            if p == me
            {
                return true
            }

            p = p.ownerOrParent()
        }

        return false
    }

    // Returns the first descendant whose identifier is `childId`, searched depth first, or `null`.
    mtd childById(childId: string)->maybe *Wnd
    {
        for c in .children
        {
            if c.id == childId
            {
                return c
            }

            let res = c.childById(childId)
            if res
            {
                return res
            }
        }

        return null
    }

    // Returns the nearest ancestor whose identifier is `parentId`, or `null`.
    mtd ancestorById(parentId: string)->maybe *Wnd
    {
        var p = .parent
        while p
        {
            if p.id == parentId
            {
                return p
            }

            p = p.parent
        }

        return null
    }

    // Borrows the nearest structural ancestor compatible with window type `T`, or returns `null`.
    //
    // Starts at the parent, so the result never denotes this window. The borrow remains valid
    // until that ancestor is destroyed; reparenting changes which ancestor a later lookup finds.
    mtd ancestorByType!{T}()->maybe *T
        when #type *T is *Wnd
    {
        var ancestor = .parent
        while ancestor
        {
            if ancestor is T as found
            {
                return found
            }

            ancestor = ancestor.parent
        }

        return null
    }

    // Mouse

    // Captures platform pointer input for this window.
    mtd captureMouse()
    {
        .surface!.app.captureMouse(me)
    }

    // Releases the application's current pointer capture.
    mtd releaseMouse()
    {
        .surface!.app.releaseMouse()
    }

    // Returns the window that currently owns pointer capture.
    mtd mouseCapture()->maybe *Wnd => .surface!.app.mouseCapture()

    // Keyboard

    // Returns the window the focus lands on for this one, following the delegate chain.
    //
    // A window without a delegate answers itself, so this is the window that really holds the
    // focus, rather than the one a caller happens to be holding.
    mtd focusTarget()->*Wnd
    {
        var result = me
        while result.focusDelegate
        {
            result = result.focusDelegate
        }

        return result
    }

    // Reports whether keyboard traversal stops on this window.
    mtd isFocusStop()->bool => .focusPolicy == .Tab

    // Reveals the incoming focus from the innermost scrolling viewport outwards.
    private mtd revealFocus()
    {
        var child  = me
        var parent = .parent
        while parent
        {
            if child.wndFlags.has(.NoScroll)
            {
                return
            }

            // A composed viewport exposes its ScrollWnd subobject through the type pattern.
            if parent is ScrollWnd as scroll where scroll.view == child
            {
                let visible  = child.surfaceRect()
                let target   = .surfaceRect()
                var position = scroll.scrollPosition()

                // Prefer the leading edge for a control larger than its viewport.
                if target.x < visible.x or target.width > visible.width
                {
                    position.x += target.x - visible.x
                }
                else if target.right() > visible.right()
                {
                    position.x += target.right() - visible.right()
                }

                if target.y < visible.y or target.height > visible.height
                {
                    position.y += target.y - visible.y
                }
                else if target.bottom() > visible.bottom()
                {
                    position.y += target.bottom() - visible.bottom()
                }

                scroll.setScrollPos(position)
                if .isPendingDestroy or .app().keyboardFocusWnd != me
                {
                    return
                }
            }

            child  = parent
            parent = parent.parent
        }
    }

    // Requests keyboard focus after both the old and new windows approve the transition.
    //
    // The focus goes to [[Gui.Wnd.focusTarget]], so asking a composite for the focus reaches
    // the part of it that reads the keys. A disabled window or surface cannot take focus.
    // Scrolling ancestors reveal the accepted control before it receives the focus event. Hidden
    // and detached windows ignore this request, as do windows with [[Gui.FocusPolicy.None]].
    // The request keeps an existing keyboard indicator on the same surface. An inactive
    // native surface remembers the recipient for its next activation.
    mtd setFocus()
    {
        discard .requestFocus(.Programmatic)
    }

    // Gives a focusless surface's root view the keyboard when no traversal stop exists.
    internal mtd setSurfaceFallbackFocus()
    {
        discard .requestFocus(.Programmatic, allowNone: true)
    }

    private mtd canReceiveFocus(surface: *Surface, allowNone: bool)->bool
    {
        if .surface != surface or surface.isDisabled or (not allowNone and .focusPolicy == .None)
        {
            return false
        }

        var wnd: maybe *Wnd = me
        while wnd
        {
            if wnd.isPendingDestroy or
               wnd.releasingFocus or
               not wnd.isLocallyVisible() or
               not wnd.isLocallyEnabled()
            {
                return false
            }

            wnd = wnd.parent
        }

        return true
    }

    internal mtd requestFocus(reason: FocusReason, allowNone = false)->bool => .tryFocus(reason, allowNone) == .Accepted

    private mtd tryFocus(reason: FocusReason, allowNone: bool)->FocusTransfer
    {
        let srfn = .surface
        if not srfn or not .canReceiveFocus(srfn, allowNone)
        {
            return .RejectedTarget
        }

        let target = .focusTarget()
        if target != me
        {
            if target.surface != srfn
            {
                return .RejectedTarget
            }

            return target.tryFocus(reason, allowNone)
        }

        let app          = srfn.app
        let last         = app.keyboardFocusWnd
        let lastSurface  = last?.surface
        let pointerEpoch = app.pointerFocusEpoch

        if app.usesNativeWindows() and app.nativeFocusSurface != srfn
        {
            if reason == .Programmatic or reason == .Pointer
            {
                srfn.noteFocus(me, reason, allowNone)
            }

            return .Cancelled
        }

        if last == me
        {
            if reason == .Pointer or reason == .Navigation
            {
                app.setFocusVisible(reason == .Navigation)
                srfn.noteFocus(me, reason, allowNone)
            }

            return .Accepted
        }

        // A callback can choose a different recipient or mutate the tree during either query.
        let revision = app.focusRevision
        if last and lastSurface
        {
            var evt = FocusEvent{kind: FocusEvent.Kind.CanLose, other: me}
            last.sendEvent(ref evt)
            if app.focusRevision != revision
            {
                return app.keyboardFocusWnd == me ? .Accepted : .Cancelled
            }

            if not evt.canChangeFocus
            {
                return .Cancelled
            }

            if not .canReceiveFocus(srfn, allowNone)
            {
                return .RejectedTarget
            }
        }

        var query = FocusEvent{kind: FocusEvent.Kind.CanGain, other: last}
        .sendEvent(ref query)
        if app.focusRevision != revision
        {
            return app.keyboardFocusWnd == me ? .Accepted : .Cancelled
        }

        if not query.canChangeFocus or not .canReceiveFocus(srfn, allowNone)
        {
            return .RejectedTarget
        }

        if app.usesNativeWindows() and app.nativeFocusSurface != srfn
        {
            return .Cancelled
        }

        // A query can run another input loop. Compute the indicator from the latest gesture.
        var visible: bool
        switch reason
        {
        case .Navigation:        visible = pointerEpoch == app.pointerFocusEpoch
        case .Programmatic:      visible = lastSurface == srfn and app.focusVisible
        case .Pointer, .Restore: break
        }

        // Publish the new owner before Lost callbacks run. A callback can destroy the old
        // focused subtree; its releaseFocus must then see that the keyboard has already left it,
        // instead of recursively starting a second transition through a tree being dismantled.
        app.updateKeyboardFocus(me, visible)
        srfn.noteFocus(me, reason, allowNone)
        let committed = app.focusRevision

        if last and last.surface
        {
            last.invalidateFocusDecoration()
            var evt = FocusEvent{kind: FocusEvent.Kind.Lost, other: me}
            last.sendEvent(ref evt)
            if last.surface
            {
                last.ownerNotifyEvent(.ChildFocusChanged)
            }
        }

        // The Lost callback is allowed to destroy the incoming control or deliberately move the
        // focus elsewhere. In either case that nested operation owns the resulting state.
        if app.focusRevision != committed or not .canReceiveFocus(srfn, allowNone)
        {
            return app.keyboardFocusWnd == me ? .Accepted : .Cancelled
        }

        .revealFocus()
        if app.focusRevision != committed or not .canReceiveFocus(srfn, allowNone)
        {
            return app.keyboardFocusWnd == me ? .Accepted : .Cancelled
        }

        var evt = FocusEvent{kind: FocusEvent.Kind.Gained, other: last}
        .sendEvent(ref evt)
        .invalidateFocusDecoration()

        // The dominant action of a surface is drawn on whichever action the keyboard would run,
        // so the button that carries it when the keyboard is elsewhere repaints on every move.
        // Both surfaces are told: the focus can cross from one to the other.
        if lastSurface
        {
            lastSurface.defaultButton?.invalidate()
        }

        srfn.defaultButton?.invalidate()

        if app.focusRevision == committed and .surface == srfn
        {
            .ownerNotifyEvent(.ChildFocusChanged)
        }

        return app.keyboardFocusWnd == me ? .Accepted : .Cancelled
    }

    // Returns the window holding the application's keyboard focus, or `null`.
    //
    // The focus may stand on another surface of the same application. A detached window answers
    // `null`.
    mtd focusedWindow()->maybe *Wnd
    {
        let surface = .surface
        if not surface
        {
            return null
        }

        return surface.app.keyboardFocusWnd
    }

    // Reports whether this window currently owns keyboard focus.
    //
    // A composite that delegates its focus answers for its delegate, so a widget asks this
    // about itself and paints its focused state without knowing where the focus really sits.
    mtd hasFocus()->bool
    {
        let surface = .surface
        if not surface
        {
            return false
        }

        return surface.app.keyboardFocusWnd == .focusTarget()
    }

    // Reports whether a caption underlines its access key.
    internal mtd showsAccessKeys()->bool => .surface?.accessKeysVisible orelse false

    // Reports whether this window must show the keyboard focus.
    //
    // Keyboard navigation shows the ring. A pointer press hides it and clears any remembered
    // indicator from before the press. See [[Gui.Application.focusVisible]].
    mtd hasVisibleFocus()->bool
    {
        let surface = .surface
        if not surface
        {
            return false
        }

        return surface.app.focusVisible and .hasFocus()
    }

    // Reports whether the paint must draw the keyboard-focus ring on this window.
    //
    // It is [[Gui.Wnd.hasVisibleFocus]] plus the diagnostic that shows every ring of a surface at
    // once: only one control can hold the keyboard, so judging the mark against every shape a
    // palette answers for is otherwise a walk through the whole tab order, one screen at a time.
    // See [[Gui.ApplicationOptions.showFocusRings]].
    mtd showsFocusRing()->bool
    {
        let surface = .surface
        if not surface
        {
            return false
        }

        return surface.app.options.showFocusRings or .hasVisibleFocus()
    }

    // Returns the topmost structural ancestor of this window, or itself when it has no parent.
    mtd rootWnd()->*Wnd
    {
        var result = me
        while result.parent
        {
            result = result.parent
        }

        return result
    }

    // Moves the keyboard focus to the next traversal stop, and reports whether it accepted focus.
    //
    // The traversal wraps within this surface. This programmatic move can carry a ring
    // that is already visible.
    mtd focusNext(forward = true)->bool => .traverseFocus(forward, inGroup: false, reason: .Programmatic)

    // Moves the keyboard focus inside its own group, and reports whether it accepted focus.
    //
    // The parent supplies the group through [[Gui.Wnd.arrowNavigation]].
    mtd focusNextInGroup(forward = true)->bool => .traverseFocus(forward, inGroup: true, reason: .Programmatic)

    internal mtd traverseFocus(forward, inGroup: bool, reason: FocusReason)->bool
    {
        let order  = FocusOrder.around(me)
        let origin = order.indexOf(me)
        var from   = me
        for _ in order.stops.count
        {
            let next = inGroup ? order.nextInGroup(from, forward) : order.next(from, forward)
            if not next or (from != me and order.indexOf(next) == origin)
            {
                return false
            }

            switch #complete next.tryFocus(reason, false)
            {
            case .Accepted:       return true
            case .Cancelled:      return false
            case .RejectedTarget: from = next
            }
        }

        return false
    }

    // Gives the keyboard focus to the first traversal stop of this window's tree.
    //
    // Call it once a surface is fully built, so it opens ready for the keyboard: a form the user
    // can start typing into, a dialog that answers Tab from its first field. A focus that already
    // stands somewhere inside this tree is left where it is — the caller placed it on purpose —
    // and a tree with no stop at all keeps none.
    //
    // `preferred` is the stop to open on when the reading order is not what the surface means by
    // "start here": a box whose answer is a default action opens on that action, so the first
    // Enter presses what the box says it will and not what happens to read first. It is ignored
    // when it is not a stop of this tree.
    mtd setInitialFocus(preferred: maybe *Wnd = null)
    {
        let focus = .focusedWindow()
        if focus and focus.focusPolicy != .None and FocusOrder.contains(me, focus)
        {
            return
        }

        let order = FocusOrder.collect(me)
        if preferred and FocusOrder.contains(me, preferred) and order.indexOf(preferred) >= 0
        {
            preferred.setFocus()
            return
        }

        order.first()?.setFocus()
    }

    // Moves the keyboard focus out of this subtree before it stops accepting input.
    //
    // Hiding or disabling the window that owns the focus must not leave the keyboard pointed at
    // something the user can no longer act on. A temporary pointer focus is cleared. Keyboard
    // traversal continues at the first available stop that follows this subtree, wrapping around.
    // Called before the state changes, while the subtree still has a position in the order.
    internal mtd releaseFocus()
    {
        let focus = .focusedWindow()
        if not focus or .releasingFocus
        {
            return
        }

        if focus != me and not .isAncestorOf(focus)
        {
            return
        }

        .releasingFocus = true
        defer me.releasingFocus = false

        let surface = focus.surface
        if surface and
           surface.focusWnd == focus and
           surface.savedFocusReason == .Pointer and
           not surface.app.focusVisible
        {
            surface.clearFocus()
            return
        }

        let order = FocusOrder.around(me)
        let count = cast(s64, order.stops.count)

        // Resume after the last stop this subtree owns, so a whole form going down hands the
        // keyboard to what follows the form rather than to the top of the surface.
        var from = order.indexOf(me)
        for stop, index in order.stops where stop == me or .isAncestorOf(stop)
        {
            from = cast(s64, index)
        }

        for var step = 0_s64; step < count; step += 1
        {
            let candidate = order.stops[cast(u64, ((from + 1 + step) % count))]
            if candidate == me or .isAncestorOf(candidate)
            {
                continue
            }

            discard candidate.requestFocus(.Programmatic)
            if .focusedWindow() != focus
            {
                return
            }
        }

        focus.surface?.loseKeyboardFocus()
    }

    // Sends one synthetic key press to this window, and reports whether it was consumed.
    //
    // This is how a control is pressed without the focus being on it, the way Enter presses the
    // default button of a surface while the keyboard is still in a field.
    internal mtd sendKeyPress(key: Input.Key, modifiers = Input.KeyModifiers.None)->bool
    {
        var evt = KeyEvent{kind: .Pressed}
        evt.key       = key
        evt.modifiers = modifiers
        .sendEvent(ref evt)
        return evt.accepted
    }

    // Registers or replaces a keyboard shortcut on this routing node.
    mtd registerKeyShortcut(modifiers: Input.KeyModifiers, key: Input.Key, wndId: WndId)
        where .keyShortcuts keeps wndId
        where ends .keyShortcuts
    {
        for ref c in .keyShortcuts
        {
            if c.modifiers == modifiers and c.key == key
            {
                c.id = wndId
                return
            }
        }

        .keyShortcuts.add(KeyShortcut{modifiers, key, wndId})
    }

    // Resolves a shortcut locally, then through the owner or parent chain.
    mtd keyShortcut(modifiers: Input.KeyModifiers, key: Input.Key)->maybe WndId
    {
        var overrides: [..] const ShortcutOverride = []
        if let surface = .surface
        {
            let app = surface.app
            overrides = app.shortcutOverrides.toSlice()
            for ref binding in overrides where not binding.source and binding.key == key and binding.modifiers == modifiers
            {
                let id = binding.command.toString()
                if app.isUserHotKey(id)
                {
                    continue
                }

                let state = .sendComputeCommandStateEvent(id)
                if (state.accepted or state.updatedFields.has(.Name)) and not state.hidden
                {
                    return id
                }

                var owner: maybe *Wnd = me
                while owner and not state.hidden
                {
                    for chord in owner.keyShortcuts where chord.id == id
                    {
                        return id
                    }

                    owner = owner.ownerOrParent()
                }
            }
        }

        var node: maybe *Wnd = me
        while node
        {
            for chord in node.keyShortcuts where chord.key == key and
                                                 chord.modifiers == modifiers and
                                                 not shortcutOverride(overrides, chord.id)
            {
                return chord.id
            }

            node = node.ownerOrParent()
        }

        return null
    }

    // Formats the first shortcut associated with `wndId` in the routing chain.
    //
    // Returns `fallback` when no binding or override exists. A user-cleared shortcut returns
    // an empty string, so a menu can use its original label as the fallback.
    mtd keyShortcutName(wndId: WndId, fallback: string = "")->String
    {
        var result: #returntype
        if let surface = .surface
        {
            if let binding = shortcutOverride(surface.app.shortcutOverrides.toSlice(), wndId)
            {
                if binding.key != .None
                {
                    return Input.formatKeyShortcut(binding.modifiers, binding.key)
                }

                return result
            }
        }

        for c in .keyShortcuts
        {
            if c.id == wndId
            {
                result = Input.formatKeyShortcut(c.modifiers, c.key)
                return result
            }
        }

        let p = .ownerOrParent()
        if p
        {
            return p.keyShortcutName(wndId, fallback)
        }

        result = fallback
        return result
    }

    // Events

    // Creates a repeating timer that sends [[Gui.TimerEvent]] values to this window.
    //
    // See [[Gui.Application.addTimer]] for ownership.
    mtd addTimer(time: Time.Duration)->*Timer
        where ends any Application.timers => .app().addTimer(time, me)

    // Removes a timer previously created for this window.
    mtd removeTimer(timer: *Timer)
        where ends any Application.timersToDelete
    {
        let app = .app()
        if app.ownsTimer(timer) and timer.target == me
        {
            app.removeTimer(timer)
        }
    }

    // Removes the timer `timer` holds, if any, and clears it.
    //
    // A window that may stop a timer early keeps it in a nullable field. This releases the timer
    // and forgets it in one step, so the field never names a timer that no longer runs. It is safe
    // after the destruction of the window has already retired its timers.
    mtd stopTimer(timer: *maybe *Timer)
        where ends any Application.timersToDelete
    {
        if let running = deref timer
        {
            .removeTimer(running)
            deref timer = null
        }
    }

    // Posts a request to leave the application's event loop.
    mtd postQuitEvent()
        where ends any Application.postedEvents
    {
        .surface!.app.postQuitEvent()
    }

    // Queues `evt` for delivery to this window during the next frame.
    //
    // Allocate the event with [[Gui.Event.create]]: the queue owns it and releases it after
    // dispatch.
    mtd postEvent(evt: IEvent)
        where evt keeps me
        where me keeps evt
        where ends any Application.postedEvents
    {
        let srfn = unwrap .surface
        let ptr  = assume cast (*Event, evt)
        ptr.target = me
        srfn.app.postEvent(evt)
    }

    // Returns a notification for [[Swag.Task.submit]] that posts a [[Gui.TaskEvent]] naming `task`
    // to this window once the task has finished.
    //
    // The application tracks this one-shot notification until it runs. Create a fresh one for
    // each submission, then pass it to the task's `notify` parameter or call it exactly once
    // before the application is destroyed.
    //
    // The notification runs on the thread that finished the task and reads nothing from this
    // window there. The event reaches [[Gui.IWnd.onTaskEvent]] on the GUI thread during a later
    // frame, and is dropped once the window's destruction has completed. The window must be on a
    // surface.
    mtd taskNotifier(task: *const Swag.TaskState)->(func||())
        where result from me or task
    {
        let app = .surface!.app
        let id  = app.addTaskTarget(me)
        discard app.pendingTaskNotifications.add(1)
        return func|app, id, task|()
        {
            defer discard app.pendingTaskNotifications.sub(1)
            app.postTaskEvent(id, task)
        }
    }

    // Queues a repaint of this window for the next frame.
    mtd postInvalidateEvent()
        where ends any Application.postedEvents
    {
        let evt = Event.create!{InvalidateEvent}()
        .postEvent(evt)
    }

    // Delivers `evt` to this window immediately, through the owner and parent routing chain.
    mtd sendEvent(evt: IEvent)
        where evt keeps me
    {
        let srfn = unwrap .surface
        let ptr  = assume cast (*Event, evt)
        ptr.target = me
        srfn.app.sendEvent(evt)
    }

    // Sends a [[Gui.StateEvent]] of `kind` to this window.
    mtd sendStateEvent(kind: StateEvent.Kind)
    {
        var evt = StateEvent{kind: kind}
        .sendEvent(ref evt)
    }

    // Sends a `Hide` state event to this window and to every locally visible descendant.
    mtd sendHideStateEvent()
    {
        .sendStateEvent(.Hide)
        for c in .children
        {
            if c.isLocallyVisible()
            {
                c.sendHideStateEvent()
            }
        }
    }

    // Sends a `Disable` state event to this window and to every locally visible descendant.
    mtd sendDisableStateEvent()
    {
        .sendStateEvent(.Disable)
        for c in .children
        {
            if c.isLocallyVisible()
            {
                c.sendDisableStateEvent()
            }
        }
    }

    // Sends a [[Gui.ResizeEvent]] for the current size, so the window lays itself out again.
    mtd sendResizeEvent()
    {
        var evt = ResizeEvent{}
        evt.oldSize.x = .position.width
        evt.oldSize.y = .position.height
        .sendEvent(ref evt)
    }

    // Queues a [[Gui.ResizeEvent]] for the current size, delivered during the next frame.
    mtd postResizeEvent()
        where ends any Application.postedEvents
    {
        let evt = Event.create!{ResizeEvent}()
        evt.oldSize.x = .position.width
        evt.oldSize.y = .position.height
        .postEvent(evt)
    }

    // Sends the [[Gui.CreateEvent]] of this window; later calls do nothing.
    mtd sendCreateEvent()
    {
        if .createEventDone
        {
            return
        }

        .createEventDone = true
        var evt = CreateEvent{}
        .sendEvent(ref evt)
    }

    // Queues a copy of the command and its argument tokens from this window for the next frame.
    //
    // A `null` identifier posts nothing.
    mtd postCommandEvent(cmdId: maybe WndId, arguments: [..] const string)
        where ends any Application.postedEvents
    {
        if cmdId == null
        {
            return
        }

        let safeCmdId = cmdId orelse ""
        let evt       = Event.create!{CommandEvent}()
        evt.id     = safeCmdId
        evt.source = me
        evt.setArguments(arguments)
        .postEvent(evt)
    }

    // Queues `cmdId` with the arguments `values` names, for the next frame. See
    // [[Gui.Wnd.sendCommand]].
    mtd postCommand!{T, V}(cmdId: maybe WndId, values: V)
    {
        let tokens = Commands.arguments!{T}(values)
        let views  = CommandLine.argumentViews(tokens.toSlice())
        .postCommandEvent(cmdId, views.toSlice())
    }

    // Queues a command with an optional single positional argument.
    mtd postCommandEvent(cmdId: maybe WndId, argument: string = "")
        where ends any Application.postedEvents
    {
        let arguments = [argument]
        .postCommandEvent(cmdId, arguments[until (argument.count ? 1 : 0)])
    }

    // Invokes the local hook, then dispatches the event unless the hook consumes it.
    mtd processEvent(evt: IEvent)
    {
        var eat = false
        if .hookOnEvent
        {
            eat = .hookOnEvent(me, evt)
        }

        if not eat
        {
            .itf.onEvent(evt)
        }
    }

    // Sends a [[Gui.NotifyEvent]] of `kind` to this window.
    mtd notifyEvent(kind: NotifyEvent.Kind)
    {
        var ntfy = NotifyEvent{}
        ntfy.kind = kind
        .sendEvent(ref ntfy)
    }

    // Sends a [[Gui.NotifyEvent]] of `kind` to the owner of this window, or to its parent.
    mtd ownerNotifyEvent(kind: NotifyEvent.Kind)
    {
        let p = .ownerOrParent()
        if not p
        {
            return
        }

        p.notifyEvent(kind)
    }

    // Commands

    // Computes and applies the command state of this window, or of its children when it declines.
    //
    // A window whose compute pass answers for its own identifier applies the result to itself
    // and stops there; otherwise the pass descends to every child.
    mtd updateCommandState()
    {
        var evtState = .sendComputeCommandStateEvent(.id)
        if evtState.accepted
        {
            evtState.kind = .Apply
            .sendEvent(ref evtState)
            return
        }

        for c in .children
        {
            c.updateCommandState()
        }
    }

    // Computes and returns the presentation state of `cmdId`, including its resolved shortcut.
    //
    // A `null` identifier returns an empty state.
    mtd sendComputeCommandStateEvent(cmdId: maybe WndId)->CommandStateEvent
        where result from me or cmdId
    {
        if cmdId == null
        {
            return {}
        }

        var evtState: #returntype

        // Ask the event chain for the command's current state.
        evtState.kind   = .Compute
        evtState.id     = cmdId
        evtState.source = me
        .sendEvent(ref evtState)

        // Add the first shortcut found in the local or application routing chain.
        var sk = .keyShortcutName(cmdId)
        if sk.isEmpty()
        {
            sk = .app().hotKeyShortcutName(cmdId)
        }

        if not sk.isEmpty() or shortcutOverride(.app().shortcutOverrides.toSlice(), cmdId)
        {
            evtState.updatedFields.add(.Shortcut)
            evtState.shortcut = sk
        }

        return evtState
    }

    // Names this window in a tooltip, with the keyboard shortcut that does the same.
    //
    // Never write the shortcut in `text`: the tooltip draws it with [[Gui.paintKeyCaps]].
    mtd setToolTip(text: string, shortcut: string = "")
        where ends .toolTipHints
        where ends .toolTip
        where ends .toolTipShortcut
    {
        .toolTip         = text
        .toolTipShortcut = shortcut
        .toolTipHints.clear()
    }

    // Teaches the keys `key` under the words of the tooltip, followed by `text`, what they do.
    // Call it after [[Gui.Wnd.setToolTip]], which forgets the hints of the previous words.
    mtd addToolTipHint(key, text: string)
        where ends .toolTipHints
    {
        .toolTipHints.add(HintLineItem{key, text})
    }

    // Sends `cmdId` and its argument tokens to this window when its computed state permits execution.
    //
    // A `null` identifier sends nothing.
    mtd sendCommandEvent(cmdId: maybe WndId, arguments: [..] const string)
    {
        if cmdId == null
        {
            return
        }

        var evtState: CommandStateEvent
        evtState.kind = .Compute
        evtState.id   = cmdId
        .sendEvent(ref evtState)

        if not evtState.updatedFields.has(.Disabled) or not evtState.disabled
        {
            var evtc = CommandEvent{id: cmdId}
            evtc.setArguments(arguments)
            .sendEvent(ref evtc)
        }
    }

    // Sends `cmdId` with the arguments `values` names, when its computed state permits execution.
    //
    // `T` is the struct the command reads its arguments into. Pass a struct literal with the
    // arguments to give: a name `T` does not declare fails to compile. See
    // [[Core.Commands.arguments]].
    //
    // ```swag
    // view.sendCommand!{SelectOptions}("scope.trace.select", {track: 3, reveal: true})
    // ```
    mtd sendCommand!{T, V}(cmdId: maybe WndId, values: V)
    {
        let tokens = Commands.arguments!{T}(values)
        let views  = CommandLine.argumentViews(tokens.toSlice())
        .sendCommandEvent(cmdId, views.toSlice())
    }

    // Sends a command with an optional single positional argument.
    mtd sendCommandEvent(cmdId: maybe WndId, argument: string = "")
    {
        let arguments = [argument]
        .sendCommandEvent(cmdId, arguments[until (argument.count ? 1 : 0)])
    }

    // Actions

    // Registers the stateless action type `T`, which implements [[Gui.IActionUI]], on this window.
    mtd registerAction!{T}()
        where ends .actions
    {
        .actions.add(Swag.makeInterface(null, #typeof(T), IActionUI))
    }

    private mtd updateAction(evt: *CommandStateEvent)->bool
    {
        var cxt = ActionContext{me, evt.id orelse ""}

        for act in .actions
        {
            if act.accept(cxt)
            {
                evt.accepted = true
                if act.update(cxt, evt)
                {
                    return true
                }
            }
        }

        return false
    }

    private mtd executeAction(evt: *CommandEvent)->bool
    {
        let arguments = CommandLine.argumentViews(evt.arguments.toSlice())
        let cxt       = ActionContext{me, evt.id orelse "", arguments.toSlice()}

        for act in .actions
        {
            if act.accept(cxt)
            {
                evt.accepted = true
                if act.execute(cxt)
                {
                    return true
                }
            }
        }

        return false
    }

    // Serialization

    // Offers persistent-state serialization to this window, then recursively to children if declined.
    mtd serializeState(ser: *Serialization.Serializer) fail
    {
        var evt = SerializeStateEvent{base: {target: me}, serializer: ser}
        .processEvent(ref evt)

        if not evt.accepted
        {
            for c in .children
            {
                try c.serializeState(ser)
            }
        }
    }
}
