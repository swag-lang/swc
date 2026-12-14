#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel, Gui

// The home is a page of what was read lately: the last file as a card with its picture, how far
// it was read and the action that takes it up again; the files before it as tiles with their
// pictures and times. The places stand beside the reading, in sections. The tile under the pointer
// is ringed and offers its removal. One picture at rest and one in use.
#[Swag.TestTag("golden")]
#test
{
    let light  = true
    var host:  Testing.HeadlessHost
    let window = homeWindow(ref host, light, height: 720, fixedVideoPreview: true)
    var point: ViewerResumePoint
    point.file     = window.recent[0]
    point.progress = 0.38
    window.resumePoints.add(#move point)
    window.home.refresh()

    let home = window.home
    Swag.require(home.isLocallyVisible() and home.rows.count == 6 and home.places.count == 2)
    Swag.require(ViewerHome.openedText(home.rows[0].opened, HomeNow) == "17:42")
    Swag.require(ViewerHome.openedText(home.rows[3].opened, HomeNow) == appStrings().home_Yesterday)
    Swag.require(Format.toString(appStrings().home_ResumeShare, 38) == home.resumeButton.text())
    Swag.require(home.restartButton.isLocallyVisible() and home.clearButton.isLocallyVisible())
    Swag.require(not home.openButton.isLocallyVisible() and not home.exploreButton.isLocallyVisible())
    Swag.require(home.openButton.text() == appStrings().home_OpenFile)

    // Every part shares the left edge of the column, and the Clear menu ends the tiles' label.
    let place = home.layout()
    Swag.require(place.hero.x == place.column.x and place.recentLabel.x == place.column.x)
    Swag.require(home.pictureRect(1).x == place.column.x and home.placeRect(0).x + ViewerHome.PlaceInset == place.places.x)
    Swag.require(home.clearButton.position.right() == place.recentLabel.right())
    Swag.require(place.sideActions and place.places.x == place.column.right() + ViewerHome.PlacesGap)
    Swag.require(home.resumeButton.position.x == place.heroText.x)

    // The direct actions head the places as rows of the list, under a label level with the card's,
    // and the invitation to drop is their foot.
    let openRow = home.actionRect(0)
    Swag.require(openRow.y == place.actions and place.actions == place.heroLabel.bottom() + ViewerHome.LabelGap)
    Swag.require(openRow.x == home.placeRect(0).x and home.actionRect(1).y == openRow.bottom())
    Swag.require(place.line > home.actionRect(1).bottom() and place.places.y > place.line)
    Swag.require(host.mouseTargetAt(home.localToSurface(openRow.center())) == home)
    for index in 1 until home.rows.count
    {
        Swag.require(home.rows[index].attempted)
    }

    var rest = host.renderSettled(window)
    assertScopeImageGolden(ref rest, "home.paper")

    host.moveMouse(home.localToSurface(home.rowRect(2).center()))
    Swag.require(home.hovered == 2 and home.pointerIn and home.removeButton.isLocallyVisible())
    home.invalidate()
    var hover = host.render(window)
    assertScopeImageGolden(ref hover, "home.hover.paper")
}
