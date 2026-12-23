#global internal

using Swag, Core, Pixel

const LensOpen     = "test.lens.open"
const LensSave     = "test.lens.save"
const LensTheme    = "test.lens.theme"
const LensHidden   = "test.lens.hidden"
const LensDisabled = "test.lens.disabled"
const LensCapture  = "test.lens.capture"
const LensArrow    = "test.lens.arrow"

// The lines of a small document a source answers from.
const LensLines: [5] string = ["if not .centerGroup {", "let group = .centerGroup", "return", "else if .fillCenterGroup {", "var width: f32"]

// Answers the command state of the test commands the way an application's actions do.
func lensCommandState(_: *Wnd, evt: IEvent)->bool
{
    if evt is CommandStateEvent as state where state.kind == .Compute
    {
        switch state.id
        {
        case LensOpen:     state.name = "Open…"
        case LensSave:     state.name = "Save as Image…"
        case LensTheme:    state.name = "Center Theme"
        case LensHidden:   state.name = "Hidden Command"
        case LensDisabled: state.name = "Center Disabled"
        case LensCapture:  state.name = "Capture Area"
        case LensArrow:    state.name = "Arrow"
        default:           return false
        }

        state.updatedFields.add(.Name)
        if state.id == LensSave
        {
            state.updatedFields.add(.Shortcut)
            state.shortcut = "Ctrl S"
        }

        if state.id == LensTheme
        {
            state.updatedFields.add(.Checked)
            state.checked = true
        }

        if state.id == LensHidden
        {
            state.updatedFields.add(.Hidden)
            state.hidden = true
        }

        if state.id == LensDisabled
        {
            state.updatedFields.add(.Disabled | .Reason)
            state.disabled = true
            state.reason   = "Nothing selected"
        }

        state.accepted = true
        return true
    }

    return false
}

