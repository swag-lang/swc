using Gui

// The scrolling frame around the editor surface.
struct EditWnd
{
    using scrollWnd: ScrollWnd
    late editView:   *EditView
    late main:       *MainWnd
}

impl IWnd for EditWnd
{
    mtd impl onResizeEvent(evt: *ResizeEvent)
    {
        .scrollWnd.IWnd.onResizeEvent(evt)
        if .main == null
        {
            return
        }

        if .main.hintLine != null
        {
            .main.placeReadings()
        }

        if .main.miniBar != null
        {
            .main.placeMiniBar()
        }
    }
}

impl EditWnd
{
    func create(main: *MainWnd, parent: *Wnd)->*EditWnd
        where result from nothing
        where ends parent.children
    {
        let scroll = Wnd.create!{EditWnd}(parent)
        scroll.main = main
        scroll.updateFlags(.HideBars)

        with let view = Wnd.create!{EditView}(scroll)
        {
            .scroll      = scroll
            .main        = main
            .focusPolicy = .Click
        }

        scroll.editView = view
        scroll.view     = view
        return scroll
    }

    mtd getCapture()->maybe *Capture => .editView.capture
}
