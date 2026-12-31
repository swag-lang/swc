#global #[Swag.StrictSafety]
#global private

using Core, Gui, Pixel

// Local credentials can be replaced and removed without touching the checkout.
#test
{
    let folder = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("scope-tmdb-options-%", Guid64.random()))
    defer catch Directory.delete(folder, recurse: true)
    let token = "aaa.bbb.cccccccccccccccc"
    let key   = "0123456789abcdef0123456789abcdef"
    Swag.require(validTMDBToken(token) and validTMDBKey(key))
    expect saveTMDBCredentials(folder, token, key, false)
    Swag.require(tmdbStoredCredential("tmdb.token", folder) == token)
    Swag.require(tmdbStoredCredential("tmdb.key", folder) == key)
    expect saveTMDBCredentials(folder, "", "", true)
    Swag.require(tmdbStoredCredential("tmdb.token", folder).isEmpty())
    Swag.require(tmdbStoredCredential("tmdb.key", folder).isEmpty())
}

private func optionsGrid(wnd: *Wnd)->maybe *PropertiesCtrl
{
    if wnd is PropertiesCtrl as grid
    {
        return grid
    }

    for child in wnd.children
    {
        if let grid = optionsGrid(child)
        {
            return grid
        }
    }

    return null
}

private func optionsGroup(grid: *PropertiesCtrl, name: string)->*PropertiesItem
{
    for it in grid.properties.items
    {
        let item = unwrap it
        if item.flags.has(.Group) and item.typeValue.name == name
        {
            return item
        }
    }

    Swag.require(false, name)
    unreachable
}

// The options page starts with its groups folded, opens them as the reader left them, and the
// window keeps that state with its settings.
#test
{
    var host: Testing.HeadlessHost
    host.setup(1100, 860)
    registerAppStrings(ref host.app.resources)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    var media  = ScopeMediaOptions{onlineMovies: true, onlineMusic: true,
                                   movieDetection: Viewers.Film.MovieDetectionSettings.defaults()}

    var dialog  = window.createGeneralOptionsDialog(ref media)
    var grid    = unwrap optionsGrid(dialog)
    let shadows = optionsGroup(grid, "shadows")
    Swag.require(not shadows.flags.has(.Expanded))
    grid.properties.setItemExpanded(shadows, true)
    Swag.require(window.optionGroups.contains("+"))
    dialog.surface?.destroy()

    dialog = window.createGeneralOptionsDialog(ref media)
    grid   = unwrap optionsGrid(dialog)
    Swag.require(optionsGroup(grid, "shadows").flags.has(.Expanded))
    Swag.require(not optionsGroup(grid, "volumetricFog").flags.has(.Expanded))
    dialog.surface?.destroy()
}

// Every section one can go to shows a glyph.
#test
{
    var host: Testing.HeadlessHost
    host.setup(1100, 860)
    defer host.shutdown()
    registerAppStrings(ref host.app.resources)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    var media = ScopeMediaOptions{onlineMovies: true, onlineMusic: true,
                                 movieDetection: Viewers.Film.MovieDetectionSettings.defaults()}
    let dialog = window.createGeneralOptionsDialog(ref media)
    defer dialog.surface?.destroy()
    let grid = unwrap optionsGrid(dialog)
    for row in grid.list.lineCount()
    {
        let line = unwrap grid.list.lineAt(row)
        if line.userData0 != null and line.userData2 == null
        {
            Swag.require(line.items[0]!.icon.isValid(), line.items[0]!.name.text)
        }
    }
}

// The option list grows as the renderer gains settings. Its scroll range must still reach
// the last row, including when a group above it closes while the reader is at the bottom.
#test
{
    var host: Testing.HeadlessHost
    host.setup(1100, 860)
    defer host.shutdown()
    registerAppStrings(ref host.app.resources)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    var media = ScopeMediaOptions{onlineMovies: true, onlineMusic: true,
                                 movieDetection: Viewers.Film.MovieDetectionSettings.defaults()}
    let dialog = window.createGeneralOptionsDialog(ref media)
    defer dialog.surface?.destroy()
    dialog.applyLayout()
    let grid   = unwrap optionsGrid(dialog)
    Swag.require(grid.properties.clientRect().width > grid.list.clientRect().width)
    let scroll = grid.properties.scrollWnd
    let fog    = optionsGroup(grid, "volumetricFog")
    let lights = optionsGroup(grid, "globalIllumination")
    grid.properties.setItemExpanded(fog, true)
    grid.properties.setItemExpanded(lights, true)
    dialog.applyLayout()
    let full = scroll.scrollSize.y
    let page = scroll.clientRect().height
    Swag.require(full > page and page > 0 and scroll.scrollPosition().y == 0)
    scroll.setScrollPos(0, full)
    Swag.require(scroll.scrollPosition().y == full - page)

    grid.properties.setItemExpanded(fog, false)
    dialog.applyLayout()
    Swag.require(scroll.scrollSize.y < full and scroll.scrollSize.y > page)
    Swag.require(scroll.scrollPosition().y == scroll.scrollSize.y - page)
    Swag.require(scroll.scrollTarget() == scroll.scrollPosition())

    grid.properties.setItemExpanded(fog, true)
    dialog.applyLayout()
    Swag.require(scroll.scrollSize.y == full)
    scroll.setScrollPos(0, full)
    Swag.require(scroll.scrollPosition().y == full - page)
}
