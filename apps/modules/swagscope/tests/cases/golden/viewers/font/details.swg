#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

func pictureDetails(light: bool, command, argument, golden: string)
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fontFixturePath(), light, 1200, 760)
    let view   = assume cast(*Typeface.Panel, window.currentView)
    completeViewerBackgroundLoad(ref host, ref view.load)
    view.document.showCharacter('ب')
    view.document.sendCommandEvent(command, [argument])
    host.finishAnimations()

    var image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, golden)
}

// The detail panel beside the map, on a composite glyph and on a block with a hole in it.
#[Swag.TestTag("golden")]
#test
{
    pictureDetails(true, "scope.font.glyph.inspect", "character: U+0628", "viewer.font.glyph.paper")
    pictureDetails(false, "scope.font.coverage", "block: Arabic", "viewer.font.block")
}
