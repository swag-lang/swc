#global public

using Core

// Marker interface implemented by every GUI event.
interface IEvent {}

// Common routing state embedded by every GUI event.
#[Swag.DynCast]
struct Event
{
    public
    {
        #[Swag.View]
        target:   maybe *Wnd     // Current routing target; changes while an event bubbles.
        accepted: bool           // Whether propagation has been handled and must stop.
    }
}

impl Event
{
    // Allocates an event of type `T` for [[Gui.Wnd.postEvent]] or [[Gui.Application.postEvent]].
    //
    // Posting transfers the event to the queue, which releases it after dispatch.
    func create!{T}()->*T => Memory.new!{T}()
}

impl IEvent for Event {}

// Requests execution of a command identified by `id`.
//
// Posting through [[Gui.Application.postEvent]] or [[Gui.Wnd.postEvent]] copies the identifier
// into the event. Synchronous delivery borrows it from the caller. Handlers that retain only
// the identifier must copy its bytes before the event is released.
struct CommandEvent
{
    public
    {
        using base: Event              // Routing state shared by every GUI event.
        id:         WndId = ""         // Command identifier.
        #[Swag.View]
        source:     maybe *Wnd         // Window that originated the command, when known.
        arguments:  Array!{String}     // Owned argument tokens, in command-line order.
    }

    private
    {
        ownedId:     String
        ownedIdView: string = ""
    }
}

impl CommandEvent
{
    internal mtd setArguments(arguments: [..] const string)
        where ends .arguments
    {
        for argument in arguments
        {
            .arguments.add(argument)
        }
    }

    // Rebinds a copied identifier to the copy's owned storage.
    mtd opPostCopy()
    {
        .rebindOwnedId()
    }

    // Rebinds a moved identifier to its new storage.
    mtd opPostMove()
    {
        .rebindOwnedId()
    }

    internal mtd retainId()
    {
        .ownedId     = .id
        .ownedIdView = .ownedId.toString()
        .id          = .ownedIdView
    }

    private mtd rebindOwnedId()
    {
        if .ownedId.isNull()
        {
            return
        }

        // A caller can replace the public identifier after copying an event. Preserve that
        // borrowed value; only repair the view that still names this event's owned bytes.
        let usesOwnedId = .id.buffer == .ownedIdView.buffer and .id.count == .ownedIdView.count
        .ownedIdView = .ownedId.toString()
        if usesOwnedId
        {
            .id = .ownedIdView
        }
    }
}

impl IEvent for CommandEvent {}

// Carries computed presentation state for a command between handlers and presenters.
struct CommandStateEvent
{
    public
    {
        // Selects which command-state fields carry an updated value.
        #[Swag.EnumFlags]
        enum UpdatedFields
        {
            None = 0          // No flags are enabled.
            Disabled          // `disabled` contains an updated value.
            Icon              // `icon` contains an updated value.
            Shortcut          // `shortcut` contains an updated value.
            Checked           // `checked` contains an updated value.
            Name              // `name` contains an updated value.
            LongName          // `longName` contains an updated value.
            ToolTip           // `toolTip` contains an updated value.
            Hidden            // `hidden` contains an updated value.
            RenderingHint     // `renderingHint` contains an updated value.
            Reason            // `reason` contains an updated value.
        }

        // Provides presentation hints for a command.
        #[Swag.EnumFlags]
        enum RenderingHint
        {
            None = 0           // No flags are enabled.
            ExclusiveGroup     // The command belongs to a mutually exclusive group.
            Critical           // The command removes content; presenters use the theme critical ink while enabled.
        }

        // Selects whether command state is being computed or applied.
        enum Kind
        {
            Compute     // A handler must provide the command's current presentation state.
            Apply       // Computed state is being applied to command presenters.
        }

        using base: Event          // Routing state shared by every GUI event.
        kind:       Kind           // Whether state is being computed or applied.
        id:         WndId = ""     // Command identifier.
        #[Swag.View]
        source:     maybe *Wnd     // Window that requested the state, when known.

        icon:             Icon                     // Command icon when `UpdatedFields.Icon` is set.
        name:             String                   // Compact command label when `UpdatedFields.Name` is set.
        longName:         String                   // Expanded command label when `UpdatedFields.LongName` is set.
        shortcut:         String                   // Display-form shortcut when `UpdatedFields.Shortcut` is set.
        toolTip:          String                   // Explanatory tooltip when `UpdatedFields.ToolTip` is set.
        toolTipHints:     Array!{HintLineItem}     // Other keys the tooltip teaches, set with `toolTip`.
        updatedFields:    UpdatedFields            // Identifies which presentation fields contain authoritative values.
        renderingHint:    RenderingHint            // Presenter hints when `UpdatedFields.RenderingHint` is set.
        disabled:         bool                     // Disabled state when `UpdatedFields.Disabled` is set.
        checked:          bool                     // Checked state when `UpdatedFields.Checked` is set.
        hidden:           bool                     // Hidden state when `UpdatedFields.Hidden` is set.
        reason:           String                   // Why a disabled command cannot run now, in a few words, when `UpdatedFields.Reason` is set.
        help:             String                   // What the command does when invoked by name.
        argumentHelp:     String                   // The format and meaning of the command argument tokens.
        argumentRequired: bool                     // Whether invoking the command needs argument tokens.
        argumentType:     maybe typeinfo           // Struct the argument tokens are parsed into, whose options a presenter can explain and complete.
    }
}

