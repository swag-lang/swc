#global public

using Core, Pixel

// Pairs a descriptive label with a single-line edit box in one horizontal row.
struct EditCtrl
{
    public using frameWnd: FrameWnd     // Embedded framed-window behavior and presentation.

    public readonly
    {
        labelWidth: f32 = 60     // Width reserved for the label.
        editWidth:  f32 = 60     // Edit width, or zero to fill remaining space.
        spacing:    f32 = 5      // Gap between label and edit box.

        #[Swag.View]
        late label: *Label       // Descriptive label owned by this control.
        #[Swag.View]
        late edit:  *EditBox     // Edit box owned by this control.
    }
}

impl IWnd for EditCtrl
{
    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        if .label == null
        {
            return
        }

        let rect = .clientRect()

        // The field keeps its own height unless the control is shorter, as a row of an
        // inspector is: centred in less room, it would lose its top and bottom edges.
        let height    = Math.min(.themeMetrics().editBox_Height, rect.height)
        let y         = rect.vertCenter() - height * 0.5
        let available = Math.max(rect.width - .spacing - .labelWidth, 0)
        let width     = .editWidth == 0 ? available : Math.min(.editWidth, available)
        .label.setPosition(0, y, .labelWidth, height)
        .edit.setPosition(.label.position.right() + .spacing, y, width, height)
    }
}

impl EditCtrl
{
    // Creates a labelled single-line edit box.
    #[Swag.Discardable]
    func create(parent: *Wnd, name: maybe string, text: maybe string, position: Math.Rectangle = {}, id: maybe WndId = null, flags: EditBoxFlags = .None)->*EditCtrl
    {
        Swag.assert(parent != null)
        let metrics = parent.themeMetrics()
        var pos     = position
        if pos.width == 0
        {
            pos.width = metrics.editBox_Width * 2
        }

        if pos.height == 0
        {
            pos.height = metrics.editBox_Height
        }

        with let ctrl = Wnd.create!{EditCtrl}(parent, pos, id)
        {
            .label = Label.create(ctrl, name)
            .label.setTextHorizontalAlignment(.Right)
            .edit = EditBox.create(ctrl, text, flags: flags)
            .sendResizeEvent()
        }

        return ctrl
    }

    // Changes label width, edit width, and spacing, then reapplies layout.
    mtd setLayoutMetrics(labelWidth: f32 = 5, editWidth: f32 = 5, spacing: f32 = 5)
    {
        Swag.assert(labelWidth >= 0 and editWidth >= 0 and spacing >= 0, "layout metrics cannot be negative")
        if .labelWidth == labelWidth and .editWidth == editWidth and .spacing == spacing
        {
            return
        }

        .labelWidth = labelWidth
        .editWidth  = editWidth
        .spacing    = spacing
        .sendResizeEvent()
    }
}
