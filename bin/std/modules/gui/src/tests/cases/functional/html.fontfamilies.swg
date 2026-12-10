#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// Named CSS font families match without regard to case, including quoted and fallback names.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 360)
    let source = "<style>#mono{font-family:'Courier New'} #serif{font:italic 18px \"Georgia\"} #stack{font-family:'Unavailable Face',CaMbRiA}</style><p id='mono'>Mono</p><p id='serif'>Serif</p><p id='stack'>Fallback</p>"
    let view   = HtmlView.createText(ref host.root, source)
    view.resize(640, 360)
    view.applyLayout()
    view.rebuild()
    Swag.require(view.layout.styleOfNode(view.elementById("mono")).fontFamily == .Mono)
    let serifStyle = view.layout.styleOfNode(view.elementById("serif"))
    Swag.require(serifStyle.fontFamily == .Serif and serifStyle.fontFace == "Georgia")
    Swag.require(view.layout.styleOfNode(view.elementById("stack")).fontFamily == .Serif)
}

// HTML's generic serif face uses an installed serif when system-font access is enabled.
#test
{
    FontFamily.setSystemFontAccess(true)
    defer FontFamily.setSystemFontAccess(false)

    var host: Testing.HeadlessHost
    host.setup(640, 360)
    let view = HtmlView.createText(ref host.root, "<p id='serif' style='font:italic 18px Georgia'>Serif</p><p id='generic' style='font:italic 18px serif'>Generic</p>")
    view.resize(640, 360)
    view.applyLayout()
    view.rebuild()

    var expected: maybe *Font = null
    let georgia = FontFamily.findSystemFont("Georgia")
    if let typeFace = catch FontFamily.createTypeFace(georgia, .Italic) orelse null
    {
        expected = host.theme.createFont(typeFace, 18)
    }
    else
    {
        for candidate in ["Times New Roman", "Liberation Serif", "DejaVu Serif", "Noto Serif"]
        {
            let installed = FontFamily.findSystemFont(candidate)
            if let typeFace = catch FontFamily.createTypeFace(installed, .Italic) orelse null
            {
                expected = host.theme.createFont(typeFace, 18)
                break
            }
        }
    }

    if expected != null
    {
        let style = view.layout.styleIndexOf(view.elementById("serif"))
        Swag.require(view.layout.font(style) == expected)
    }

    var genericExpected: maybe *Font = null
    for candidate in ["Times New Roman", "Liberation Serif", "DejaVu Serif", "Noto Serif"]
    {
        let installed = FontFamily.findSystemFont(candidate)
        if let typeFace = catch FontFamily.createTypeFace(installed, .Italic) orelse null
        {
            genericExpected = host.theme.createFont(typeFace, 18)
            break
        }
    }

    if genericExpected != null
    {
        let style = view.layout.styleIndexOf(view.elementById("generic"))
        Swag.require(view.layout.font(style) == genericExpected)
    }
}
