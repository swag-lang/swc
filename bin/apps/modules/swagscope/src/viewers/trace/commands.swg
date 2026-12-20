#global internal
#global namespace Viewers.Trace

using Core, Core.Errors, Gui, Pixel

namespace TraceCommands
{
    const Fit               = "scope.trace.fit"
    const ZoomIn            = "scope.trace.zoomIn"
    const ZoomOut           = "scope.trace.zoomOut"
    const Frame             = "scope.trace.frameSelection"
    const Clear             = "scope.trace.clearSelection"
    const Select            = "scope.trace.selectEvent"
    const Inspect           = "scope.trace.getView"
    const Range             = "scope.trace.setRange"
    const Measure           = "scope.trace.measureRange"
    const ClearMeasurement  = "scope.trace.clearMeasurement"
    const Analyze          = "scope.trace.analyzeRange"
    const CloseAnalysis    = "scope.trace.closeRangeAnalysis"
    const InspectAnalysis  = "scope.trace.getRangeAnalysis"
    const SortAnalysis     = "scope.trace.sortRangeAnalysis"
    const HideTracks        = "scope.trace.hideTracks"
    const ShowTracks        = "scope.trace.showAllTracks"
    const ExpandTracks      = "scope.trace.expandTracks"
    const CollapseTracks    = "scope.trace.collapseTracks"
    const ExpandAllTracks   = "scope.trace.expandAllTracks"
    const CollapseAllTracks = "scope.trace.collapseAllTracks"
}

const TrackCommands = [TraceCommands.HideTracks, TraceCommands.ShowTracks,
                       TraceCommands.ExpandTracks, TraceCommands.CollapseTracks,
                       TraceCommands.ExpandAllTracks, TraceCommands.CollapseAllTracks]

private const CommandIds = [TraceCommands.Fit, TraceCommands.ZoomIn, TraceCommands.ZoomOut,
                            TraceCommands.Frame, TraceCommands.Clear,
                            TraceCommands.HideTracks, TraceCommands.ShowTracks,
                            TraceCommands.ExpandTracks, TraceCommands.CollapseTracks,
                            TraceCommands.ExpandAllTracks, TraceCommands.CollapseAllTracks,
                            TraceCommands.Select, TraceCommands.Inspect, TraceCommands.Range,
                            TraceCommands.Measure, TraceCommands.ClearMeasurement,
                            TraceCommands.Analyze, TraceCommands.CloseAnalysis,
                            TraceCommands.InspectAnalysis, TraceCommands.SortAnalysis]

private struct SortRangeRequest
{
    column:     u32
    descending: bool
}

private struct SelectEventRequest
{
    track, event: u32
    reveal:       bool = true
}

struct TraceViewState
{
    startMicroseconds, spanMicroseconds, durationMicroseconds: f64
    tracks, events: u64
    selected:       bool
    track, event:   u32
    name:           String
    details:        Array!{EventArgument}
    measurement:    TraceInterval
}

struct CommandInfo
{
    title, description: string
    glyph: ThemeIcons
}

func commandInfo(id: string)->CommandInfo
{
    let words = texts()
    switch id
    {
    case TraceCommands.Fit:               return {words.cmd_Fit, words.desc_Fit, .FitView}
    case TraceCommands.ZoomIn:            return {words.cmd_ZoomIn, words.desc_ZoomIn, .ZoomIn}
    case TraceCommands.ZoomOut:           return {words.cmd_ZoomOut, words.desc_ZoomOut, .ZoomOut}
    case TraceCommands.Frame:             return {words.cmd_Frame, words.desc_Frame, .FitWidth}
    case TraceCommands.Clear:             return {words.cmd_Clear, words.desc_Clear, .WndClose}
    case TraceCommands.Select:            return {words.cmd_Select, words.desc_Select, .GoTo}
    case TraceCommands.Range:             return {words.cmd_Range, words.desc_Range, .FitWidth}
    case TraceCommands.Measure:           return {words.cmd_Measure, words.desc_Measure, .FitWidth}
    case TraceCommands.ClearMeasurement:  return {words.cmd_ClearMeasurement, words.desc_ClearMeasurement, .WndClose}
    case TraceCommands.Analyze:           return {words.cmd_Analyze, words.desc_Analyze, .Information}
    case TraceCommands.CloseAnalysis:     return {words.cmd_CloseAnalysis, words.desc_CloseAnalysis, .WndClose}
    case TraceCommands.InspectAnalysis:   return {words.cmd_InspectAnalysis, words.desc_InspectAnalysis, .Information}
    case TraceCommands.SortAnalysis:      return {words.cmd_SortAnalysis, words.desc_SortAnalysis, .Information}
    case TraceCommands.HideTracks:        return {words.cmd_HideTracks, words.desc_HideTracks, .Remove}
    case TraceCommands.ShowTracks:        return {words.cmd_ShowTracks, words.desc_ShowTracks, .Eye}
    case TraceCommands.ExpandTracks:      return {words.cmd_ExpandTracks, words.desc_ExpandTracks, .ChevronDown}
    case TraceCommands.CollapseTracks:    return {words.cmd_CollapseTracks, words.desc_CollapseTracks, .ChevronRight}
    case TraceCommands.ExpandAllTracks:   return {words.cmd_ExpandAllTracks, words.desc_ExpandAllTracks, .ChevronDown}
    case TraceCommands.CollapseAllTracks: return {words.cmd_CollapseAllTracks, words.desc_CollapseAllTracks, .ChevronRight}
    default: return {words.cmd_Inspect, words.desc_Inspect, .Information}
    }
}

