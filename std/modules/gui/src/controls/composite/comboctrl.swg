#global public

using Core, Pixel

// Pairs a descriptive label with a combo box in one horizontal row.
struct ComboCtrl
{
    public using frameWnd: FrameWnd     // Embedded framed-window behavior and presentation.

    public readonly
    {
        labelWidth: f32 = 60     // Width reserved for the label.
        comboWidth: f32 = 60     // Combo width, or zero to fill remaining space.
        spacing:    f32 = 5      // Gap between label and combo box.

        #[Swag.View]
        late label: *Label        // Descriptive label owned by this control.
        #[Swag.View]
        late combo: *ComboBox     // Combo box owned by this control.
    }
}

impl IWnd for ComboCtrl
{
    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        if .label == null
        {
            return
        }

        let rect = .clientRect()

        // The combo keeps its own height unless the control is shorter, as a row of an
        // inspector is: centred in less room, it would lose its top and bottom edges.
        let height    = Math.min(.themeMetrics().comboBox_Height, rect.height)
        let y         = rect.vertCenter() - height * 0.5
        let available = Math.max(rect.width - .spacing - .labelWidth, 0)
        let width     = .comboWidth == 0 ? available : Math.min(.comboWidth, available)
        .label.setPosition(0, y, .labelWidth, height)
        .combo.minSize.y = height
        .combo.setPosition(.label.position.right() + .spacing, y, width, height)
    }
}

impl ComboCtrl
{
    // Creates a labelled combo box.
    #[Swag.Discardable]
    func create(parent: *Wnd, name: maybe string, position: Math.Rectangle = {}, id: maybe WndId = null)->*ComboCtrl
    {
        Swag.assert(parent != null)
        let metrics = parent.themeMetrics()
        var pos     = position
        if pos.width == 0
        {
            pos.width = metrics.comboBox_Width * 2
        }

        if pos.height == 0
        {
            pos.height = metrics.comboBox_Height
        }

        with let ctrl = Wnd.create!{ComboCtrl}(parent, pos, id)
        {
            .label = Label.create(ctrl, name)
            .label.setTextHorizontalAlignment(.Right)
            .combo = ComboBox.create(ctrl)
            .sendResizeEvent()
        }

        return ctrl
    }

    // Changes label width, combo width, and spacing, then reapplies layout.
    mtd setLayoutMetrics(labelWidth: f32 = 5, comboWidth: f32 = 5, spacing: f32 = 5)
    {
        Swag.assert(labelWidth >= 0 and comboWidth >= 0 and spacing >= 0, "layout metrics cannot be negative")
        if .labelWidth == labelWidth and .comboWidth == comboWidth and .spacing == spacing
        {
            return
        }

        .labelWidth = labelWidth
        .comboWidth = comboWidth
        .spacing    = spacing
        .sendResizeEvent()
    }
}
