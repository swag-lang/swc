#global internal
#global namespace Viewers.MarkdownText

using Core, Gui

const ConfigureReading = "scope.markdown.configure"

private enum ReadingWidth { Narrow, Medium, Wide, Fluid }
private enum ReadingTheme { App, GitHub, Newsprint, Night, Pixyll, Whitey }

internal const ReadingWidths = [ReadingWidth.Narrow, .Medium, .Wide, .Fluid]
internal const ReadingThemes = [ReadingTheme.App, .GitHub, .Newsprint, .Night, .Pixyll, .Whitey]

struct ReadingOptions
{
    #[CommandLine.ArgParams(help: "Width of the text.")]
    width: ReadingWidth

    #[CommandLine.ArgParams(help: "Look of the document.")]
    theme: ReadingTheme

    #[CommandLine.ArgParams(help: "Zoom, in whole percent.")]
    zoom: u32
}

impl ZoomButton
{
    mtd applyReadingOptions(arguments: [..] const string)
    {
        var options: ReadingOptions
        let parsed = catch Commands.parse(ref options, arguments)
        {
            return
        }
        if parsed.isSet(ref options.zoom)
        {
            .applyZoom(options.zoom)
        }

        if parsed.isSet(ref options.width) or parsed.isSet(ref options.theme)
        {
            if parsed.isSet(ref options.width)
            {
                g_ViewerSettings.widthIndex = cast(u32, options.width)
            }

            if parsed.isSet(ref options.theme)
            {
                g_ViewerSettings.themeIndex = cast(u32, options.theme)
            }

            let appearance = g_ViewerSettings.themeIndex
            applyViewerStyle(.view, appearance, g_ViewerSettings.widthIndex, .zoomPercent, applyColors: parsed.isSet(ref options.theme))
            if parsed.isSet(ref options.theme)
            {
                .outline?.setDocumentThemeColors(viewerColors(appearance))
                .services.informationChanged(.view)
            }

            catch g_App.saveState()
        }
    }

    mtd describeReadingCommands(entries: *Viewer.LensEntries)
        where entries.invoke keeps me
    {
        entries.addArgumentCommand(ConfigureReading, appStrings().cmd_Options, .Options, func|zoom = me|(args) { zoom.applyReadingOptions(args) }, list: false, argumentHelp: "Use width: with Narrow, Medium, Wide or Fluid, theme: with App, GitHub, Newsprint, Night, Pixyll or Whitey, or zoom: with a whole percentage.", argumentType: ReadingOptions)
        if entries.query.isEmpty() and entries.prefix == .None
        {
            return
        }

        for index in WidthCount
        {
            let option = Viewer.enumOption("width", ReadingWidths[index])
            let title  = Format.toString("% · %", texts().ui_Width, widthName(index))
            entries.addInvocation(ConfigureReading, [option.toString()], title, .FitWidth, checked: index == g_ViewerSettings.widthIndex)
        }

        for index in ThemeCount
        {
            let option = Viewer.enumOption("theme", ReadingThemes[index])
            let title  = Format.toString("% · %", texts().ui_Theme, themeName(index))
            entries.addInvocation(ConfigureReading, [option.toString()], title, .Appearance, checked: index == g_ViewerSettings.themeIndex)
        }
    }
}
