#global private

using Core, Gui

// The simulated drive: every question about it waits for the gate, then finds nothing.
var g_SilentDrive: String
var g_SilentGate:  Sync.Event
var g_SilentAsked: Swag.AtomicValue!{u32}

func simulatedExists(path: string)->bool
{
    if path.count < g_SilentDrive.count or not Path.equals(path[until g_SilentDrive.count], g_SilentDrive)
    {
        return Directory.exists(path)
    }

    g_SilentAsked.add(1)
    g_SilentGate.wait()
    return false
}

// A drive that does not answer is asked once for a whole history that stands on it. It holds
// neither the other drives nor the page, and the page does not move when it turns out to be away.
#test
{
    // A JIT executor runs inline, so a blocked drive requires the native test pass.
    if Swag.jit()
    {
        return
    }

    let root = Testing.tempFilePath("scope-home-volumes-", "")
    let live = Path.combine(root, "live")
    expect Directory.create(Path.combine(live, "folder"), recurse: true)
    defer discard catch Directory.delete(root, recurse: true)
    g_SilentDrive = Path.combine(root, "silent")
    g_SilentAsked.store(0)
    g_SilentGate.init(manual: true)
    let drives = Path.combine(root, "drives.txt")
    expect File.writeAllText(drives, Format.toString("%\n%\n", live, g_SilentDrive))

    var host: Testing.HeadlessHost
    let window = homeWindow(ref host, false)
    defer g_SilentGate.signal()
    let home = window.home
    completeHomeFolders(ref host, home)

    window.pinnedFolders.clear()
    window.systemPlaces.clear()
    window.exploredFolders.clear()
    window.recent.clear()
    window.recentOpened.clear()
    for i in 40
    {
        window.exploredFolders.add(Path.combine(g_SilentDrive, Format.toString("folder %", i)))
    }

    window.exploredFolders.insertAt(0, Path.combine(live, "folder"))
    for i in 5
    {
        window.recent.add(Path.combine(g_SilentDrive, Format.toString("film %.mkv", i)))
    }

    home.folders.exists = ref simulatedExists
    home.useDrives      = true
    home.driveList      = drives
    home.holdUntilWhole()
    home.refresh()
    host.pump()
    Swag.require(home.holding and not home.resumeButton.isLocallyVisible() and not home.placeTargets[0].isLocallyVisible())

    Threading.waitUntil("the answer of the live drive", func|host = ref host, home, live = ref live|()->bool
    {
        host.pump()
        let volume = home.folders.volumeOf(live.toString())
        return not home.folders.started and volume != null and volume.answered
    })

    // A pointer that already rests on a row shows nothing before the page.
    host.moveMouse(home.localToSurface(home.pictureRect(1).center()))
    Swag.require(home.hovered == 1 and not home.removeButton.isLocallyVisible())

    // The silent drive holds the page for the time of the hold alone, from its first frame.
    discard host.render(window)
    Swag.require(home.holding and home.holdTimer != null)
    host.fireTimer(home.holdTimer)
    discard host.render(window)
    Swag.require(not home.holding and home.resumeButton.isLocallyVisible() and home.removeButton.isLocallyVisible())
    host.moveMouse({1, 1})
    let places = home.places.count
    let height = home.layout().height
    Swag.require(places == 2 + ViewerHomeFolders.MaxRecent)
    for ref place in home.places
    {
        Swag.require(place.checked == (Path.equals(place.folder[until live.count], live)))
    }

    // A change of the history asks nothing more while the drive is silent.
    window.exploredFolders.removeAt(window.exploredFolders.count - 1)
    home.refresh()
    Threading.waitUntil("the second discovery", func|host = ref host, home|()->bool
    {
        host.pump()
        return not home.folders.started
    })
    Swag.require(g_SilentAsked.load() == 1)

    g_SilentGate.signal()
    completeHomeFolders(ref host, home)
    host.pump()
    Swag.require(g_SilentAsked.load() == 1)
    Swag.require(home.places.count == places and home.layout().height == height)
    for ref place in home.places
    {
        Swag.require(place.checked and place.available == Path.equals(place.folder[until live.count], live))
    }

    // Its files are not looked for.
    for ref row in home.rows
    {
        Swag.require(row.attempted and not row.texture.isValid())
    }
}
