#global private

using Core

// Inline auto margins center a chapter. The same asymmetric lengths mirror in an RTL subtree.
#test
{
    var host: Testing.HeadlessHost
    host.setup(480, 320)
    let view = HtmlView.createText(ref host.root, """

        <style>
        body { margin: 0 }
        main { width: 240px; margin-inline-start: auto; margin-inline-end: auto; height: 12px }
        .sample { margin-inline: 12px 25px; padding-inline: 4px 8px; padding-block: 3px 7px; height: 20px }
        </style>
        <main id="chapter"></main>
        <div class="sample" id="ltr"></div>
        <section dir="rtl"><div class="sample" id="rtl"></div></section>

        """)
    view.resize(480, 320)
    view.applyLayout()
    view.rebuild()

    let chapter = view.layout.constBox(view.boxOfNode(view.elementById("chapter")))
    let ltr     = view.layout.constBox(view.boxOfNode(view.elementById("ltr")))
    let rtl     = view.layout.constBox(view.boxOfNode(view.elementById("rtl")))
    Swag.require(chapter.rect.x == 120 and chapter.rect.width == 240)
    Swag.require(ltr.rect.x == 12 and rtl.rect.x == 25)
    Swag.require(ltr.rect.width == 443 and rtl.rect.width == 443)
    Swag.require(ltr.content.x - ltr.rect.x == 4 and rtl.content.x - rtl.rect.x == 8)
    Swag.require(ltr.content.y - ltr.rect.y == 3 and rtl.content.y - rtl.rect.y == 3)
    Swag.require(ltr.rect.height == 30 and rtl.rect.height == 30)
}

// Direction is known before an edge is assigned. Logical and physical declarations then
// compete for the same side by importance, specificity and source order.
#test
{
    var host: Testing.HeadlessHost
    host.setup(480, 320)
    let view = HtmlView.createText(ref host.root, """

        <style>
        #source {
        margin-left: 6px; margin-inline-start: 11px;
        padding-inline-end: 3px; padding-right: 19px;
        margin-block: -3px 6px; margin-block-end: 8px;
        padding-block: 2px 6px; padding-block: 12px -1px; padding-block-end: calc(-1px);
        }
        #source { margin-left: 15px }
        #priority { margin-inline-start: 13px; padding-inline-start: 17px }
        .sample { margin-left: 66px; padding-left: 44px !important }
        #rtl { margin-inline: 14px 26px; padding-inline: 7px 12px; direction: RTL }
        #rtl { margin-right: 9px; padding-right: 13px }
        </style>
        <div id="source" class="sample"></div><div id="priority" class="sample"></div>
        <div id="rtl"></div><div dir="rtl" id="override" style="margin-inline-start: 19px; direction: ltr"></div>

        """)
    view.resize(480, 320)
    view.applyLayout()
    view.rebuild()

    let sourceNode = view.elementById("source")
    let source     = view.layout.styleOfNode(sourceNode)
    let sourceBox  = view.layout.constBox(view.boxOfNode(sourceNode))
    let priority   = view.layout.styleOfNode(view.elementById("priority"))
    let rtl        = view.layout.styleOfNode(view.elementById("rtl"))
    let overridden = view.layout.styleOfNode(view.elementById("override"))

    Swag.require(source.margin.left.value == 15 and source.padding.right.value == 19)
    Swag.require(source.margin.top.value == -3 and source.margin.bottom.value == 8)
    Swag.require(source.padding.top.value == 2)
    Swag.require(sourceBox.rect.bottom() == sourceBox.content.bottom())
    Swag.require(priority.margin.left.value == 13 and priority.padding.left.value == 44)
    Swag.require(rtl.rightToLeft and rtl.margin.right.value == 9 and rtl.margin.left.value == 26)
    Swag.require(rtl.padding.right.value == 13 and rtl.padding.left.value == 12)
    Swag.require(not overridden.rightToLeft and overridden.margin.left.value == 19)
}