impl IEvent for CommandStateEvent {}

// Signals that a registered timer has elapsed.
struct TimerEvent
{
    public
    {
        using base: Event      // Routing state shared by every GUI event.
        #[Swag.View]
        late timer: *Timer     // Timer that elapsed.
    }
}

impl IEvent for TimerEvent {}

// Signals that a task a window watches has finished, so its outcome can be taken without waiting.
//
// The notification returned by [[Gui.Wnd.taskNotifier]] posts it from the thread that finished
// the task. A window receives it once the submission it reports reads as done; when the task has
// been submitted again since, the event arrives without waiting for the new submission, and the
// task may then still be running.
struct TaskEvent
{
    public
    {
        using base: Event           // Routing state shared by every GUI event.
        late task:  *const void     // The task that finished, as given to [[Gui.Wnd.taskNotifier]].
        submission: u64             // The submission that finished.
    }
}

impl IEvent for TaskEvent {}

// Signals one application frame.
struct FrameEvent
{
    public
    {
        using base: Event     // Routing state shared by every GUI event.
        firstFrame: bool      // Whether this is the first frame after startup.
    }
}

impl IEvent for FrameEvent {}

// Signals creation of a window.
struct CreateEvent
{
    public using base: Event     // Routing state shared by every GUI event.
}

impl IEvent for CreateEvent {}

// Signals a window-state transition.
struct StateEvent
{
    public
    {
        // Identifies the window-state transition.
        enum Kind
        {
            // Requests first-show initialization before the surface becomes visible.
            //
            // Sent once to the surface view, the first time the surface is shown. Slow
            // first-time work belongs here — restoring state, loading content, resizing —
            // because the surface is not displayed until this returns and a first frame has
            // been rendered, so startup never shows an empty window.
            Init
            Show        // Signals transition to locally visible state.
            Hide        // Signals transition to locally hidden state.
            Disable     // Signals transition to locally disabled state.
        }

        using base: Event     // Routing state shared by every GUI event.
        kind:       Kind      // State transition being reported.
    }
}

impl IEvent for StateEvent {}

// Signals destruction of a window.
struct DestroyEvent
{
    public using base: Event     // Routing state shared by every GUI event.
}

impl IEvent for DestroyEvent {}

// Carries the context for one phase of window painting.
struct PaintEvent
{
    public
    {
        // Identifies the phase of window painting.
        enum Kind
        {
            Before      // Paint before the window's children.
            Content     // Paint the window's own content.
            After       // Paint after the window's children.
        }

        using base:        Event               // Embedded base state.
        kind:              Kind = .Content     // Painting phase.
        #[Swag.View]
        late paintContext: *PaintContext       // Active painting context.
    }
}

impl IEvent for PaintEvent {}

// Signals a window resize.
struct ResizeEvent
{
    public
    {
        using base: Event          // Routing state shared by every GUI event.
        oldSize:    Math.Point     // Size before the resize.
    }
}

impl IEvent for ResizeEvent {}

// Signals a window move.
struct MoveEvent
{
    public
    {
        using base: Event          // Routing state shared by every GUI event.
        oldPos:     Math.Point     // Position before the move.
    }
}

impl IEvent for MoveEvent {}

// Carries a key transition or character input.
struct KeyEvent
{
    public
    {
        // Identifies a keyboard transition.
        enum Kind
        {
            Pressed       // A key transitioned to the pressed state.
            Released      // A key transitioned to the released state.
            Character     // Text input produced one Unicode character.
        }

        using base: Event         // Routing state shared by every GUI event.
        kind:       Kind          // Keyboard event kind.
        modifiers:  Input.KeyModifiers = None     // Modifiers held during the event.
        key:        Input.Key     // Physical or logical key, when applicable.
        character:  rune          // Input character for `Kind.Character`.
    }
}

impl IEvent for KeyEvent {}

