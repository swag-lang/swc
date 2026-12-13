// Every command id minted by newCmdId embeds the owning scope name
// ("ActionSelection.SelectAll"), so an action accepts a command exactly when the
// id starts with its own scope. This mixin generates the accept() implementation
// from that rule; invoke it inside the 'impl IActionUI for X' block.
#[Swag.Mixin]
func acceptOwnCmdIds() { #ast("mtd impl accept(cxt: ActionContext)->bool { return Utf8.startsWith(cxt.id, \"", #scopename, ".\") }") }

// Returns the main window every command of this application runs against.
func mainWndOf(cxt: ActionContext)->*MainWnd => assume cast(*MainWnd, cxt.wnd)

// Library commands use the same target from a menu, the lens, or the main window.
func libraryWndOf(cxt: ActionContext)->maybe *LibraryWnd
{
    if cxt.wnd is LibraryWnd as library
    {
        return library
    }

    if cxt.wnd is MainWnd as window where window.libraryMode
    {
        return window.libWnd
    }

    return null
}

func registerLibraryActions(target: *Wnd)
{
    target.registerAction!{ActionLibSort}()
    target.registerAction!{ActionLibFilter}()
    target.registerAction!{ActionLibFolder}()
    target.registerAction!{ActionLibSel}()
    target.registerAction!{ActionLibTrash}()
    target.registerAction!{ActionLibView}()
}

// The library exposes file actions on metadata. Canvas commands need the open editor document.
func editorCaptureOf(main: *MainWnd)->maybe *Capture => main.libraryMode ? null : main.getCapture()

// What a purely-mechanical command needs to be enabled; evaluated by updateFromTable
enum CmdNeed
{
    Nothing
    Capture       // an opened capture
    Selection     // at least one selected form
    MultiSel      // at least two selected forms
    Forms         // a capture with at least one form
    PixSel        // at least one selected pixel-selection form
}

// One row of a command table: the command, its menu name, what it needs to be enabled, and
// whether it hides instead of greying out.
struct CmdDesc
{
    id:           WndId
    name:         string
    need:         CmdNeed = .Nothing
    icon:         Icon     // Shared by every presenter of the command.
    hideDisabled: bool    = false     // hidden follows disabled (contextual commands)
}

// The update() body for the purely-mechanical commands of an action: set the name
// declared in the table and derive the enabled state from the declared need.
// Returns false when the command is not in the table, so the caller can handle
// its custom commands afterwards.
func updateFromTable(cxt: ActionContext, evt: *CommandStateEvent, table: [..] const CmdDesc)->bool
{
    for ref d in table where d.id == cxt.id
    {
        let main    = mainWndOf(cxt)
        let capture = editorCaptureOf(main)

        var disabled = false
        switch #complete d.need
        {
        case .Nothing:   break
        case .Capture:   disabled = not capture
        case .Selection: disabled = not capture or not capture.selection.count
        case .MultiSel:  disabled = not capture or capture.selection.count < 2
        case .Forms:     disabled = not capture or not capture.forms.count
        case .PixSel:    disabled = not capture or not capture.hasSelectedPixSel()
        }

        evt.updatedFields |= .Name | .Disabled
        if d.icon.isValid()
        {
            evt.updatedFields |= .Icon
            evt.icon = d.icon
        }

        evt.name     = d.name
        evt.disabled = disabled

        if d.hideDisabled
        {
            evt.updatedFields |= .Hidden
            evt.hidden        = disabled
        }

        return true
    }

    return false
}
