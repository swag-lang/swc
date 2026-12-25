#global private

using Core, Pixel

// A column flex container with room to spare packs its items by `justify-content`, which is how a
// shape anchors its text at the middle or the bottom.
#test
{
    let source = """

        <style>
        body { margin: 0; background: white }
        .box { position: absolute; top: 10px; width: 30px; height: 100px; display: flex; flex-direction: column; background: yellow }
        .item { height: 20px; background: red }
        #top { left: 0 }
        #mid { left: 40px; justify-content: center }
        #end { left: 80px; justify-content: flex-end }
        #spread { left: 120px; justify-content: space-between }
        </style>
        <div class=box id=top><div class=item></div></div>
        <div class=box id=mid><div class=item></div></div>
        <div class=box id=end><div class=item></div></div>
        <div class=box id=spread><div class=item></div><div class=item></div></div>

        """
    let image  = expect HtmlView.renderFixedImage(source, {160, 120}, {0, 0, 160, 120}, 1)
    let red    = Color.fromArgb(Argb.Red)
    let yellow = Color.fromArgb(Argb.Yellow)

    // The first item sits at the start, in the middle, or at the end of its column.
    Swag.require(image.pixelColor(10, 15) == red and image.pixelColor(10, 35) == yellow)
    Swag.require(image.pixelColor(50, 45) == yellow and
                 image.pixelColor(50, 55) == red and
                 image.pixelColor(50, 75) == yellow)
    Swag.require(image.pixelColor(90, 85) == yellow and
                 image.pixelColor(90, 95) == red and
                 image.pixelColor(90, 105) == red)

    // Space between pins the first item to the top and the last to the bottom.
    Swag.require(image.pixelColor(130, 15) == red and
                 image.pixelColor(130, 60) == yellow and
                 image.pixelColor(130, 105) == red)
}