// Carries a mouse transition, motion, wheel delta, or cursor query.
struct MouseEvent
{
    public
    {
        // Identifies a mouse action or transition.
        enum Kind
        {
            Accept          // Queries whether this target accepts pointer routing.
            Pressed         // A mouse button transitioned to the pressed state.
            Released        // A mouse button transitioned to the released state.
            DoubleClick     // A mouse button completed a double-click gesture.
            Move            // The pointer moved.
            Enter           // The pointer entered the window.
            Leave           // The pointer left the window.
            Wheel           // The mouse wheel moved.
            SetCursor       // The target must choose the active cursor.
        }

        using base: Event                         // Routing state shared by every GUI event.
        kind:       Kind                          // Mouse event kind.
        button:     Input.MouseButton             // Button involved in the transition.
        surfacePos: Math.Point                    // Pointer position in surface coordinates.
        delta:      Math.Point                    // Motion or wheel delta for this event.
        modifiers:  Input.KeyModifiers = None     // Modifiers held during the event.
    }
}

impl IEvent for MouseEvent {}

// Requests application termination.
struct QuitEvent
{
    public
    {
        using base: Event     // Routing state shared by every GUI event.
        quitCode:   s32       // Process exit code requested by the application.
    }
}

impl IEvent for QuitEvent {}

// Carries a keyboard-focus transition or validation request.
struct FocusEvent
{
    public
    {
        // Identifies a keyboard-focus transition.
        enum Kind
        {
            Gained      // The window gained keyboard focus.
            Lost        // The window lost keyboard focus.
            CanGain     // Queries whether the window may gain keyboard focus.
            CanLose     // Queries whether the window may lose keyboard focus.
        }

        using base: Event          // Routing state shared by every GUI event.
        kind:       Kind           // Focus event kind.
        #[Swag.View]
        other:      maybe *Wnd     // Window at the other end of the focus transition.
        canChangeFocus = true      // Whether the queried focus transition is allowed.
    }
}

impl IEvent for FocusEvent {}

// Carries a portable application or notification-area event received from the host window system.
struct SysUserEvent
{
    public
    {
        // Identifies the portable source of a system user event.
        enum Kind
        {
            CustomMessage     // An application-defined message sent through [[Gui.Surface.sendCustomMessage]].
            TrayIcon          // An interaction with the surface's notification-area icon.
        }

        // Identifies an interaction with a notification-area icon.
        enum TrayAction
        {
            None            // The host interaction has no portable mapping.
            Activate        // The user activated the icon.
            ContextMenu     // The user requested the icon's context menu.
        }

        using base: Event          // Routing state shared by every GUI event.
        kind:       Kind           // Portable event source.
        messageId:  u32            // Application-defined identifier when `kind` is `CustomMessage`.
        param:      u64            // Application-defined parameter when `kind` is `CustomMessage`.
        trayAction: TrayAction     // Notification-area interaction when `kind` is `TrayIcon`.
    }
}

impl IEvent for SysUserEvent {}

// Carries a command requested by the host window system.
struct SysCommandEvent
{
    public
    {
        // Identifies a command requested by the host window system.
        enum Kind
        {
            Minimize     // Requests minimizing the host surface.
            Maximize     // Requests maximizing the host surface.
            Restore      // Requests restoring the host surface.
            Close        // Requests closing the host surface.
            User         // Carries a host-specific command not covered above.
        }

        using base: Event     // Routing state shared by every GUI event.
        kind:       Kind      // Host command being requested.
    }
}

impl IEvent for SysCommandEvent {}

// Signals a theme-style change.
struct ThemeEvent
{
    public
    {
        using base: Event                 // Routing state shared by every GUI event.
        #[Swag.View]
        late style: *ThemeStyle           // Style being updated.
        #[Swag.View]
        parent:     maybe *ThemeStyle     // Parent style inherited by `style`, when any.
    }
}

impl IEvent for ThemeEvent {}

// Requests serialization or restoration of window state.
struct SerializeStateEvent
{
    public
    {
        using base: Event     // Routing state shared by every GUI event.
        #[Swag.View]
        serializer: *Serialization.Serializer     // Serializer that defines the current read/write mode.
    }
}

impl IEvent for SerializeStateEvent {}

// Carries a semantic notification emitted by a control.
struct NotifyEvent
{
    public
    {
        using base: Event     // Routing state shared by every GUI event.

        // Identifies the semantic notification sent by a control.
        enum Kind
        {
            ChildFocusChanged         // A descendant gained or lost keyboard focus.
            ThemeChanged              // The resolved theme or inherited style changed.
            LanguageChanged           // The active language of [[Gui.strings]] changed; text set at construction must be refreshed.
            PressedElsewhere          // A press outside the application's windows, including on the system's window move or resize area; sent to global hooks only.
            KeyboardLayoutChanged     // The system's active keyboard layout or keymap changed.
            ShortcutsChanged          // The configured shortcuts or available system registrations changed.
        }

        kind: Kind           // Notification kind.
        #[Swag.View]
        from: maybe *Wnd     // Control that originated the notification; the framework's own notifications leave it `null`.
    }
}

impl IEvent for NotifyEvent {}

// Requests repainting of a window.
struct InvalidateEvent
{
    public using base: Event     // Routing state shared by every GUI event.
}

impl IEvent for InvalidateEvent {}
