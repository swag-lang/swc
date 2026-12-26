#global public

using Core, Pixel

// Selects the axis along which an icon bar arranges its buttons.
enum IconBarOrientation
{
    Horizontal     // Arranges buttons from left to right.
    Vertical       // Arranges buttons from top to bottom.
}

// Arranges icon buttons and forwards their action and checked-state signals.
struct IconBar
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        readonly
        {
            orientation      = IconBarOrientation.Horizontal     // Current button layout axis.
            iconSize:    f32         // Square icon size in logical units.
            itemPadding: f32 = 4     // Padding around every icon in logical units.
            itemSpacing: f32 = 8     // Gap between neighboring button cells in logical units.
        }

        sigComputeState:   SigArray!{func||(*CommandStateEvent)}     // Invoked when child command state must be computed.
        sigCheckedChanged: SigArray!{func||(*IconButton)}            // Emitted after a child changes checked state.
        sigPressed:        SigArray!{func||(*IconButton)}            // Emitted after a plain child button is activated.
    }
}

impl IWnd for IconBar
{
    mtd impl onLayout()
    {
        .computeLayout()
    }

    mtd impl onComputeStateEvent(evt: *CommandStateEvent)
    {
        evt.accepted = false
        .sigComputeState.call(evt)
    }
}

private impl IconBar
{
    mtd computeLayout()
    {
        var itemCount = 0_u64
        for child in .children
        {
            if not child.wndFlags.has(.Hidden)
            {
                itemCount += 1
            }
        }

        var visibleIndex = 0_u64
        for child in .children
        {
            if child.wndFlags.has(.Hidden)
            {
                continue
            }

            visibleIndex += 1

            if .orientation == .Vertical
            {
                child.dockStyle = .Top
                child.margin    = {0, visibleIndex < itemCount ? .itemSpacing : 0, 0, 0}
            }
            else
            {
                child.dockStyle = .Left
                child.margin    = {0, 0, visibleIndex < itemCount ? .itemSpacing : 0, 0}
            }
        }

        let paddedIconSize = .iconSize + 2 * .itemPadding
        let itemExtent     = cast(f32, itemCount)
        let gapCount       = itemCount > 0 ? cast(f32, itemCount - 1) : 0
        let barLength      = itemExtent * paddedIconSize + gapCount * .itemSpacing
        if .orientation == .Vertical
        {
            .resize(paddedIconSize, barLength)
        }
        else
        {
            .resize(barLength, paddedIconSize)
        }
    }

    mtd updateButtonMetrics()
    {
        let size = .iconSize + 2 * .itemPadding
        for child in .children
        {
            let button = assume cast (*IconButton, child)
            button.setIconSize(.iconSize, .iconSize)
            button.resize(size, size)
        }
    }
}

impl IconBar
{
    // Creates an empty icon bar with a non-negative icon size, item padding, and item spacing.
    #[Swag.Discardable]
    func create(parent: *Wnd, iconSize: f32, position: Math.Rectangle = {}, id: maybe WndId = null, orientation = IconBarOrientation.Horizontal, itemPadding = 4_f32, itemSpacing = 8_f32)->*IconBar
        where result keeps parent
        where ends parent.children
    {
        Swag.assert(parent != null)
        Swag.assert(iconSize >= 0 and itemPadding >= 0 and itemSpacing >= 0)
        let result = Wnd.create!{IconBar}(parent, null, position, id)
        result.iconSize    = iconSize
        result.itemPadding = itemPadding
        result.itemSpacing = itemSpacing
        result.orientation = orientation
        result.computeLayout()
        return result
    }

    // Appends an icon button with optional command identifier and interaction flags.
    #[Swag.Discardable]
    mtd addButton(icon: Icon, id: maybe WndId = null, flags = IconButtonFlags.None)->*IconButton
        where result keeps icon.imageList
        where me keeps icon.imageList
        where ends .children
    {
        var sizedIcon = icon
        sizedIcon.sizeX, sizedIcon.sizeY = .iconSize

        let size   = .iconSize + 2 * .itemPadding
        let button = IconButton.create(me, sizedIcon, Math.Rectangle{0, 0, size, size}, id, flags | .IconOnly)
        button.dockStyle = .orientation == .Vertical ? .Top : .Left
        button.setForm(.orientation == .Horizontal ? .RoundedRectangle : .Rectangle)
        button.setCheckIndicator(.orientation == .Horizontal ? .Frame : .Left)

        if flags.has(.Radio) or flags.has(.Toggle)
        {
            button.sigCheckedChanged += func|bar = me|(btn) { bar.sigCheckedChanged.call(btn) }
        }
        else
        {
            button.sigPressed += func|bar = me|(btn) { bar.sigPressed.call(assume cast (*IconButton, btn)) }
        }

        .computeLayout()
        return button
    }

    // Appends a radio-style button that remains checked after its first activation.
    #[Swag.Discardable]
    mtd addRadioButton(icon: Icon, id: maybe WndId = null)->*IconButton
        where result keeps icon.imageList
        where me keeps icon.imageList
        where ends .children => .addButton(icon, id, .Radio)

    // Appends a toggle button that flips checked state on every activation.
    #[Swag.Discardable]
    mtd addToggleButton(icon: Icon, id: maybe WndId = null)->*IconButton
        where result keeps icon.imageList
        where me keeps icon.imageList
        where ends .children => .addButton(icon, id, .Toggle)

    // Changes the layout axis and immediately recomputes the bar size.
    mtd setOrientation(orientation: IconBarOrientation)
    {
        if .orientation == orientation
        {
            return
        }

        .orientation = orientation
        for child in .children
        {
            let button = assume cast (*IconButton, child)
            button.setForm(.orientation == .Horizontal ? .RoundedRectangle : .Rectangle)
            button.setCheckIndicator(.orientation == .Horizontal ? .Frame : .Left)
        }

        .computeLayout()
    }

    // Changes padding around every icon and immediately recomputes the bar size.
    mtd setItemPadding(padding: f32)
    {
        Swag.assert(padding >= 0)
        if .itemPadding == padding
        {
            return
        }

        .itemPadding = padding
        .updateButtonMetrics()
        .computeLayout()
    }

    // Changes the gap between button cells and immediately recomputes the bar extent.
    mtd setItemSpacing(spacing: f32)
    {
        Swag.assert(spacing >= 0)
        if .itemSpacing == spacing
        {
            return
        }

        .itemSpacing = spacing
        .computeLayout()
    }

    // Changes the square icon size and immediately updates every child button.
    mtd setIconSize(size: f32)
    {
        Swag.assert(size >= 0)
        if .iconSize == size
        {
            return
        }

        .iconSize = size
        .updateButtonMetrics()
        .computeLayout()
    }

    // Returns the child icon button carrying one command identifier, or null when absent.
    mtd buttonById(id: WndId)->maybe *IconButton
    {
        let button = .childById(id)
        if not button
        {
            return null
        }

        return catch cast(maybe *IconButton, button) orelse null
    }
}
