#global private

using Core

// Links retain keyboard focus in the document until the last stop is reached.
#test
{
    var host: Testing.HeadlessHost
    host.setup(600, 320)
    let view = HtmlView.createText(ref host.root, """

        <style>.hidden { display: none }</style>
        <a id=late tabindex=3 href="#destination">Second</a>
        <a id=early tabindex=2 href="#destination">First</a>
        <a id=excluded tabindex=-1 href="#destination">Excluded</a>
        <a id=hidden class=hidden tabindex=1 href="#destination">Hidden</a>
        <p class=hidden><a tabindex=1 href="#destination">Also hidden</a></p>
        <a style="visibility:hidden" tabindex=1 href="#destination">Invisible</a>
        <details><summary>Closed</summary><div><a tabindex=1 href="#destination">Collapsed</a></div></details>
        <div style="height:390px"></div>
        <a id=ordinary href="#destination">Ordinary link</a>
        <div style="height:380px"></div>
        <p id=destination style="height:360px">Destination</p>

        """)
    view.resize(520, 220)
    view.applyLayout()
    view.rebuild()
    let button   = PushButton.create(ref host.root, "Next", {25, 260, 110, 30})
    let early    = view.elementById("early")
    let second   = view.elementById("late")
    let ordinary = view.elementById("ordinary")

    view.setFocus()
    host.keyPress(.Tab)
    Swag.require(view.hasFocus() and view.hasVisibleFocus() and view.painter().focusedLink == early)
    Swag.require(view.scroll.scrollPosition().y == 0)
    host.keyPress(.Tab)
    Swag.require(view.focusedLink == second)
    host.keyPress(.Tab, .Shift)
    Swag.require(view.focusedLink == early)
    host.keyPress(.Tab)
    host.keyPress(.Tab)
    Swag.require(view.focusedLink == ordinary, Format.toString("focused %, ordinary %", view.focusedLink, ordinary))
    Swag.require(view.scroll.scrollPosition().y > 100,
                 Format.toString("scroll %, doc height %, ordinary box %", view.scroll.scrollPosition(), view.layout.documentHeight, view.layout.constBox(view.boxOfNode(ordinary)).rect))

    host.keyPress(.Tab)
    Swag.require(button.hasFocus() and view.focusedLink == HtmlNoNode)
    host.keyPress(.Tab, .Shift)
    Swag.require(view.hasFocus() and view.focusedLink == ordinary)
    let previous = view.scroll.scrollPosition().y
    host.keyPress(.Return)
    Swag.require(view.scroll.scrollPosition().y > previous)
    view.scroll.setScrollPos(0, previous)
    host.keyPress(.Enter)
    Swag.require(view.scroll.scrollPosition().y > previous)
}

// A view shows new in-memory source in place of the old, with its own ids and text.
#test
{
    var host: Testing.HeadlessHost
    host.setup(600, 320)
    let view = HtmlView.createText(ref host.root, "<p id=first>One</p>")
    Swag.require(view.elementById("first") != HtmlNoNode)
    view.setText("<p id=second>Two</p>")
    Swag.require(view.elementById("first") == HtmlNoNode and view.elementById("second") != HtmlNoNode)
    Swag.require(not view.isLoading())
}