func sendSelection(wnd: *Wnd, location: Location, reveal: bool)
{
    let track = Format.toString("--track=%", location.track)
    let event = Format.toString("--event=%", location.event)
    wnd.sendCommandEvent(TraceCommands.Select, [track.toString(), event.toString(), reveal ? "--reveal=true" : "--reveal=false"])
}

func sendMeasurement(wnd: *Wnd, startUs, endUs: f64)
{
    let start = Format.toString("--start-us=%{g}", startUs)
    let end   = Format.toString("--end-us=%{g}", endUs)
    wnd.sendCommandEvent(TraceCommands.Measure, [start.toString(), end.toString()])
}

impl Panel
{
    mtd describeLens(entries: *Viewer.LensEntries)
    {
        for id in CommandIds where id != TraceCommands.Select and
                                   id != TraceCommands.Inspect and
                                   id != TraceCommands.Range and
                                   id != TraceCommands.Measure and
                                   id != TraceCommands.InspectAnalysis and
                                   id != TraceCommands.SortAnalysis
        {
            let info     = commandInfo(id)
            let disabled = .commandDisabled(id)
            entries.add(info.title, info.glyph, func|view = me, id|() { view.sendCommandEvent(id) }, disabled: disabled, bindId: id)
        }

        let select = commandInfo(TraceCommands.Select)
        entries.addArgumentCommand(TraceCommands.Select, select.title, select.glyph, func|view = me|(args) { catch view.runCommand(TraceCommands.Select, args) }, disabled: .commandDisabled(TraceCommands.Select), list: false, argumentHelp: texts().args_Select)
        for id in [TraceCommands.Range, TraceCommands.Measure, TraceCommands.SortAnalysis]
        {
            let info = commandInfo(id)
            entries.addArgumentCommand(id,
                                       info.title,
                                       info.glyph,
                                       func|view = me, id|(args) { catch view.runCommand(id, args) },
                                       disabled: .commandDisabled(id),
                                       list: false,
                                       argumentHelp: id == TraceCommands.SortAnalysis ? texts().args_AnalysisSort : texts().args_Range)
        }
    }

    mtd registerCommands(catalog: *Commands.Catalog, label: string) fail
    {
        var bindings: [CommandIds.count] Commands.Binding
        for id, index in CommandIds
        {
            let info = commandInfo(id)
            var spec = Commands.Spec{name: id, title: info.title, description: info.description}
            if id == TraceCommands.Select
            {
                spec.argumentHelp     = texts().args_Select
                spec.argumentRequired = true
                spec.argumentType     = SelectEventRequest
            }
            else if id == TraceCommands.Range or id == TraceCommands.Measure
            {
                spec.argumentHelp     = texts().args_Range
                spec.argumentRequired = true
                spec.argumentType     = TraceInterval
            }
            else if id == TraceCommands.SortAnalysis
            {
                spec.argumentHelp     = texts().args_AnalysisSort
                spec.argumentRequired = true
                spec.argumentType     = SortRangeRequest
            }

            bindings[index] = {
                spec: spec,
                disabled: .commandDisabled(id),
                invoke: func|view = me, id|(_, args, receive) fail { try view.invoke(id, args, receive) }}
        }

        try catalog.join(.commandTarget, label, bindings)
    }

