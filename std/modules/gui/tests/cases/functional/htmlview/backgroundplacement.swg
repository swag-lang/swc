#global private

using Core, Pixel

// Reports the box of the red pixels inside one element, relative to the element.
private func redExtent(image: *const Image, view: *HtmlView, id: string)->Math.Rectangle
{
    let rect        = view.layout.constBox(view.boxOfNode(view.elementById(id))).rect
    let left        = cast(s32, rect.x)
    let top         = cast(s32, rect.y)
    var bounds      = Math.Rectangle{1000, 1000, 0, 0}
    var right:  s32 = -1
    var bottom: s32 = -1
    for y in cast(s32, rect.height)
    {
        for x in cast(s32, rect.width)
        {
            let pixel = image.pixelColor(left + x, top + y)
            if pixel.r > 200 and pixel.g < 60 and pixel.b < 60
            {
                bounds.x = Math.min(bounds.x, cast(f32, x))
                bounds.y = Math.min(bounds.y, cast(f32, y))
                right    = Math.max(right, x)
                bottom   = Math.max(bottom, y)
            }
        }
    }

    if right < 0
    {
        return {}
    }

    bounds.width  = cast(f32, right + 1) - bounds.x
    bounds.height = cast(f32, bottom + 1) - bounds.y
    return bounds
}

// A background picture keeps its own size, repeats from the padding corner, and obeys its
// position and size, written as longhands or inside the shorthand.
#test
{
    const Art = "url(\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10' fill='%23ff0000'/%3E%3C/svg%3E\")"
    let cases: [18] struct { css: string, box: Math.Rectangle } = [
        {"background-image: $",                                                                                                        {0, 0, 100, 60}},
        {"background-image: $; background-repeat: no-repeat",                                                                          {0, 0, 20, 10}},
        {"background: blue $ no-repeat center",                                                                                        {40, 25, 20, 10}},
        {"background: $ no-repeat right bottom",                                                                                       {80, 50, 20, 10}},
        {"background: $ 100% 50% / 40px no-repeat",                                                                                    {60, 20, 40, 20}},
        {"background: no-repeat top/contain $",                                                                                        {0, 0, 100, 50}},
        {"background: $ no-repeat; background-size: 50% 100%",                                                                         {0, 0, 50, 60}},
        {"background: $ no-repeat; background-position: right 10px bottom 5px",                                                        {70, 45, 20, 10}},
        {"background: $ no-repeat; background-position: calc(100% - 10px) 5px",                                                        {70, 5, 20, 10}},
        {"background: $ repeat-x 0 30px",                                                                                              {0, 30, 100, 10}},
        {"background: $ repeat-y 10px 0",                                                                                              {10, 0, 20, 60}},
        {"background: $ no-repeat; background-size: cover",                                                                            {0, 0, 100, 60}},
        {"background: $ no-repeat -10px -5px",                                                                                         {0, 0, 10, 5}},
        {"background: $ no-repeat 5px 5px; background-position: 1px 2px 3px 4px 5px",                                                  {5, 5, 20, 10}},
        {"background: $ no-repeat; background-size: 0 0",                                                                              {0, 0, 0, 0}},
        {"background: $ no-repeat bottom, linear-gradient(blue, white)",                                                               {40, 50, 20, 10}},
        {"background: linear-gradient(blue, white), $ no-repeat bottom",                                                               {0, 0, 0, 0}},
        {"background-image: $, linear-gradient(blue, white); background-repeat: no-repeat, repeat; background-position: 5px 6px, 0 0", {5, 6, 20, 10}}]
    for sample in cases
    {
        var css: String = sample.css
        css.replace("$", Art)
        var host: Testing.HeadlessHost
        let view  = openHeadlessHtmlView(ref host, Format.toString("<body style='margin: 0'><style>#box { width: 100px; height: 60px; % }</style><div id=box></div>", css.toString()).toString(), 160, 100)
        let image = host.render(view)
        let found = redExtent(ref image, view, "box")
        Swag.require(found == sample.box, sample.css)
    }
}
