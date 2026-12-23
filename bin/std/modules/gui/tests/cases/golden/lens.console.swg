#global private

using Swag, Core, Pixel

// The console journey of someone who does not know the stable names and does not want to type
// options: short handles, bare words, no dashes. Each step is one screenshot, and the palettes
// alternate between steps, each fixed once.

enum ConsoleImageFormat
{
    Png
    Jpeg
}

struct ConsoleAreaArguments
{
    #[CommandLine.ArgParams(help: "Seconds to wait before the capture.")]
    delay: u32
    #[CommandLine.ArgParams(help: "Also copy the picture to the clipboard.")]
    copy: bool
    #[CommandLine.ArgParams(help: "Format of the saved picture.")]
    format: ConsoleImageFormat
    #[CommandLine.ArgParams(help: "Show the mouse pointer in the picture, where it stood when the capture was taken.")]
    cursor: bool
}

struct ConsoleRecordArguments
{
    #[CommandLine.ArgParams(help: "Length of the recording.")]
    seconds: u32
    #[CommandLine.ArgParams(help: "Record the sound of the computer too.")]
    audio: bool
}

struct ConsoleSortArguments
{
    column:     u32
    descending: bool
}

struct ConsoleZoomArguments
{
    percent: u32
}

// Registers the commands of a capture tool and of a viewer, as their applications name them.
func consoleCommands(lens: *Lens.View, zoom: *u32)
{
    lens.addCatalogSource(func|zoom|(catalog) fail
    {
        let area: Commands.Invoke = func(_, arguments, _) fail
        {
            var input: ConsoleAreaArguments
            discard try CommandLine.parse(ref input, arguments)
        }

        let record: Commands.Invoke = func(_, arguments, _) fail
        {
            var input: ConsoleRecordArguments
            discard try CommandLine.parse(ref input, arguments)
        }

        let sort: Commands.Invoke = func(_, arguments, _) fail
        {
            var input: ConsoleSortArguments
            discard try CommandLine.parse(ref input, arguments)
        }

        let change: Commands.Invoke = func|zoom|(_, arguments, _) fail
        {
            var input: ConsoleZoomArguments
            discard try CommandLine.parse(ref input, arguments)
            deref zoom = input.percent
        }

        let capture: [2] Commands.Binding = [
            {spec: {name: "capture.screen.area", title: "Capture Area", description: "Grabs a rectangle of the screen that you select.", argumentHelp: "Delay in seconds, format, and whether to copy.", argumentType: #typeof(ConsoleAreaArguments)},              invoke: area},
            {spec: {name: "capture.screen.recordActiveWindow", title: "Record Active Window", description: "Films the window that has the focus.", argumentHelp: "Length in seconds, and whether to record audio.", argumentType: #typeof(ConsoleRecordArguments)}, invoke: record}]
        try catalog.add("capture", "Capture", capture)

        let viewer: [2] Commands.Binding = [
            {spec: {name: "scope.viewer.sort", title: "Sort Table", description: "Orders the rows of the table by one column.", argumentHelp: "Column to sort by, and the direction.", argumentRequired: true, argumentType: #typeof(ConsoleSortArguments)}, invoke: sort},
            {spec: {name: "scope.zoom", title: "Set Zoom", description: "Changes the magnification of the viewer.", argumentHelp: "Zoom in percent.", argumentRequired: true, argumentType: #typeof(ConsoleZoomArguments)},                                  invoke: change}]
        try catalog.add("scope", "Viewer", viewer)
    })
}

// Step 1: a handle alone is a search, which lists what it may mean, in Encre.
#[Swag.TestTag("golden")]
#test
{
    var zoom: u32
    var host: Testing.HeadlessHost
    host.setup(800, 560)
    let lens = Lens.View.create(ref host.root)
    consoleCommands(lens, ref zoom)
    lens.open(">area")

    var image = host.renderSettled(ref host.root)
    Pixel.Testing.assertImageGolden(ref image, "lens.console.search.ink")
}

// Step 2: `sort 2 desc` is `scope.viewer.sort --column=2 --descending=true`, in Papier.
#[Swag.TestTag("golden")]
#test
{
    var zoom: u32
    var host: Testing.HeadlessHost
    host.setup(800, 560)
    host.theme.setLight()
    host.notify(.ThemeChanged)
    let lens = Lens.View.create(ref host.root)
    consoleCommands(lens, ref zoom)
    lens.open(">sort 2 desc")
    Swag.require(lens.chosenEntry()!.arguments.count == 2)

    var image = host.renderSettled(ref host.root)
    Pixel.Testing.assertImageGolden(ref image, "lens.console.sort.paper")
}

// Step 3: two words name the command, then a number, an enum value and a bool, in Encre.
#[Swag.TestTag("golden")]
#test
{
    var zoom: u32
    var host: Testing.HeadlessHost
    host.setup(800, 560)
    let lens = Lens.View.create(ref host.root)
    consoleCommands(lens, ref zoom)
    lens.open(">screen area 3 jpeg copy")
    Swag.require(lens.chosenEntry()!.arguments.count == 3)

    var image = host.renderSettled(ref host.root)
    Pixel.Testing.assertImageGolden(ref image, "lens.console.area.ink")
}

// Step 4: the humps of a camel-case name, `raw`, name `recordActiveWindow`, in Papier.
#[Swag.TestTag("golden")]
#test
{
    var zoom: u32
    var host: Testing.HeadlessHost
    host.setup(800, 560)
    host.theme.setLight()
    host.notify(.ThemeChanged)
    let lens = Lens.View.create(ref host.root)
    consoleCommands(lens, ref zoom)
    lens.open(">raw 30 audio")
    Swag.require(lens.chosenEntry()!.bindId == "capture.screen.recordActiveWindow")

    var image = host.renderSettled(ref host.root)
    Pixel.Testing.assertImageGolden(ref image, "lens.console.record.paper")
}

// Step 5: Tab on a handle writes the stable name and offers the options, in Encre.
#[Swag.TestTag("golden")]
#test
{
    var zoom: u32
    var host: Testing.HeadlessHost
    host.setup(800, 560)
    let lens = Lens.View.create(ref host.root)
    consoleCommands(lens, ref zoom)
    lens.open(">raw")
    Swag.require(lens.completeCommandLine())

    var image = host.renderSettled(ref host.root)
    Pixel.Testing.assertImageGolden(ref image, "lens.console.tab.ink")
}

// Step 6: a shortened option name that fits two options is declined, and says why, in Papier.
#[Swag.TestTag("golden")]
#test
{
    var zoom: u32
    var host: Testing.HeadlessHost
    host.setup(800, 560)
    host.theme.setLight()
    host.notify(.ThemeChanged)
    let lens = Lens.View.create(ref host.root)
    consoleCommands(lens, ref zoom)
    lens.open(">screen area --c 3")

    var image = host.renderSettled(ref host.root)
    Pixel.Testing.assertImageGolden(ref image, "lens.console.ambiguous.paper")
}

// Step 6b: an option that waits for its value opens the values it takes, and the one given before
// it shows its own, in Encre.
#[Swag.TestTag("golden")]
#test
{
    var zoom: u32
    var host: Testing.HeadlessHost
    host.setup(800, 640)
    let lens = Lens.View.create(ref host.root)
    consoleCommands(lens, ref zoom)
    lens.open(">capture.screen.area --delay 3 --format ")
    Swag.require(lens.chosenEntry()!.title == "Png")

    var image = host.renderSettled(ref host.root)
    Pixel.Testing.assertImageGolden(ref image, "lens.console.value.ink")
}

// Step 7: Enter runs the stable line, and a toast answers with it, in Encre.
#[Swag.TestTag("golden")]
#test
{
    var zoom: u32
    var host: Testing.HeadlessHost
    host.setup(800, 300)
    let lens = Lens.View.create(ref host.root)
    consoleCommands(lens, ref zoom)
    lens.open(">z 150")
    lens.runChosen()
    Swag.require(zoom == 150)

    var image = host.renderSettled(ref host.root)
    Pixel.Testing.assertImageGolden(ref image, "lens.console.result.ink")
}

// Step 8: `>` alone lists the line just run, in its stable form, ready to run again, in Papier.
#[Swag.TestTag("golden")]
#test
{
    var zoom: u32
    var host: Testing.HeadlessHost
    host.setup(800, 560)
    host.theme.setLight()
    host.notify(.ThemeChanged)
    let lens = Lens.View.create(ref host.root)
    consoleCommands(lens, ref zoom)
    lens.open(">zoom 150")
    lens.runChosen()
    lens.open(">")

    var image = host.renderSettled(ref host.root)
    Pixel.Testing.assertImageGolden(ref image, "lens.console.history.paper")
}
