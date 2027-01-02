#global #[Swag.StrictSafety]
#global private

using Core, Pixel

// A row span ends with its row group, and zero spans the rest of that group.
#test
{
    let source = """

        <style>
        body { margin: 0; background: white }
        table { border-collapse: collapse; border-spacing: 0; width: 100px }
        td { padding: 0; height: 20px; width: 50px; line-height: 20px; font-size: 10px }
        #zero, #long { background: red }
        </style>
        <table>
        <tbody><tr><td id=zero rowspan=0></td><td></td></tr><tr><td></td></tr><tr><td></td></tr></tbody>
        <tbody><tr><td id=long rowspan=9></td><td></td></tr><tr><td></td></tr></tbody>
        <tbody><tr><td></td><td></td></tr></tbody>
        </table>

        """
    let image  = expect HtmlView.renderFixedImage(source, {120, 160}, {0, 0, 120, 160}, 1)
    let red    = Color.fromArgb(Argb.Red)
    let white  = Color.fromArgb(Argb.White)
    Swag.require(image.pixelColor(10, 10) == red)
    Swag.require(image.pixelColor(10, 50) == red)
    Swag.require(image.pixelColor(10, 70) == red)
    Swag.require(image.pixelColor(10, 90) == red)
    Swag.require(image.pixelColor(10, 110) == white)
    Swag.require(image.pixelColor(70, 70) == white)
}
