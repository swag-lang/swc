#global public
#global namespace Testing

using Core, Pixel

// Shared helpers for headless test suites (module and application unittests).

// Asserts that `rect` equals the given coordinates within `eps`.
func assertRect(rect: Math.Rectangle, x, y, width, height: f32, eps: f32 = 0.001)
{
    Swag.require(Math.abs(rect.x - x) < eps)
    Swag.require(Math.abs(rect.y - y) < eps)
    Swag.require(Math.abs(rect.width - width) < eps)
    Swag.require(Math.abs(rect.height - height) < eps)
}

// Asserts that `pt` equals the given coordinates within `eps`.
func assertPoint(pt: Math.Vector2, x, y: f32, eps: f32 = 0.001)
{
    Swag.require(Math.abs(pt.x - x) < eps)
    Swag.require(Math.abs(pt.y - y) < eps)
}

// True when this window has said its content may be cut: a label that ends an overflowing
// line with an ellipsis is asking to be given less than its text.
private func settlesForLess(wnd: *Wnd)->bool
{
    if wnd.itf is Label as label
    {
        return label.flags.has(.Ellipsis)
    }

    return false
}

// Asserts that no window in the tree is smaller than the content it says it needs.
//
// Every window is asked through [[Gui.IWnd.measureContent]], whatever size its author
// gave it, so this catches the caption pinned to a width that only fitted in English as
// surely as the paragraph a layout pass measured. Run it once per shipped language to
// prove a surface holds its own translations. The console line names the offender,
// because a failed assertion on a rectangle does not say which text was cut.
//
// A window is excused when it, or one of its own children, ends in an ellipsis:
// [[Gui.IWnd.measureContent]] answers the width the text would like, and
// [[Gui.LabelFlags.Ellipsis]] is the author answering that this one settles for less. Without
// that, a file name deliberately longer than the panel showing it reads as a layout fault.
func assertContentFits(root: *Wnd, tolerance = 0.5_f32)
{
    if not root.isLocallyVisible()
    {
        return
    }

    let content = root.itf.measureContent(Math.Point{root.position.width, root.position.height})
    if content.x > root.position.width + tolerance or content.y > root.position.height + tolerance
    {
        var excused = settlesForLess(root)
        for child in root.children
        {
            if child.isLocallyVisible() and settlesForLess(child)
            {
                excused = true
                break
            }
        }

        if not excused
        {
            Console.println("content does not fit in ",
                            Swag.kindOf(root.itf).name,
                            " '",
                            root.name.text,
                            "': needs ",
                            content.x,
                            "x",
                            content.y,
                            ", arranged ",
                            root.position.width,
                            "x",
                            root.position.height)
            Swag.require(false)
        }
    }

    for child in root.children
    {
        assertContentFits(child, tolerance)
    }
}

// Asks the action type `T` whether it accepts the command, through its [[Gui.IActionUI]] interface.
func actionAccept!{T}(wnd: maybe *Wnd, id: WndId)->bool
{
    let act = Swag.makeInterface(null, #typeof(T), IActionUI)
    return act.accept({wnd: wnd, id: id})
}

// Executes the action type `T` through its [[Gui.IActionUI]] interface, as the command dispatch would.
func actionExecute!{T}(wnd: maybe *Wnd, id: WndId)->bool
{
    let act = Swag.makeInterface(null, #typeof(T), IActionUI)
    return act.execute({wnd: wnd, id: id})
}

// Updates the command state of the action type `T` through its [[Gui.IActionUI]] interface.
func actionUpdate!{T}(wnd: *Wnd, id: WndId, evt: *CommandStateEvent)->bool
{
    let act = Swag.makeInterface(null, #typeof(T), IActionUI)
    return act.update({wnd: wnd, id: id}, evt)
}