// Builds a lens over the host root, with commands in two families and a source of lines.
func lensSetup(host: *Testing.HeadlessHost)->*Lens.View
{
    host.root.backgroundStyle = .Window
    host.root.hookOnEvent     = ref lensCommandState

    with let lens = Lens.View.create(ref host.root)
    {
        .addCommands("File", [LensOpen, LensSave, LensHidden])
        .addCommands("View", [LensTheme, LensDisabled])
        .addSource(.Line, func(results)
        {
            var section: maybe *Lens.Section
            for line, index in LensLines
            {
                var found = Lens.match(results.folded, line)
                if not found.matched
                {
                    continue
                }

                if not section
                {
                    section = results.addSection("In this file")
                }

                with let entry = section.addEntry(line, #move found)
                {
                    .lead      = Format.toString("%", index + 37)
                    .monoTitle = true
                }
            }

            if section
            {
                section.count = cast(u32, section.entries.count)
            }
        })
    }

    return lens
}

func lensFooterActionPosition(lens: *Lens.View)->Math.Point
{
    let metrics = lens.themeMetrics()
    let bounds  = lens.clientRect()
    let top     = lens.input.position.y
    let width   = Math.min(metrics.lens_Width, bounds.width - 2 * metrics.floating_Inset)
    let last    = lens.rows.back()
    let content = last.top + last.height + metrics.lens_RowInset
    let fixed   = metrics.lens_InputHeight + metrics.lens_FooterHeight + 2 * metrics.separator_HairlineSize
    let room    = Math.max(Math.min(bounds.height * metrics.lens_MaxHeightRatio, bounds.height - metrics.floating_Inset - top), fixed)
    let height  = Math.min(fixed + content, room)
    return {bounds.horzCenter() + width * 0.5 - metrics.lens_TextInset - metrics.keycap_Padding,
            top + height - metrics.lens_FooterHeight * 0.5}
}

// Adds to `results` the ways of viewing a file as one row of segments, the second in force and
// the third unavailable; choosing one writes its index in `chosen`.
func addViewAsSection(results: *Lens.Results, chosen: *u64)
{
    let views = results.addSection("View As")
    views.inline = true
    for title, index in ["Code", "Plain Text", "Hexadecimal", "Binary"]
    {
        with let entry = views.addEntry(title)
        {
            .checked  = index == 1
            .disabled = index == 2
            .run      = func|chosen, index|() { deref chosen = index }
        }
    }
}

// The arguments of `test.open`.
struct LensOpenArguments
{
    path:     String
    readOnly: bool
}

// Answers the state of a command that takes a document path, and records the arguments it receives.
func lensConsoleHost(host: *Testing.HeadlessHost, received: *Array!{String})
{
    host.root.hookOnEvent = func|received|(_, evt)
    {
        if evt is CommandStateEvent as state where state.kind == .Compute and state.id == "test.open"
        {
            state.name             = "Open Document"
            state.help             = "Open a document in this window."
            state.argumentHelp     = "Use the absolute document path, then readOnly: true to open it without changes."
            state.argumentType     = #typeof(LensOpenArguments)
            state.argumentRequired = true
            state.updatedFields.add(.Name)
            state.accepted = true
            return true
        }

        if evt is CommandEvent as command where command.id == "test.open"
        {
            deref received = command.arguments
            return true
        }

        return false
    }
}

// Supplies the contextual examples of `test.open` that automation discovers: the recent files.
func lensConsoleExamples(lens: *Lens.View, root: *Wnd)
{
    lens.addSource(.Action, func|root|(results)
    {
        if not results.collectingCommands
        {
            return
        }

        let section = results.addSection("Recent Files")
        for path in ["/tmp/example.txt", "/tmp/release notes.md"]
        {
            with let entry = section.addEntry(path)
            {
                .bindId = "test.open"
                .target = root
                .arguments.add(Format.toString("path: %", path))
            }
        }
    })
}

// The zoom a test view answers with after a command of its own has run.
struct LensZoomRecord
{
    zoom: s32
}

// The arguments of `test.view.zoom`.
struct LensZoomArguments
{
    zoom: s32
}

// Registers one view target, "Model View", whose commands set and read `zoom`; its reset is
// declined while `zoom` is zero.
func lensCatalogSource(lens: *Lens.View, zoom: *s32)
{
    lens.addCatalogSource(func|zoom|(catalog) fail
    {
        let set: Commands.Invoke = func|zoom|(_, arguments, receive) fail
        {
            var input: LensZoomArguments
            discard try Commands.parse(ref input, arguments)
            deref zoom = input.zoom
            if receive
            {
                try receive(LensZoomRecord{zoom: input.zoom})
            }
        }

        let get: Commands.Invoke = func|zoom|(_, _, receive) fail
        {
            if receive
            {
                try receive(LensZoomRecord{zoom: deref zoom})
            }
        }

        let reset: Commands.Invoke = func|zoom|(_, _, _) fail
        {
            deref zoom = 0
        }

        let bindings: [3] Commands.Binding = [
            {spec: {name: "test.view.zoom", title: "Set View Zoom", description: "Changes the zoom of the test view.", argumentHelp: "Use zoom: with a whole percentage.", argumentRequired: true}, invoke: set},
            {spec: {name: "test.view.status", title: "View Status", description: "Reads the zoom of the test view."}, invoke: get},
            {spec: {name: "test.view.reset", title: "Reset View Zoom", description: "Brings the zoom of the test view back to 100 percent."}, disabled: deref zoom == 0, reason: "The zoom is already reset.", invoke: reset}]
        try catalog.add("view.1", "Model View", bindings)
    })
}

enum LensFogQuality
{
    Low
    High
}

// The render settings of a test view, one level down from its own.
struct LensRenderSettings
{
    globalIllumination: bool = true
    volumetricFog:      bool
    fogQuality:         LensFogQuality
}

// The settings of a test view, read and changed by reflection.
struct LensViewSettings
{
    #[CommandLine.ArgParams(help: "Whether the grid shows.")]
    gridVisible: bool
    render:      LensRenderSettings
}

// Owns the settings of a test view and adopts their changes.
struct LensSettingsOwner
{
    settings: LensViewSettings
    adopted:  u32
}

impl Commands.IAdoptSettings for LensSettingsOwner
{
    mtd impl adoptSettings(changed: any) fail
    {
        if changed is LensViewSettings as settings
        {
            .settings = deref settings
            .adopted  += 1
        }
    }
}

// Registers the settings of `owner` as the commands `test.settings.get` and `test.settings.set`
// of the view target "view.1".
func lensSettingsSource(lens: *Lens.View, owner: *LensSettingsOwner)
{
    lens.addCatalogSource(func|owner|(catalog) fail
    {
        try Commands.addSettings(catalog, "view.1", "Model View", "test.settings", ref owner.settings, owner, "View Settings", "Change View Settings")
    })
}
