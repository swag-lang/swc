#global private

using Core

// One box of a page, and where it stands: x, y, width and height.
struct Expected
{
    id:   string
    rect: Math.Rectangle
}

// Returns the border box of an element, or what surrounds its fragments when it stands in the lines of another box.
func borderRect(view: *HtmlView, node: u32)->Math.Rectangle
{
    var result: Math.Rectangle
    Swag.require(node != HtmlNoNode)
    if let box = view.layout.nodeBox.tryFind(node)
    {
        return view.layout.constBox(box.value).rect
    }

    for ref box in view.layout.boxes
    {
        for fragment in box.fragments where fragment.node == node
        {
            result = result.isEmpty() ? fragment.rect : Math.Rectangle.combined(result, fragment.rect)
        }
    }

    return result
}

// Lays a page of 600 pixels out, without its scroll bar, and checks where boxes are. The numbers are those of a browser.
func checkPage(body: string, expected: [..] const Expected, mode = "<!DOCTYPE html>", url = "", loc = #curlocation)
{
    var host: Testing.HeadlessHost
    let source = Format.toString("%<html><body style='margin:0;font-size:0;line-height:0'>%</body></html>", mode, body)
    let view   = openHeadlessHtmlView(ref host, source, 600, 600)
    if url.count
    {
        Swag.require(view.setRemoteText(source, url, func(_, _: string)->String => {}))
    }

    discard host.render(view)
    view.layout.layout(600, 600)
    for want in expected
    {
        let rect = borderRect(view, view.elementById(want.id))
        let same = Math.abs(rect.x - want.rect.x) < 0.1 and
                   Math.abs(rect.y - want.rect.y) < 0.1 and
                   Math.abs(rect.width - want.rect.width) < 0.1 and
                   Math.abs(rect.height - want.rect.height) < 0.1
        Swag.require(same, Format.toString("%: % % % %", want.id, rect.x, rect.y, rect.width, rect.height), loc)
    }
}

// Adjoining margins are one margin, through a parent, an empty block and with a negative one.
#test
{
    var body: String
    body += "<div id='a' style='margin:20px 0'><div id='b' style='margin:30px 0;height:10px'></div></div>"
    body += "<div id='c' style='margin:12px 0 45px'></div>"
    body += "<div id='d' style='margin-top:-15px;height:10px'></div>"
    body += "<div id='e' style='margin-top:10px;overflow:hidden'><div id='f' style='margin:8px 0;height:4px'></div>"
    body += "</div>"
    checkPage(body, [
        Expected{"a", {0, 30, 600, 10}},
        Expected{"b", {0, 30, 600, 10}},
        Expected{"c", {0, 70, 600, 0}},
        Expected{"d", {0, 70, 600, 10}},
        Expected{"e", {0, 90, 600, 20}},
        Expected{"f", {0, 98, 600, 4}}])
}

// A cleared block goes below the float, its margin included, and its parent does not lose the margin of the next one.
#test
{
    var body: String
    body += "<div id='a' style='float:left;width:50px;height:40px'></div>"
    body += "<div id='b' style='height:10px'></div>"
    body += "<div id='c' style='clear:left;margin-top:60px;height:5px'></div>"
    body += "<div id='d' style='float:right;width:50px;height:40px'></div>"
    body += "<div id='e' style='clear:both;margin-top:10px;height:5px'></div>"
    checkPage(body, [
        Expected{"a", {0, 0, 50, 40}},
        Expected{"b", {0, 0, 600, 10}},
        Expected{"c", {0, 70, 600, 5}},
        Expected{"d", {550, 75, 50, 40}},
        Expected{"e", {0, 115, 600, 5}}])
}

// A relative offset moves a box and what it holds, and nothing else.
#test
{
    var body: String
    body += "<div id='a' style='position:relative;left:10px;top:5px;height:20px'><div id='b' style='height:10px'></div>"
    body += "</div>"
    body += "<div id='c' style='position:relative;right:10px;bottom:5px;height:20px'></div>"
    body += "<div id='d' style='height:5px'></div>"
    checkPage(body, [
        Expected{"a", {10, 5, 600, 20}},
        Expected{"b", {10, 5, 600, 10}},
        Expected{"c", {-10, 15, 600, 20}},
        Expected{"d", {0, 40, 600, 5}}])
}

// Automatic margins of a block take the room that is left, after the written one.
#test
{
    var body: String
    body += "<div id='a' style='width:100px;height:1px;margin:0 auto'></div>"
    body += "<div id='b' style='width:100px;height:1px;margin:0 40px 0 auto'></div>"
    body += "<div id='c' style='width:700px;height:1px;margin:0 auto'></div>"
    checkPage(body, [
        Expected{"a", {250, 0, 100, 1}},
        Expected{"b", {460, 1, 100, 1}},
        Expected{"c", {0, 2, 700, 1}}])
}

// A border shorthand takes one to four widths and styles, and a style alone draws a medium border.
#test
{
    var body: String
    body += "<div id='a' style='border-style:solid;height:1px'></div>"
    body += "<div id='b' style='border:solid;border-width:1px 2px 3px 4px;height:1px'></div>"
    body += "<div id='c' style='border:5px solid;border-width:thin thick;height:1px'></div>"
    body += "<div id='d' style='border-width:9px;height:1px'></div>"
    body += "<div id='e' style='border:2px solid;border-width:-4px;height:1px'></div>"
    body += "<div id='f' style='border-width:6px;border-left-style:solid;height:1px'></div>"
    checkPage(body, [
        Expected{"a", {0, 0, 600, 7}},
        Expected{"b", {0, 7, 600, 5}},
        Expected{"c", {0, 12, 600, 3}},
        Expected{"d", {0, 15, 600, 1}},
        Expected{"e", {0, 16, 600, 5}},
        Expected{"f", {0, 21, 600, 1}}])
}

// A positioned box without a width takes the one of its content, or fills the room between two insets.
#test
{
    var body: String
    body += "<div id='p' style='position:relative;height:200px;margin:0 100px'><div id='a' style='position:absolute;left:10px;top:10px'><div id='b' style='width:30px;height:20px;margin:0 7px'></div>"
    body += "</div><div id='c' style='position:absolute;left:10px;right:20px;top:20px;bottom:30px;margin:5px'></div>"
    body += "<div id='d' style='position:absolute;inset:0;width:50px;height:40px;margin:auto'></div><div id='e' style='position:absolute;right:10px;bottom:10px;width:20px;height:20px;margin:3px'></div>"
    body += "<div id='f' style='position:absolute;top:10px;bottom:20px;left:0;align-self:flex-end'><div id='g' style='width:10px;height:10px'></div>"
    body += "</div></div>"
    checkPage(body, [
        Expected{"p", {100, 0, 400, 200}},
        Expected{"a", {110, 10, 44, 20}},
        Expected{"b", {117, 10, 30, 20}},
        Expected{"c", {115, 25, 360, 140}},
        Expected{"d", {275, 80, 50, 40}},
        Expected{"e", {467, 167, 20, 20}},
        Expected{"f", {100, 170, 10, 10}},
        Expected{"g", {100, 170, 10, 10}}])
}

// Blocks that clip stand beside a float, or below it when they do not fit, and floats of an inner region stay in it.
#test
{
    var body: String
    body += "<div id='a' style='float:left;width:200px;height:50px'></div>"
    body += "<div id='b' style='overflow:hidden;height:20px'></div>"
    body += "<div id='c' style='overflow:hidden;width:500px;height:20px'></div>"
    body += "<div id='d' style='overflow:hidden'><div id='e' style='float:right;width:80px;height:30px'></div>"
    body += "<div id='f' style='float:right;width:80px;height:30px'></div></div>"
    body += "<div id='g' style='height:4px'></div>"
    checkPage(body, [
        Expected{"a", {0, 0, 200, 50}},
        Expected{"b", {200, 0, 400, 20}},
        Expected{"c", {0, 50, 500, 20}},
        Expected{"d", {0, 70, 600, 30}},
        Expected{"e", {520, 70, 80, 30}},
        Expected{"f", {440, 70, 80, 30}},
        Expected{"g", {0, 100, 600, 4}}])
}

// A float in the middle of a line stands beside it, and below it when it does not fit.
#test
{
    var body: String
    body += "<div id='p' style='width:300px'><b id='a' style='display:inline-block;width:60px;height:20px'></b>"
    body += "<div id='b' style='float:left;width:40px;height:30px'></div><b id='c' style='display:inline-block;width:60px;height:20px'></b>"
    body += "<div id='d' style='float:right;width:180px;height:10px'></div><b id='e' style='display:inline-block;width:20px;height:20px'></b>"
    body += "</div>"
    checkPage(body, [
        Expected{"p", {0, 0, 300, 20}},
        Expected{"a", {40, 0, 60, 20}},
        Expected{"b", {0, 0, 40, 30}},
        Expected{"c", {100, 0, 60, 20}},
        Expected{"d", {120, 20, 180, 10}},
        Expected{"e", {160, 0, 20, 20}}])
}

// A positioned box in the middle of a line does not cut it.
#test
{
    var body: String
    body += "<div id='p' style='width:300px'><b id='a' style='display:inline-block;width:60px;height:20px'></b>"
    body += "<div id='b' style='position:absolute;width:5px;height:5px'></div><b id='c' style='display:inline-block;width:60px;height:20px'></b>"
    body += "</div>"
    checkPage(body, [
        Expected{"p", {0, 0, 300, 20}},
        Expected{"a", {0, 0, 60, 20}},
        Expected{"b", {0, 20, 5, 5}},
        Expected{"c", {60, 0, 60, 20}}])
}

// Boxes of a line stand on its baseline, above or below it by a length, or on its edges.
#test
{
    var body: String
    body += "<b id='a' style='display:inline-block;width:10px;height:40px'></b>"
    body += "<b id='b' style='display:inline-block;width:10px;height:10px;vertical-align:8px'></b>"
    body += "<b id='c' style='display:inline-block;width:10px;height:10px;vertical-align:-8px'></b>"
    body += "<b id='d' style='display:inline-block;width:10px;height:10px;vertical-align:top'></b>"
    body += "<b id='e' style='display:inline-block;width:10px;height:10px;vertical-align:bottom'></b>"
    body += "<b id='f' style='display:inline-block;width:10px;height:10px;vertical-align:middle'></b>"
    checkPage(body, [
        Expected{"a", {0, 0, 10, 40}},
        Expected{"b", {10, 22, 10, 10}},
        Expected{"c", {20, 38, 10, 10}},
        Expected{"d", {30, 0, 10, 10}},
        Expected{"e", {40, 38, 10, 10}},
        Expected{"f", {50, 35, 10, 10}}])
}

// Nested shifts of the baseline add up.
#test
{
    var body: String
    body += "<b id='a' style='display:inline-block;width:10px;height:10px'></b>"
    body += "<span style='vertical-align:6px'><b id='b' style='display:inline-block;width:10px;height:10px'></b>"
    body += "<span style='vertical-align:6px'><b id='c' style='display:inline-block;width:10px;height:10px'></b>"
    body += "</span></span>"
    checkPage(body, [
        Expected{"a", {0, 12, 10, 10}},
        Expected{"b", {10, 6, 10, 10}},
        Expected{"c", {20, 0, 10, 10}}])
}

// Flex items share the room by their factors, within their limits.
#test
{
    var body: String
    body += "<div id='p' style='display:flex;width:400px'><div id='a' style='flex:1;height:10px'></div><div id='b' style='flex:3;max-width:90px'></div>"
    body += "<div id='c' style='flex:0 0 60px'></div><div id='d' style='width:30px;margin:0 5px'></div></div>"
    body += "<div id='q' style='display:flex;width:200px'><div id='e' style='flex:0 1 200px;height:10px;padding:0 10px'></div>"
    body += "<div id='f' style='flex:0 2 200px;min-width:90px'></div><div id='g' style='flex:0 1 100px;overflow:hidden'><div id='' style='width:80px'></div>"
    body += "</div><div id='h' style='flex:0 1 100px'><div id='' style='width:80px'></div></div></div>"
    body += "<div id='r' style='display:flex;width:200px'><div id='i' style='flex-grow:.25;height:10px'></div>"
    body += "<div id='j' style='flex-grow:.25'></div></div>"
    checkPage(body, [
        Expected{"p", {0, 0, 400, 10}},
        Expected{"a", {0, 0, 210, 10}},
        Expected{"b", {210, 0, 90, 10}},
        Expected{"c", {300, 0, 60, 10}},
        Expected{"d", {365, 0, 30, 10}},
        Expected{"q", {0, 10, 200, 10}},
        Expected{"e", {0, 10, 26.67, 10}},
        Expected{"f", {26.67, 10, 90, 10}},
        Expected{"g", {116.67, 10, 3.33, 10}},
        Expected{"h", {120, 10, 80, 10}},
        Expected{"r", {0, 20, 200, 10}},
        Expected{"i", {0, 20, 50, 10}},
        Expected{"j", {50, 20, 50, 10}}])
}

// Items lie by their order and from the far end of a reversed row, and equal orders keep the one of the document.
#test
{
    var body: String
    body += "<div id='p' style='display:flex'><div id='a' style='order:2;width:10px;height:5px'></div><div id='b' style='width:20px'></div>"
    body += "<div id='c' style='order:-1;width:30px'></div><div id='d' style='width:40px'></div></div>"
    body += "<div id='q' style='display:flex;flex-direction:row-reverse'><div id='e' style='width:10px;height:5px'></div>"
    body += "<div id='f' style='width:20px'></div></div>"
    checkPage(body, [
        Expected{"p", {0, 0, 600, 5}},
        Expected{"a", {90, 0, 10, 5}},
        Expected{"b", {30, 0, 20, 5}},
        Expected{"c", {0, 0, 30, 5}},
        Expected{"d", {50, 0, 40, 5}},
        Expected{"q", {0, 5, 600, 5}},
        Expected{"e", {590, 5, 10, 5}},
        Expected{"f", {570, 5, 20, 5}}])
}

// Items stand across their line by their alignment, with their margins, and automatic margins come first.
#test
{
    var body: String
    body += "<div id='p' style='display:flex;height:60px'><div id='a' style='width:10px;margin:5px 0 9px'></div>"
    body += "<div id='b' style='width:10px;height:10px;margin:5px 0 9px;align-self:center'></div><div id='c' style='width:10px;height:10px;margin:5px 0 9px;align-self:flex-end'></div>"
    body += "<div id='d' style='width:10px;height:10px;margin:auto 0 5px'></div><div id='e' style='width:10px;height:10px;margin:auto 0 auto auto'></div>"
    body += "<div id='f' style='width:10px;max-height:25px'></div></div>"
    checkPage(body, [
        Expected{"p", {0, 0, 600, 60}},
        Expected{"a", {0, 5, 10, 46}},
        Expected{"b", {10, 23, 10, 10}},
        Expected{"c", {20, 41, 10, 10}},
        Expected{"d", {30, 45, 10, 10}},
        Expected{"e", {580, 25, 10, 10}},
        Expected{"f", {590, 0, 10, 25}}])
}

// Items align on their first baselines, and one without a line on its bottom edge.
#test
{
    var body: String
    body += "<div id='p' style='display:flex;align-items:baseline'><div id='a' style='padding-top:20px'><b style='display:inline-block;width:10px;height:10px'></b>"
    body += "</div><div id='b' style='width:10px;height:50px'></div><div id='c' style=''><b style='display:inline-block;width:10px;height:15px'></b>"
    body += "<br><b style='display:inline-block;width:10px;height:10px'></b></div></div>"
    checkPage(body, [
        Expected{"p", {0, 0, 600, 60}},
        Expected{"a", {0, 20, 10, 30}},
        Expected{"b", {10, 0, 10, 50}},
        Expected{"c", {20, 35, 10, 25}}])
}

// The lines of a wrapped row share the free height, and the last ones come first when it is reversed.
#test
{
    var body: String
    body += "<div id='a' style='display:flex;flex-wrap:wrap;align-content:stretch;width:100px;height:100px'><div id='a1' style='width:60px;height:10px'></div>"
    body += "<div id='a2' style='width:60px;height:10px'></div></div>"
    body += "<div id='b' style='display:flex;flex-wrap:wrap;align-content:center;width:100px;height:100px'><div id='b1' style='width:60px;height:10px'></div>"
    body += "<div id='b2' style='width:60px;height:10px'></div></div>"
    body += "<div id='c' style='display:flex;flex-wrap:wrap;align-content:space-between;width:100px;height:100px'><div id='c1' style='width:60px;height:10px'></div>"
    body += "<div id='c2' style='width:60px;height:10px'></div></div>"
    body += "<div id='d' style='display:flex;flex-wrap:wrap;align-content:space-around;width:100px;height:100px'><div id='d1' style='width:60px;height:10px'></div>"
    body += "<div id='d2' style='width:60px;height:10px'></div></div>"
    body += "<div id='e' style='display:flex;flex-wrap:wrap-reverse;align-content:flex-start;width:100px;height:100px'><div id='e1' style='width:60px;height:10px'></div>"
    body += "<div id='e2' style='width:60px;height:10px'></div></div>"
    checkPage(body, [
        Expected{"a", {0, 0, 100, 100}},
        Expected{"a1", {0, 0, 60, 10}},
        Expected{"a2", {0, 50, 60, 10}},
        Expected{"b", {0, 100, 100, 100}},
        Expected{"b1", {0, 140, 60, 10}},
        Expected{"b2", {0, 150, 60, 10}},
        Expected{"c", {0, 200, 100, 100}},
        Expected{"c1", {0, 200, 60, 10}},
        Expected{"c2", {0, 290, 60, 10}},
        Expected{"d", {0, 300, 100, 100}},
        Expected{"d1", {0, 320, 60, 10}},
        Expected{"d2", {0, 370, 60, 10}},
        Expected{"e", {0, 400, 100, 100}},
        Expected{"e1", {0, 490, 60, 10}},
        Expected{"e2", {0, 480, 60, 10}}])
}

// A column distributes its height, stretches its items, and its gaps and margins count.
#test
{
    var body: String
    body += "<div id='p' style='display:flex;flex-direction:column;height:200px;row-gap:10px;justify-content:space-between'><div id='a' style='height:20px;margin:5px 0'></div>"
    body += "<div id='b' style='height:20px;width:50px;align-self:center'></div><div id='c' style='height:20px;align-self:flex-end;padding:0 7px'></div>"
    body += "</div>"
    body += "<div id='q' style='display:flex;flex-direction:column-reverse;height:100px'><div id='d' style='flex:1'></div>"
    body += "<div id='e' style='height:30px;margin-bottom:10px'></div></div>"
    checkPage(body, [
        Expected{"p", {0, 0, 600, 200}},
        Expected{"a", {0, 5, 600, 20}},
        Expected{"b", {275, 95, 50, 20}},
        Expected{"c", {586, 180, 14, 20}},
        Expected{"q", {0, 200, 600, 100}},
        Expected{"d", {0, 240, 600, 60}},
        Expected{"e", {0, 200, 600, 30}}])
}

// A column with a height wraps, and one that has none, or only a minimum, does not.
#test
{
    var body: String
    body += "<div id='p' style='display:flex;flex-direction:column;flex-wrap:wrap;height:50px;width:200px;align-content:flex-start'><div id='a' style='width:30px;height:30px'></div>"
    body += "<div id='b' style='width:40px;height:30px'></div><div id='c' style='width:50px;height:10px'></div>"
    body += "</div>"
    body += "<div id='q' style='display:flex;flex-direction:column;min-height:80px'><div id='d' style='flex:1'></div>"
    body += "<div id='e' style='height:10px'></div></div>"
    checkPage(body, [
        Expected{"p", {0, 0, 200, 50}},
        Expected{"a", {0, 0, 30, 30}},
        Expected{"b", {30, 0, 40, 30}},
        Expected{"c", {30, 30, 50, 10}},
        Expected{"q", {0, 50, 600, 80}},
        Expected{"d", {0, 50, 600, 70}},
        Expected{"e", {0, 120, 600, 10}}])
}

// A nested container gives its items the height that its own container stretches it to.
#test
{
    var body: String
    body += "<div id='p' style='display:flex;height:90px'><div id='a' style='display:flex;flex-direction:column;width:100px'><div id='b' style='flex:1'></div>"
    body += "<div id='c' style='height:20px'></div></div><div id='d' style='display:flex;align-items:center'><div id='e' style='width:20px;height:20px'></div>"
    body += "</div></div>"
    checkPage(body, [
        Expected{"p", {0, 0, 600, 90}},
        Expected{"a", {0, 0, 100, 90}},
        Expected{"b", {0, 0, 100, 70}},
        Expected{"c", {0, 70, 100, 20}},
        Expected{"d", {100, 0, 20, 90}},
        Expected{"e", {100, 35, 20, 20}}])
}

// A container asks for the width of its items, bounded by the size they do not leave.
#test
{
    var body: String
    body += "<div id='p' style='position:absolute;display:flex;column-gap:4px'><div id='a' style='flex:0 1 50px;width:90px;height:3px'></div>"
    body += "<div id='b' style='width:30px;margin:0 6px'></div><div id='c' style='flex:0 0 40px'></div></div>"
    body += "<div id='q' style='position:absolute;top:20px;display:flex;flex-wrap:wrap'><div id='d' style='flex:0 1 50px;width:90px;height:3px'></div>"
    body += "</div>"
    checkPage(body, [
        Expected{"p", {0, 0, 140, 3}},
        Expected{"a", {0, 0, 50, 3}},
        Expected{"b", {60, 0, 30, 3}},
        Expected{"c", {100, 0, 40, 3}},
        Expected{"q", {0, 20, 90, 3}},
        Expected{"d", {0, 20, 50, 3}}])
}

// A positioned child of a flex container stands where its only item would be.
#test
{
    var body: String
    body += "<div id='p' style='display:flex;justify-content:center;align-items:flex-end;height:50px;width:200px;position:relative'><div id='a' style='position:absolute;width:20px;height:10px;margin-bottom:4px'></div>"
    body += "<div id='b' style='position:absolute;left:5px;width:20px;height:10px'></div></div>"
    checkPage(body, [
        Expected{"p", {0, 0, 200, 50}},
        Expected{"a", {90, 36, 20, 10}},
        Expected{"b", {5, 40, 20, 10}}])
}

// A line of a page without a modern type is as high as what stands on it. One of a page written in XML, or of a text that
// comes from the program, leaves room below the baseline for the face.
#test
{
    var body: String
    body += "<p id='a' style='margin:0;font-size:20px;line-height:30px'><b id='b' style='display:inline-block;width:9px;height:60px'></b>"
    body += "</p>"
    let tight = [Expected{"a", {0, 0, 600, 60}}, Expected{"b", {0, 0, 9, 60}}]
    checkPage(body, tight, "", "http://site.test/page.html?next=a.xhtml")
    checkPage(body, tight, "", "http://site.test/")

    for url in ["", "http://site.test/page.XHTML?old.html#top"]
    {
        var host: Testing.HeadlessHost
        let view = openHeadlessHtmlView(ref host, body, 600, 600)
        if url.count
        {
            Swag.require(view.setRemoteText(body, url, func(_, _: string)->String => {}))
        }

        discard host.render(view)
        Swag.require(view.layout.constBox(view.boxOfNode(view.elementById("a"))).rect.height > 63)
    }
}

// So is the one of a transitional document.
#test
{
    var body: String
    body += "<p id='a' style='margin:0;font-size:20px;line-height:30px'><b id='b' style='display:inline-block;width:9px;height:60px'></b>"
    body += "</p>"
    checkPage(body,
              [
                  Expected{"a", {0, 0, 600, 60}},
                  Expected{"b", {0, 0, 9, 60}}],
              "<!DOCTYPE html PUBLIC \"-//W3C//DTD XHTML 1.0 Transitional//EN\" \"http://www.w3.org/TR/xhtml1/DTD/xhtml1-transitional.dtd\">")
}

// The lines of a box follow it where its insets put it, so that it draws there.
#test
{
    var host:   Testing.HeadlessHost
    var source: String = "<!DOCTYPE html><html><body style='margin:0;height:4000px'>"
    source += "<p id='a' style='position:absolute;bottom:-3000px;margin:0;width:90px;background:#fff;color:#000'>Several words that take several lines</p></body></html>"
    let view = openHeadlessHtmlView(ref host, source, 200, 150)
    let box  = view.layout.constBox(view.boxOfNode(view.elementById("a")))
    Swag.require(box.rect.y > 2000 and box.lines.count > 2)
    Swag.require(box.lines[0].top == box.rect.y)

    view.scroll.setScrollPos(0, box.rect.y)
    let image = host.render(view)
    var dark: u32
    for x in 90
    {
        for y in 40
        {
            dark += image.pixelColor(x, y).r < 100 ? 1 : 0
        }
    }

    Swag.require(dark > 20)
}

// A text without a size takes no room and is not drawn.
#test
{
    var host: Testing.HeadlessHost
    let source = "<!DOCTYPE html><html><body style='margin:0;font-size:0'><p id='a' style='margin:0'>Nothing to see</p></body></html>"
    let view   = openHeadlessHtmlView(ref host, source, 200, 150)
    discard host.render(view)
    Swag.require(view.layout.constBox(view.boxOfNode(view.elementById("a"))).rect.height == 0)
}

// Puts a picture of 40 by 20 pixels where a page names the source `P`.
func withPicture(body: string)->String
{
    var result: String = body
    result.replace("src='P'", "src='data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAACgAAAAUCAIAAABwJOjsAAAAJElEQVR4nO3NMQEAAAgDILV/5xljDxRgMx1XesVisVgsFosLHjCnASdq4S4eAAAAAElFTkSuQmCC'")
    return result
}

// A picture keeps its ratio when its width is limited, by its own container and not by the one around it.
#test
{
    var body: String
    body += "<div id='a' style='width:30px'>"
    body += "<img id='b' src='P' style='max-width:100%'></div>"
    body += "<div id='c' style='float:left;width:20px'>"
    body += "<img id='d' src='P' style='max-width:100%;width:35px'></div>"
    checkPage(withPicture(body), [
        Expected{"a", {0, 0, 30, 15}},
        Expected{"b", {0, 0, 30, 15}},
        Expected{"c", {0, 15, 20, 10}},
        Expected{"d", {0, 15, 20, 10}}])
}

// A share of a height counts against a container that has one, and a limit on one side brings the other along.
#test
{
    var body: String
    body += "<div style='height:50px'>"
    body += "<img id='a' src='P' style='height:80%;display:block'></div>"
    body += "<div>"
    body += "<img id='b' src='P' style='height:80%;display:block'></div>"
    body += "<img id='c' src='P' style='display:block;min-width:60px'>"
    body += "<img id='d' src='P' style='display:block;max-height:5px'>"
    body += "<img id='e' src='P' style='display:block;min-height:30px;max-width:50px'>"
    checkPage(withPicture(body), [
        Expected{"a", {0, 0, 80, 40}},
        Expected{"b", {0, 50, 40, 20}},
        Expected{"c", {0, 70, 60, 30}},
        Expected{"d", {0, 100, 10, 5}},
        Expected{"e", {0, 105, 50, 30}}])
}

// The padding of a picture is inside a size that counts it, and its ratio is the one of what it shows.
#test
{
    var body: String
    body += "<img id='a' src='P' style='display:block;box-sizing:border-box;width:30px;padding:5px'>"
    body += "<img id='b' src='P' style='display:block;width:30px;padding:5px'>"
    checkPage(withPicture(body), [
        Expected{"a", {0, 0, 30, 20}},
        Expected{"b", {0, 20, 40, 25}}])
}

// A line of boxes stretches a picture that has no height of its own, which widens it.
#test
{
    var body: String
    body += "<div style='display:flex;height:40px'>"
    body += "<img id='a' src='P'>"
    body += "<img id='b' src='P' style='align-self:center'></div>"
    body += "<div style='display:flex;flex-direction:column;width:100px'>"
    body += "<img id='c' src='P'></div>"
    checkPage(withPicture(body), [
        Expected{"a", {0, 0, 80, 40}},
        Expected{"b", {80, 10, 40, 20}},
        Expected{"c", {0, 40, 100, 50}}])
}

// The margins, borders and paddings of an inline element take room along its line, and stand above and below its content
// without moving that line. An element inside it adds its own.
#test
{
    var body: String
    body += "<b id='a' style='display:inline-block;width:30px;height:10px'></b>"
    body += "<span id='s' style='margin:0 12px 0 8px;padding:6px 5px 4px 10px;border:2px solid red'>"
    body += "<b id='b' style='display:inline-block;width:20px;height:10px'></b>"
    body += "<i id='t' style='padding:0 3px;border-left:1px solid'>"
    body += "<b id='c' style='display:inline-block;width:10px;height:10px'></b></i></span>"
    body += "<b id='d' style='display:inline-block;width:5px;height:10px'></b>"
    checkPage(body, [
        Expected{"a", {0, 0, 30, 10}},
        Expected{"s", {38, 2, 56, 14}},
        Expected{"b", {50, 0, 20, 10}},
        Expected{"t", {70, 10, 17, 0}},
        Expected{"c", {74, 0, 10, 10}},
        Expected{"d", {106, 0, 5, 10}}])
}

// A line breaks before the start of an element, not after it, and the end of an element stays with what it holds.
#test
{
    var body: String
    body += "<div style='width:100px'>"
    body += "<b id='a' style='display:inline-block;width:70px;height:10px'></b>"
    body += "<span id='s' style='padding:1px 20px;background:red'>"
    body += "<b id='b' style='display:inline-block;width:20px;height:10px'></b></span></div>"
    body += "<div style='width:100px'>"
    body += "<b id='c' style='display:inline-block;width:50px;height:10px'></b>"
    body += "<span id='t' style='padding:1px 20px;background:red'>"
    body += "<b id='d' style='display:inline-block;width:20px;height:10px'></b>"
    body += "<b id='e' style='display:inline-block;width:20px;height:10px'></b></span></div>"
    checkPage(body, [
        Expected{"a", {0, 0, 70, 10}},
        Expected{"s", {0, 19, 60, 2}},
        Expected{"b", {20, 10, 20, 10}},
        Expected{"c", {0, 20, 50, 10}},
        Expected{"t", {0, 29, 90, 12}},
        Expected{"d", {70, 20, 20, 10}},
        Expected{"e", {0, 30, 20, 10}}])
}

// All that an element holds follows it to the top of the line or to its bottom.
#test
{
    var body: String
    body += "<b id='a' style='display:inline-block;width:10px;height:40px'></b>"
    body += "<span id='s' style='vertical-align:top;padding:1px;background:red'>"
    body += "<b id='b' style='display:inline-block;width:10px;height:6px'></b>"
    body += "<i id='t' style='padding:2px;background:red'>"
    body += "<b id='c' style='display:inline-block;width:10px;height:16px'></b></i></span>"
    body += "<span id='u' style='vertical-align:bottom;padding:1px;background:red'>"
    body += "<b id='d' style='display:inline-block;width:10px;height:6px'></b></span>"
    checkPage(body, [
        Expected{"a", {0, 0, 10, 40}},
        Expected{"s", {10, 15, 26, 2}},
        Expected{"b", {11, 10, 10, 6}},
        Expected{"t", {21, 14, 14, 4}},
        Expected{"c", {23, 0, 10, 16}},
        Expected{"u", {36, 39, 12, 2}},
        Expected{"d", {37, 34, 10, 6}}])
}

// A line is as wide as what ends it, so that a negative margin brings an aligned line back.
#test
{
    var body: String
    body += "<div style='width:100px;text-align:right'>"
    body += "<span id='s' style='margin-right:-20px;padding:1px;background:red'>"
    body += "<b id='a' style='display:inline-block;width:30px;height:10px'></b></span></div>"
    checkPage(body, [
        Expected{"s", {88, 9, 32, 2}},
        Expected{"a", {89, 0, 30, 10}}])
}

// An element that a block cuts shows its background on the lines before the block, beside it and after it.
#test
{
    var host: Testing.HeadlessHost
    let source = "<!DOCTYPE html><html><body style='margin:0'><span id='s' style='padding:0 5px;background:red'>One<div>Two</div>Three<div>Four</div>Five</span></body></html>"
    let view   = openHeadlessHtmlView(ref host, source, 300, 200)
    let node   = view.elementById("s")
    var opens  = 0_u32
    var closes = 0_u32
    var count  = 0_u32
    for ref box in view.layout.boxes
    {
        for fragment in box.fragments where fragment.node == node
        {
            count  += 1
            opens  += fragment.opens ? 1 : 0
            closes += fragment.closes ? 1 : 0
        }
    }

    Swag.require(count == 3 and opens == 1 and closes == 1)
}

// The background of an inline element is one surface: it has no gap between words, shows under the elements inside it, and is
// rounded where the element starts and ends.
#test
{
    var host:   Testing.HeadlessHost
    var source: String = "<!DOCTYPE html><html><body style='margin:0;padding:20px;font-size:16px;line-height:40px;background:#fff;color:#00f'>"
    source += "<span id='s' style='padding:4px 6px;border-radius:8px;background:#f00'>One two <b id='b'>three</b> four</span></body></html>"
    let view  = openHeadlessHtmlView(ref host, source, 300, 100)
    let rect  = borderRect(view, view.elementById("s"))
    let image = host.render(view)
    let row   = cast(s32, rect.y) + 2
    Swag.require(rect.height > 20 and rect.height < 32)
    for x in cast(s32, rect.x) + 8 until cast(s32, rect.right()) - 8
    {
        Swag.require(image.pixelColor(x, row).argb == 0xFFFF0000)
    }

    Swag.require(image.pixelColor(cast(s32, rect.x), cast(s32, rect.y)).argb == 0xFFFFFFFF)
    Swag.require(image.pixelColor(cast(s32, rect.x) + 1, cast(s32, rect.vertCenter())).argb == 0xFFFF0000)
}

// Spaces on both sides of the start of an element are one space.
#test
{
    var host:   Testing.HeadlessHost
    let source = "<!DOCTYPE html><html><body style='margin:0'><p>One <i> two</i></p><p>One <i>two</i></p><p style='white-space:pre-line'>One   <i>  two</i></p></body></html>"
    let view   = openHeadlessHtmlView(ref host, source, 300, 200)
    var widths: Array!{f32}
    for ref box in view.layout.boxes where box.lines.count
    {
        widths.add(box.lines[0].width)
    }

    Swag.require(widths.count == 3 and widths[0] == widths[1] and widths[1] == widths[2])
}

// The bytes of a character that Latin-1 takes for spaces do not end a class, a name or an attribute.
#test
{
    var host: Testing.HeadlessHost
    let source = "<!DOCTYPE html><html><style>.\u0420\u0420 { width:70px } #\u0420 { width:80px }</style><body><p class='x \u0420\u0420' id=a>1</p><p id=\u0420\u0420>2</p><p id=\u0420>3</p></body></html>"
    let view   = openHeadlessHtmlView(ref host, source, 300, 200)
    Swag.require(borderRect(view, view.elementById("a")).width == 70)
    Swag.require(view.elementById("\u0420\u0420") != HtmlNoNode)
    Swag.require(borderRect(view, view.elementById("\u0420")).width == 80)
}

// An escape puts in a name or a value what it could not hold otherwise.
#test
{
    var host:   Testing.HeadlessHost
    var source: String = "<!DOCTYPE html><html><style>.md\\:w { width:70px } .w-1\\/2:first-child { width:80px } #\\31 0 { width:90px } p[title=\"a]b\\\"\"] { width:100px }"
    source += "</style><body><p class='w-1/2' id='b'>1</p><p class='md:w' id='a'>2</p><p id='10'>3</p><p title='a]b&quot;' id='d'>4</p></body></html>"
    let view = openHeadlessHtmlView(ref host, source, 300, 200)
    Swag.require(borderRect(view, view.elementById("a")).width == 70)
    Swag.require(borderRect(view, view.elementById("b")).width == 80)
    Swag.require(borderRect(view, view.elementById("10")).width == 90)
    Swag.require(borderRect(view, view.elementById("d")).width == 100)
}

// Justification leaves the line that ends a paragraph alone, whatever white space, element or break ends it.
#test
{
    for ending in ["", " \n", "<b> </b>", "<br>", " <br> ", "<br>x"]
    {
        var host:   Testing.HeadlessHost
        var source: String = "<!DOCTYPE html><html><body style='margin:0;text-align:justify;width:100px'>"
        source += "<style>b { display:inline-block; width:20px; height:9px }</style><b></b> <b></b> <b></b> <b></b> <b id='a'></b> <b id='c'></b>"
        source += ending
        let view = openHeadlessHtmlView(ref host, source, 300, 200)
        let left = borderRect(view, view.elementById("a"))
        let next = borderRect(view, view.elementById("c"))
        Swag.require(left.x == 0 and left.y > 0 and next.y == left.y)
        Swag.require(next.x < 30, ending)
    }
}
