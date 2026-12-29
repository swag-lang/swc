#global public
#global namespace Testing

using Core

// Drives a native GUI surface with desktop pointer and keyboard input.
//
// The borrowed application and surface must outlive this value. Native input affects the user's
// desktop, so run one desktop test at a time in an interactive session. Dropping the value releases
// held inputs and restores the pointer. Control actions check focus and the actual hit target;
// [[Gui.Testing.DesktopInput.clickDesktopPoint]] leaves external hit validation to the caller.
#[Swag.Opaque,
  Swag.NoCopy]
struct DesktopInput
{
    using native: NativeDesktopInput
    #[Swag.View]
    app:          *Application
    #[Swag.View]
    surface:      *Surface
    savedCursor:  Math.Point
    started:      bool
}

impl DesktopInput
{
    // Starts native input for a visible surface and makes it the keyboard target.
    func create(app: *Application, surface: *Surface)->DesktopInput
        where result from app or surface
    {
        var result = DesktopInput{app: app, surface: surface, savedCursor: Input.mousePosition()}
        result.openNative()
        result.started = true
        surface.bringToFront()
        result.focusNative()
        Threading.waitUntil("the desktop to give the test window the keyboard focus", func|result = ref result|()->bool
        {
            result.app.runFrame()
            return result.hasNativeFocus()
        })
        return result
    }

    // Releases held native inputs and restores the saved pointer when this value leaves scope.
    mtd opDrop()
    {
        if not .started
        {
            return
        }

        .closeNative()
        Input.setMousePosition(cast(s32, .savedCursor.x), cast(s32, .savedCursor.y))
    }

    // Moves the desktop pointer to a surface point and checks that `target` receives it.
    mtd moveTo(target: *Wnd, point: Math.Point)
    {
        var screen = point
        .surface.surfaceToScreen(ref screen)
        .sendNativeMotion(screen)
        .waitForPointer(screen)
        let hit = .surface.wnd.windowAt(point.x, point.y, false)
        if hit != target
        {
            Console.println("desktop target=", target.id, " surface=", point.x, ",", point.y)
            Console.println("desktop target rect=", target.surfaceRect())
            if hit
            {
                Console.println("desktop hit=", hit.id, " rect=", hit.surfaceRect())
            }

            Swag.require(false, "another GUI control covers the desktop pointer target")
        }
    }

    // The desktop delivers focus and pointer position on its own time: frames run until both
    // have arrived.
    private mtd waitForPointer(screen: Math.Point)
    {
        Threading.waitUntil("the desktop pointer to reach the test window", func|input = me, screen|()->bool
        {
            input.app.runFrame()
            return input.hasNativeFocus() and input.hasNativePointerAt(screen)
        })
    }

    // Clicks the current center of a visible control, following its actual layout.
    mtd click(target: *Wnd)
    {
        var previous: Math.Rectangle
        Threading.waitUntil("the desktop click target to become stable and actionable", func|input = me, target, ref previous|()->bool
        {
            input.app.runFrame()
            let rect = target.surfaceRect()
            if rect != previous or
               rect.isEmpty() or
               target.wndFlags.has(.Hidden) or
               target.wndFlags.has(.Disabled)
            {
                previous = rect
                return false
            }

            let center = Math.Point{target.position.width * 0.5, target.position.height * 0.5}
            let point  = target.localToSurface(center)
            var screen = point
            input.surface.surfaceToScreen(ref screen)
            input.sendNativeMotion(screen)
            input.app.runFrame()
            // The point can land on what the target holds, such as the view inside a panel.
            var hit = input.surface.wnd.windowAt(point.x, point.y, false)
            while hit and hit != target
            {
                hit = hit.parent
            }

            return target.surfaceRect() == rect and
                   hit == target and
                   input.hasNativeFocus() and
                   input.hasNativePointerAt(screen)
        })

        .sendNativeButton(true)
        .app.runFrame()
        .sendNativeButton(false)
        .app.runFrame()
    }

    // Clicks a physical desktop point outside the controlled surface.
    //
    // The caller must verify the native window at that point before the click. This action can
    // transfer focus away from the controlled application, so later actions may need a new input.
    mtd clickDesktopPoint(screen: Math.Point)
    {
        .sendNativeMotion(screen)
        .app.runFrame()
        .sendNativeButton(true)
        .app.runFrame()
        .sendNativeButton(false)
        .app.runFrame()
    }

    // Drags between two surface points through the native pointer route.
    mtd drag(target: *Wnd, first, last: Math.Point)
    {
        .moveTo(target, first)
        .sendNativeButton(true)
        .app.runFrame()
        .moveTo(target, last)
        .sendNativeButton(false)
        .app.runFrame()
    }

    // Presses a desktop shortcut through native keyboard input.
    mtd shortcut(key: Input.Key, modifiers: Input.KeyModifiers)
    {
        .requireNativeFocus()

        // A slow frame can outlast the keyboard's repeat delay before we send the key release.
        let keyboard = .app.keyboardRef()
        let repeat   = keyboard.repeatEnabled
        keyboard.repeatEnabled = false
        defer keyboard.repeatEnabled = repeat

        if modifiers & .Control
        {
            .sendNativeModifier(.Control, true)
            .app.runFrame()
        }

        if modifiers & .Shift
        {
            .sendNativeModifier(.Shift, true)
            .app.runFrame()
        }

        if modifiers & .Alt
        {
            .sendNativeModifier(.Alt, true)
            .app.runFrame()
        }

        .sendNativeKey(key, true)
        .app.runFrame()
        .sendNativeKey(key, false)
        .app.runFrame()
        if modifiers & .Alt
        {
            .sendNativeModifier(.Alt, false)
            .app.runFrame()
        }

        if modifiers & .Shift
        {
            .sendNativeModifier(.Shift, false)
            .app.runFrame()
        }

        if modifiers & .Control
        {
            .sendNativeModifier(.Control, false)
            .app.runFrame()
        }
    }
}