    mtd runCommand(id: string, arguments: [..] const string) fail
    {
        var catalog: Commands.Catalog
        try .registerCommands(ref catalog, "")
        try catalog.run(.commandTarget, id, arguments)
    }

    private mtd commandDisabled(id: string)->bool
    {
        if not .timeline
        {
            return true
        }

        let timeline = .timeline
        if id == TraceCommands.Inspect
        {
            return false
        }

        if id == TraceCommands.Frame or id == TraceCommands.Clear
        {
            return not timeline.document.contains(timeline.selection)
        }

        if id == TraceCommands.CloseAnalysis or id == TraceCommands.InspectAnalysis or id == TraceCommands.SortAnalysis
        {
            return not .analysis or not .analysis.isLocallyVisible()
        }

        if id == TraceCommands.Analyze or id == TraceCommands.ClearMeasurement
        {
            return not timeline.measurement.hasDuration()
        }

        for trackCommand in TrackCommands where id == trackCommand
        {
            return timeline.trackCommandDisabled(id)
        }

        return not timeline.document.count
    }

    private mtd invoke(id: string, arguments: [..] const string, receive: maybe Commands.Receive) fail
    {
        let view = unwrap .timeline
        if arguments.count and
           id != TraceCommands.Select and
           id != TraceCommands.Range and
           id != TraceCommands.Measure and
           id != TraceCommands.SortAnalysis
        {
            fail BadParameterError{"This trace command takes no arguments"}
        }

        switch id
        {
        case TraceCommands.Fit:
            view.fit()

        case TraceCommands.ZoomIn:
            view.zoom(0.625)

        case TraceCommands.ZoomOut:
            view.zoom(1.6)

        case TraceCommands.Frame:
            view.frame()

        case TraceCommands.Clear:
            view.select({})

        case TraceCommands.HideTracks, TraceCommands.ShowTracks,
             TraceCommands.ExpandTracks, TraceCommands.CollapseTracks,
             TraceCommands.ExpandAllTracks, TraceCommands.CollapseAllTracks:
            view.runTrackCommand(id)

        case TraceCommands.Analyze:
            .openAnalysis()

        case TraceCommands.CloseAnalysis:
            .closeAnalysis()

        case TraceCommands.InspectAnalysis:
            if receive
            {
                try receive(.analysis!.report)
            }

        case TraceCommands.SortAnalysis:
            var request: SortRangeRequest
            let parsed = try CommandLine.parse(ref request, arguments)
            if not parsed.isSet(ref request.column) or request.column >= RangeColumns.count
            {
                fail BadParameterError{texts().err_AnalysisSort}
            }

            let pane = unwrap .analysis
            pane.order = {RangeColumns[request.column], request.descending}
            pane.refresh()

        case TraceCommands.ClearMeasurement:
            view.setMeasurement({})

        case TraceCommands.Range, TraceCommands.Measure:
            var request: TraceInterval
            let parsed = try CommandLine.parse(ref request, arguments)
            if not parsed.isSet(ref request.startUs) or
               not parsed.isSet(ref request.endUs) or
               not Math.isFinite(request.startUs) or
               not Math.isFinite(request.endUs) or
               request.startUs < 0 or
               request.endUs <= request.startUs or
               request.endUs > view.document.duration
            {
                fail BadParameterError{texts().err_Range}
            }

            if id == TraceCommands.Measure
            {
                view.setMeasurement(request)
            }
            else
            {
                view.setRange(request.startUs, request.endUs - request.startUs)
            }

        case TraceCommands.Select:
            var request: SelectEventRequest
            let parsed   = try CommandLine.parse(ref request, arguments)
            let location = Location{request.track, request.event}
            if not parsed.isSet(ref request.track) or
               not parsed.isSet(ref request.event) or
               not view.document.contains(location)
            {
                fail BadParameterError{"A trace track and an event on that track are required"}
            }

            view.select(location, reveal: request.reveal)

        case TraceCommands.Inspect:
            if receive
            {
                let selected = view.document.contains(view.selection)
                var report   = TraceViewState{
                    startMicroseconds: view.start, spanMicroseconds: view.span, durationMicroseconds: view.document.duration,
                    tracks: view.document.tracks.count, events: view.document.count, selected: selected, measurement: view.measurement}
                if selected
                {
                    report.track   = view.selection.track
                    report.event   = view.selection.event
                    report.name    = view.document.eventName(view.selection)
                    report.details = catch view.document.eventArguments(view.selection) orelse Array!{EventArgument}{}
                }

                try receive(report)
            }
        }
    }
}
