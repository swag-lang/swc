#global public

using Core, Pixel

// Combines a label, slider, and validated numeric editor into one control.
struct SliderCtrl
{
    public
    {
        using frameWnd: FrameWnd     // Embedded frame behavior and presentation.

        sigChanged: SigArray!{func||(*Wnd)}     // Emitted after the slider value changes.

        readonly
        {
            labelWidth:     f32  = 60       // Width reserved for the label.
            valueWidth:     f32  = 60       // Minimum or fixed width of the numeric editor.
            spacing:        f32  = 8        // Gap on each side of the slider track.
            autoValueWidth: bool = true     // Whether the numeric editor grows to fit the configured range.

            late
            {
                #[Swag.View]
                label:  *Label       // Descriptive label.
                #[Swag.View]
                slider: *Slider      // Interactive value slider.
                #[Swag.View]
                edit:   *EditBox     // Validated numeric editor.
            }
        }
    }
}

impl IWnd for SliderCtrl
{
    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        if .label == null
        {
            return
        }

        let rect    = .clientRect()
        let metrics = .themeMetrics()

        .label.setPosition(0, 0, .labelWidth, rect.height)

        // Size the value box. With `autoValueWidth` the box grows to fit its numeric
        // range so values are never clipped; otherwise the caller-provided `valueWidth`
        // is used verbatim (e.g. to force a common width across several sliders).
        // In both cases keep the track usable by capping at 60% of the available width.
        // Reserve a gap on each side of the slider (between the label and the track,
        // and between the track and the value box) so the controls aren't cramped.
        let available = Math.max(rect.width - .labelWidth - .spacing * 2, 0.0)
        var es        = .valueWidth
        if .autoValueWidth
        {
            let adaptive = .edit.numericPreferredWidth()
            if adaptive > es
            {
                es = Math.min(adaptive, Math.max(available * 0.6, .valueWidth))
            }
        }

        es = Math.min(es, available)

        let trackHeight = Math.min(metrics.slider_Height, rect.height)
        let valueHeight = Math.min(metrics.editBox_Height, rect.height)
        .slider.setPosition(.label.position.right() + .spacing,
                            rect.vertCenter() - trackHeight * 0.5,
                            available - es,
                            trackHeight)
        .edit.setPosition(.slider.position.right() + .spacing,
                          rect.vertCenter() - valueHeight * 0.5,
                          es,
                          valueHeight)
    }
}

impl SliderCtrl
{
    // Creates a labelled numeric slider.
    #[Swag.Discardable]
    func create(parent: *Wnd, name: maybe string, position: Math.Rectangle = {}, id: maybe WndId = null)->*SliderCtrl
    {
        Swag.assert(parent != null)
        let metrics = parent.themeMetrics()
        var pos     = position
        if pos.width == 0
        {
            pos.width = metrics.slider_Width + metrics.editBox_Width * 2
        }

        if pos.height == 0
        {
            pos.height = Math.max(metrics.slider_Height, metrics.editBox_Height)
        }

        with let ctrl = Wnd.create!{SliderCtrl}(parent, pos, id)
        {
            .label = Label.create(ctrl, name, {})
            .label.setTextAlignment(.Right, .Center)

            .slider = Slider.create(ctrl, {})
            .slider.sigChanged += func|ctrl|(wnd)
            {
                var val: String
                switch ctrl.edit.inputMode
                {
                case .UnsignedInteger:    val = Format.toString("%", cast(u64, Math.round(wnd.value())))
                case .SignedInteger:      val = Format.toString("%", cast(s64, Math.round(wnd.value())))
                case .FloatingPoint:      val = Format.toString("%{f2}", wnd.value())
                case .Text, .Hexadecimal: break
                }

                ctrl.edit.setText(val)
                ctrl.sigChanged.call(ctrl)
            }

            // The value is read beside the track as a figure; see `setReadingForm`.
            .edit = EditBox.create(ctrl, "", {})
            setReadingForm(.edit)
            .edit.updateFlags(.RightAligned)
            .edit.setTrailingMargin(metrics.editBox_UnitMargin)
            .edit.sigCommitted += func|ctrl|(edit)
            {
                if edit.revalidate() != .Valid
                {
                    return
                }

                switch edit.inputMode
                {
                case .UnsignedInteger:
                    let value = catch StrConv.parseU64(edit.text()).value orelse 0
                    ctrl.slider.setValue(cast(f32, value))

                case .SignedInteger:
                    let value = catch StrConv.parseS64(edit.text()).value orelse 0
                    ctrl.slider.setValue(cast(f32, value))

                case .FloatingPoint:
                    let value = catch StrConv.parseF64(edit.text()).value orelse 0
                    ctrl.slider.setValue(cast(f32, value))

                case .Text, .Hexadecimal:
                    break
                }
            }

            .sendResizeEvent()
        }

        return ctrl
    }

    // Changes the label width, value-editor width, and spacing between child controls.
    mtd setLayoutMetrics(labelWidth: f32 = 8, valueWidth: f32 = 8, spacing: f32 = 8)
    {
        Swag.assert(labelWidth >= 0 and valueWidth >= 0 and spacing >= 0, "layout metrics cannot be negative")
        if .labelWidth == labelWidth and .valueWidth == valueWidth and .spacing == spacing
        {
            return
        }

        .labelWidth = labelWidth
        .valueWidth = valueWidth
        .spacing    = spacing
        .sendResizeEvent()
    }

    // Enables or disables automatic growth of the numeric editor to fit its configured range.
    mtd setAutomaticValueWidth(enabled: bool)
    {
        if .autoValueWidth == enabled
        {
            return
        }

        .autoValueWidth = enabled
        .sendResizeEvent()
    }

    // Configures floating-point bounds and input validation.
    mtd setFloatBounds(min, max: f32)
    {
        .slider.setBounds(min, max)
        .slider.flags.remove(.Integer)
        .edit.setFloatingPointRange(cast(f64, min), cast(f64, max))
    }

    // Configures unsigned-integer bounds and input validation.
    mtd setUnsignedBounds(min, max: u64)
    {
        .slider.setBounds(cast(f32, min), cast(f32, max))
        .slider.flags |= .Integer
        .edit.setUnsignedIntegerRange(min, max)
    }

    // Configures signed-integer bounds and input validation.
    mtd setSignedBounds(min, max: s64)
    {
        .slider.setBounds(cast(f32, min), cast(f32, max))
        .slider.flags |= .Integer
        .edit.setSignedIntegerRange(min, max)
    }

    // Sets the value and emits the normal value-change gesture.
    mtd setValue(value: f32)
    {
        .slider.setValue(value)
    }

    // Sets the value without emitting the start and end signals of a value-change gesture.
    mtd setValueWithoutGesture(value: f32)
    {
        .slider.setValueWithoutGesture(value)
    }

    // Returns the current value.
    mtd const value()->f32 => .slider.value()
}
