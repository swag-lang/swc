# Controls and dialogs

GUI supplies primitive controls, composite controls, and modal dialogs. Start
with the narrowest control that represents the user's intent:

| Need | Control |
|---|---|
| Trigger a command | [[Gui.PushButton]] or [[Gui.Button]] |
| Display text or an icon | [[Gui.Label]] |
| Edit a short value | [[Gui.EditBox]] |
| Edit structured text | [[Gui.RichEditCtrl]] |
| Present rows or hierarchy | [[Gui.ListCtrl]] or tree controls |
| Scroll arbitrary content | [[Gui.ScrollWnd]] |
| Present commands | [[Gui.MenuCtrl]] |
| Group settings behind one button | [[Gui.OptionSheet.View]] |
| Edit reflected properties | [[Gui.PropertiesCtrl]] |
| Find and run every command | [[Gui.Lens.View]] |
| Show the readings of what the window shows | [[Gui.InfoSheet]] |
| Edit the properties of a selection | [[Gui.Inspector]] |
| Offer the actions of a selection beside it | [[Gui.MiniBar]] |
| Hold the tools of the window | [[Gui.ToolDock]] |
| Teach the key that opens the lens | [[Gui.HintLine]] |

Controls expose signals for local reactions and command IDs for application-wide
actions. Prefer command IDs when the same operation appears in menus, toolbars,
shortcuts, and context menus.

The [[Gui.ColorPicker]] is a Tab stop with a visible focus ring. Left and Right
nudge the horizontal component; Up and Down nudge the vertical component by one
8-bit step (`1/255`), clamped to `[0, 1]`. A single-axis mode handles only the
arrow pair along its axis. Vertical direction follows the gradient: Up increases
a component that grows toward the top and decreases one that grows toward the
bottom. Only the mapped channel is nudged; the corresponding HSL or RGB values
are recalculated. [[Gui.ColorPicker.sigColorChanged]] fires once only when the
selected [[Pixel.Color]] changes.

## Arrange pane stacks

[[Gui.DockHost]] keeps stable pane IDs in tab stacks and programmatic nested splits. The host
owns each page view: hiding preserves it and its ID, while closing removes the ID and destroys
the view. Pane minimum sizes are logical units and combine across the split tree.

```swag
let dock = DockHost.create(mainWnd)
dock.addPane("editor", "Editor", editorView, {280, 180})
dock.splitPane("editor", "inspector", "Inspector", inspectorView, .Horizontal, splitSize: 320, minimumSize: {200, 160})
dock.addTab("inspector", "outline", "Outline", outlineView)

dock.hidePane("outline")
dock.showPane("outline")
```

This API builds the layout in code. Drag interaction, floating panes, and layout persistence
are separate capabilities.

An option sheet replaces a row of drop-down buttons. Its first page names each
setting with the value in force. A row slides in the page of its choices.
Each choice applies immediately and keeps the page open, so the reader can try
several values. The header, Left, Backspace or Escape go back a page. An outside
press dismisses the sheet. Page builders read the current state, so the parent
page shows the new value when the reader returns:

```swag
let sheet = OptionSheet.View.create(button, func|player|(page)
{
    page.addLink("Speed", player.rateText(), func|player|(rates)
    {
        for rate in [0.5, 1.0, 2.0]
        {
            rates.addChoice(Format.toString("%x", rate), rate == player.rate, func|player, rate|() { player.rate = rate })
        }
    })

    page.addToggle("Loop", player.loop, func|player|(on) { player.loop = on })
})

sheet.doModal(button, autoDestroy: true)
```

A sheet joins its button like a menu, or covers the bottom or the trailing
edge of the window over a veil ([[Gui.OptionSheet.Placement]]) for a touch
screen or a screen read from afar. Rows can also be bound to command IDs with
[[Gui.OptionSheet.Page.addCommand]].

The lens, the sheet, the inspector, the mini-bar, the dock and the hint line are
the floating components an application composes instead of keeping bands and
panels on screen. They float over the work rather than taking room from it: all
but the mini-bar dock with [[Gui.DockStyle.Float]] and place themselves each time
their parent arranges its children, while the mini-bar follows the selection it
is shown beside with [[Gui.MiniBar.showNear]]. The lens reads every command it is
given from the command routing of its owner, the way a menu does, and asks its
sources for the rest:

```swag
with let lens = Lens.View.create(mainWnd)
{
    .addCommands("File", [AppOpen, AppSave])
    .addSource(.File, func|recent|(results)
    {
        let section = results.addSection("Recent")
        for path in recent where Lens.match(results.query, path).matched
        {
            section.addEntry(path).monoTitle = true
        }
    })
}

lens.open()
```

Dialogs own a temporary surface and run a modal loop while keeping the
application responsive. [[Gui.MessageDlg]], [[Gui.FileDlg]], and [[Gui.EditDlg]]
cover common interactions; derive from [[Gui.Dialog]] when a workflow needs a
custom arrangement or validation.
