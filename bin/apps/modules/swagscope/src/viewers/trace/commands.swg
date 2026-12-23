#global internal
#global namespace Viewers.Trace

using Core, Core.Errors, Gui, Pixel

namespace TraceCommands
{
    const Fit                  = "scope.trace.fit"
    const ZoomIn               = "scope.trace.zoomIn"
    const ZoomOut              = "scope.trace.zoomOut"
    const ZoomMenu             = "scope.trace.zoomMenu"
    const Frame                = "scope.trace.frameSelection"
    const Clear                = "scope.trace.clearSelection"
    const Select               = "scope.trace.selectEvent"
    const Inspect              = "scope.trace.getView"
    const Range                = "scope.trace.setRange"
    const Measure              = "scope.trace.measureRange"
    const ClearMeasurement     = "scope.trace.clearMeasurement"
    const Analyze              = "scope.trace.analyzeRange"
    const CloseAnalysis        = "scope.trace.closeRangeAnalysis"
    const InspectAnalysis      = "scope.trace.getRangeAnalysis"
    const SortAnalysis         = "scope.trace.sortRangeAnalysis"
    const ToggleOccurrences    = "scope.trace.toggleOccurrences"
    const SortOccurrences      = "scope.trace.sortOccurrences"
    const InspectOccurrences   = "scope.trace.getOccurrences"
    const OccurrenceFilters    = "scope.trace.setOccurrenceFilters"
    const PreviousSlice        = "scope.trace.previousSlice"
    const NextSlice            = "scope.trace.nextSlice"
    const PinTracks            = "scope.trace.pinTracks"
    const UnpinTracks          = "scope.trace.unpinTracks"
    const SetGroupCollapsed    = "scope.trace.setGroupCollapsed"
    const FindTracks           = "scope.trace.toggleTrackFinder"
    const FilterTracks         = "scope.trace.filterTracks"
    const SelectTrack          = "scope.trace.selectTrack"
    const PreviousTrack        = "scope.trace.previousTrack"
    const NextTrack            = "scope.trace.nextTrack"
    const ToggleFrameAnalysis  = "scope.trace.toggleFrameAnalysis"
    const SetFrameBudget       = "scope.trace.setFrameBudget"
    const InspectFrameAnalysis = "scope.trace.getFrameAnalysis"
    const ListCounters         = "scope.trace.listCounterSeries"
    const InspectCounter       = "scope.trace.getCounterRange"
    const InspectFlows         = "scope.trace.getDependencies"
    const FollowFlow           = "scope.trace.followDependency"
    const InspectTrackLayout   = "scope.trace.getTrackLayout"
    const HideTracks           = "scope.trace.hideTracks"
    const ShowTracks           = "scope.trace.showAllTracks"
    const ExpandTracks         = "scope.trace.expandTracks"
    const CollapseTracks       = "scope.trace.collapseTracks"
    const ExpandAllTracks      = "scope.trace.expandAllTracks"
    const CollapseAllTracks    = "scope.trace.collapseAllTracks"
}

const TrackCommands = [TraceCommands.HideTracks, TraceCommands.ShowTracks,
                       TraceCommands.ExpandTracks, TraceCommands.CollapseTracks,
                       TraceCommands.ExpandAllTracks, TraceCommands.CollapseAllTracks,
                       TraceCommands.PinTracks, TraceCommands.UnpinTracks, TraceCommands.FindTracks]

private const CommandIds = [TraceCommands.Fit, TraceCommands.ZoomIn, TraceCommands.ZoomOut, TraceCommands.ZoomMenu,
                            TraceCommands.Frame, TraceCommands.Clear,
                            TraceCommands.HideTracks, TraceCommands.ShowTracks,
                            TraceCommands.ExpandTracks, TraceCommands.CollapseTracks,
                            TraceCommands.ExpandAllTracks, TraceCommands.CollapseAllTracks,
                            TraceCommands.Select, TraceCommands.Inspect, TraceCommands.Range,
                            TraceCommands.Measure, TraceCommands.ClearMeasurement,
                            TraceCommands.Analyze, TraceCommands.CloseAnalysis,
                            TraceCommands.InspectAnalysis, TraceCommands.SortAnalysis,
                            TraceCommands.ToggleOccurrences, TraceCommands.SortOccurrences, TraceCommands.InspectOccurrences,
                            TraceCommands.OccurrenceFilters, TraceCommands.PreviousSlice, TraceCommands.NextSlice,
                            TraceCommands.PinTracks, TraceCommands.UnpinTracks, TraceCommands.FindTracks,
                            TraceCommands.SetGroupCollapsed, TraceCommands.FilterTracks, TraceCommands.SelectTrack,
                            TraceCommands.PreviousTrack, TraceCommands.NextTrack, TraceCommands.InspectTrackLayout,
                            TraceCommands.ToggleFrameAnalysis, TraceCommands.SetFrameBudget, TraceCommands.InspectFrameAnalysis,
                            TraceCommands.ListCounters, TraceCommands.InspectCounter, TraceCommands.InspectFlows, TraceCommands.FollowFlow]

private struct FollowFlowRequest
{
    #[CommandLine.ArgParams(help: "Index of the link, as the dependencies list it.")]
    link: u32
}

private struct CounterRangeRequest
{
    #[CommandLine.ArgParams(help: "Index of the counter track, from 0.")]
    track: u32

    #[CommandLine.ArgParams(help: "Start of the interval, in microseconds.")]
    startUs: f64

    #[CommandLine.ArgParams(help: "End of the interval, in microseconds.")]
    endUs: f64
}

private struct GroupCollapseRequest
{
    #[CommandLine.ArgParams(help: "Index of the group, from 0.")]
    group: u32

    #[CommandLine.ArgParams(help: "Fold the group, or unfold it.")]
    collapsed: bool
}

private struct TrackFilterRequest
{
    #[CommandLine.ArgParams(help: "Part of the name or of the identifier of a track or process. Empty shows them all.")]
    query: String
}

private struct TrackSelectionRequest
{
    #[CommandLine.ArgParams(help: "Index of a visible track, from 0.")]
    track: u32
}

private struct SortRangeRequest
{
    column:     u32
    descending: bool
}

private struct SelectEventRequest
{
    #[CommandLine.ArgParams(help: "Index of the track, from 0.")]
    track: u32

    #[CommandLine.ArgParams(help: "Index of the event in its track, from 0.")]
    event: u32

    #[CommandLine.ArgParams(help: "Bring the event into view.")]
    reveal: bool = true

    #[CommandLine.ArgParams(help: "Fit the view to the event.")]
    frame: bool = true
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
    case TraceCommands.Fit:                  return {words.cmd_Fit, words.desc_Fit, .FitView}
    case TraceCommands.ZoomIn:               return {words.cmd_ZoomIn, words.desc_ZoomIn, .ZoomIn}
    case TraceCommands.ZoomOut:              return {words.cmd_ZoomOut, words.desc_ZoomOut, .ZoomOut}
    case TraceCommands.ZoomMenu:             return {words.cmd_ZoomMenu, words.desc_ZoomMenu, .ZoomLevels}
    case TraceCommands.Frame:                return {words.cmd_Frame, words.desc_Frame, .FitWidth}
    case TraceCommands.Clear:                return {words.cmd_Clear, words.desc_Clear, .WndClose}
    case TraceCommands.Select:               return {words.cmd_Select, words.desc_Select, .GoTo}
    case TraceCommands.Range:                return {words.cmd_Range, words.desc_Range, .FitWidth}
    case TraceCommands.Measure:              return {words.cmd_Measure, words.desc_Measure, .FitWidth}
    case TraceCommands.ClearMeasurement:     return {words.cmd_ClearMeasurement, words.desc_ClearMeasurement, .WndClose}
    case TraceCommands.Analyze:              return {words.cmd_Analyze, words.desc_Analyze, .Information}
    case TraceCommands.CloseAnalysis:        return {words.cmd_CloseAnalysis, words.desc_CloseAnalysis, .WndClose}
    case TraceCommands.InspectAnalysis:      return {words.cmd_InspectAnalysis, words.desc_InspectAnalysis, .Information}
    case TraceCommands.SortAnalysis:         return {words.cmd_SortAnalysis, words.desc_SortAnalysis, .Information}
    case TraceCommands.ToggleOccurrences:    return {words.cmd_ToggleOccurrences, words.desc_ToggleOccurrences, .Rows}
    case TraceCommands.SortOccurrences:      return {words.cmd_SortOccurrences, words.desc_SortOccurrences, .Rows}
    case TraceCommands.InspectOccurrences:   return {words.cmd_InspectOccurrences, words.desc_InspectOccurrences, .Information}
    case TraceCommands.OccurrenceFilters:    return {words.cmd_OccurrenceFilters, words.desc_OccurrenceFilters, .Options}
    case TraceCommands.PreviousSlice:        return {words.cmd_PreviousSlice, words.desc_PreviousSlice, .ChevronLeft}
    case TraceCommands.NextSlice:            return {words.cmd_NextSlice, words.desc_NextSlice, .ChevronRight}
    case TraceCommands.PinTracks:            return {words.cmd_PinTracks, words.desc_PinTracks, .PlacePin}
    case TraceCommands.UnpinTracks:          return {words.cmd_UnpinTracks, words.desc_UnpinTracks, .PlacePin}
    case TraceCommands.SetGroupCollapsed:    return {words.cmd_SetGroupCollapsed, words.desc_SetGroupCollapsed, .ChevronRight}
    case TraceCommands.FindTracks:           return {words.cmd_FindTracks, words.desc_FindTracks, .Filter}
    case TraceCommands.FilterTracks:         return {words.cmd_FilterTracks, words.desc_FilterTracks, .Filter}
    case TraceCommands.SelectTrack:          return {words.cmd_SelectTrack, words.desc_SelectTrack, .GoTo}
    case TraceCommands.PreviousTrack:        return {words.cmd_PreviousTrack, words.desc_PreviousTrack, .ChevronUp}
    case TraceCommands.NextTrack:            return {words.cmd_NextTrack, words.desc_NextTrack, .ChevronDown}
    case TraceCommands.ToggleFrameAnalysis:  return {words.cmd_ToggleFrameAnalysis, words.desc_ToggleFrameAnalysis, .Histogram}
    case TraceCommands.SetFrameBudget:       return {words.cmd_SetFrameBudget, words.desc_SetFrameBudget, .Options}
    case TraceCommands.InspectFrameAnalysis: return {words.cmd_InspectFrameAnalysis, words.desc_InspectFrameAnalysis, .Information}
    case TraceCommands.ListCounters:         return {words.cmd_ListCounters, words.desc_ListCounters, .Histogram}
    case TraceCommands.InspectCounter:       return {words.cmd_InspectCounter, words.desc_InspectCounter, .Histogram}
    case TraceCommands.InspectFlows:         return {words.cmd_InspectFlows, words.desc_InspectFlows, .Link}
    case TraceCommands.FollowFlow:           return {words.cmd_FollowFlow, words.desc_FollowFlow, .GoTo}
    case TraceCommands.InspectTrackLayout:   return {words.cmd_InspectTrackLayout, words.desc_InspectTrackLayout, .Information}
    case TraceCommands.HideTracks:           return {words.cmd_HideTracks, words.desc_HideTracks, .Remove}
    case TraceCommands.ShowTracks:           return {words.cmd_ShowTracks, words.desc_ShowTracks, .Eye}
    case TraceCommands.ExpandTracks:         return {words.cmd_ExpandTracks, words.desc_ExpandTracks, .ChevronDown}
    case TraceCommands.CollapseTracks:       return {words.cmd_CollapseTracks, words.desc_CollapseTracks, .ChevronRight}
    case TraceCommands.ExpandAllTracks:      return {words.cmd_ExpandAllTracks, words.desc_ExpandAllTracks, .ChevronDown}
    case TraceCommands.CollapseAllTracks:    return {words.cmd_CollapseAllTracks, words.desc_CollapseAllTracks, .ChevronRight}
    default: return {words.cmd_Inspect, words.desc_Inspect, .Information}
    }
}

func sendSelection(wnd: *Wnd, location: Location, reveal: bool, frame = true)
{
    let track = Format.toString("--track=%", location.track)
    let event = Format.toString("--event=%", location.event)
    wnd.sendCommandEvent(TraceCommands.Select, [track.toString(), event.toString(), reveal ? "--reveal=true" : "--reveal=false", frame ? "--frame=true" : "--frame=false"])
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
                                   id != TraceCommands.SortAnalysis and
                                   id != TraceCommands.SortOccurrences and
                                   id != TraceCommands.OccurrenceFilters and
                                   id != TraceCommands.InspectOccurrences and
                                   id != TraceCommands.SetGroupCollapsed and
                                   id != TraceCommands.FilterTracks and
                                   id != TraceCommands.SelectTrack and
                                   id != TraceCommands.InspectTrackLayout and
                                   id != TraceCommands.SetFrameBudget and
                                   id != TraceCommands.InspectFrameAnalysis and
                                   id != TraceCommands.ListCounters and
                                   id != TraceCommands.InspectCounter and
                                   id != TraceCommands.InspectFlows and
                                   id != TraceCommands.FollowFlow
        {
            let info     = commandInfo(id)
            let disabled = .commandDisabled(id)
            entries.add(info.title, info.glyph, func|view = me, id|() { view.sendCommandEvent(id) }, disabled: disabled, bindId: id)
        }

        let select = commandInfo(TraceCommands.Select)
        entries.addArgumentCommand(TraceCommands.Select, select.title, select.glyph, func|view = me|(args) { catch view.runCommand(TraceCommands.Select, args) }, disabled: .commandDisabled(TraceCommands.Select), list: false, argumentHelp: texts().args_Select, argumentType: SelectEventRequest)
        for id in [TraceCommands.Range, TraceCommands.Measure, TraceCommands.SortAnalysis,
                   TraceCommands.SortOccurrences, TraceCommands.OccurrenceFilters, TraceCommands.SetGroupCollapsed,
                   TraceCommands.FilterTracks, TraceCommands.SelectTrack, TraceCommands.SetFrameBudget]
        {
            let info = commandInfo(id)
            entries.addArgumentCommand(id,
                                       info.title,
                                       info.glyph,
                                       func|view = me, id|(args) { catch view.runCommand(id, args) },
                                       disabled: .commandDisabled(id),
                                       list: false,
                                       argumentHelp: traceArgumentHelp(id),
                                       argumentType: traceArgumentType(id))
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
            else if id == TraceCommands.SortAnalysis or id == TraceCommands.SortOccurrences
            {
                spec.argumentHelp     = traceArgumentHelp(id)
                spec.argumentRequired = true
                spec.argumentType     = SortRangeRequest
            }
            else if id == TraceCommands.OccurrenceFilters
            {
                spec.argumentHelp     = texts().args_OccurrenceFilters
                spec.argumentRequired = true
                spec.argumentType     = OccurrenceFilters
            }

            else if id == TraceCommands.SetGroupCollapsed or
                    id == TraceCommands.FilterTracks or
                    id == TraceCommands.SelectTrack
            {
                spec.argumentHelp     = traceArgumentHelp(id)
                spec.argumentRequired = true
                spec.argumentType     = id == TraceCommands.SetGroupCollapsed ? GroupCollapseRequest :
                                        id == TraceCommands.FilterTracks ? TrackFilterRequest : TrackSelectionRequest
            }

            else if id == TraceCommands.SetFrameBudget
            {
                spec.argumentHelp     = texts().args_SetFrameBudget
                spec.argumentRequired = true
                spec.argumentType     = FrameAnalysisOptions
            }

            else if id == TraceCommands.InspectCounter
            {
                spec.argumentHelp     = texts().args_InspectCounter
                spec.argumentRequired = true
                spec.argumentType     = CounterRangeRequest
            }

            else if id == TraceCommands.FollowFlow
            {
                spec.argumentHelp     = texts().args_FollowFlow
                spec.argumentRequired = true
                spec.argumentType     = FollowFlowRequest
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
        if id == TraceCommands.Inspect or id == TraceCommands.InspectTrackLayout
        {
            return false
        }

        if id == TraceCommands.InspectFlows or id == TraceCommands.FollowFlow
        {
            return timeline.document.firstFlow(timeline.selection, false) == NoIndex and
                   timeline.document.firstFlow(timeline.selection, true) == NoIndex
        }

        if id == TraceCommands.Frame or id == TraceCommands.Clear
        {
            return not timeline.document.contains(timeline.selection)
        }

        if id == TraceCommands.CloseAnalysis or
           id == TraceCommands.InspectAnalysis or
           id == TraceCommands.SortAnalysis
        {
            return not .analysis or not .analysis.isLocallyVisible()
        }

        if id == TraceCommands.SortOccurrences or id == TraceCommands.InspectOccurrences
        {
            return not .occurrences or not .occurrences.isLocallyVisible()
        }

        if id == TraceCommands.ToggleFrameAnalysis
        {
            return not timeline.document.frameStats.samples.count
        }

        if id == TraceCommands.SetFrameBudget or id == TraceCommands.InspectFrameAnalysis
        {
            return not .frameAnalysis or not .frameAnalysis.isLocallyVisible()
        }

        if id == TraceCommands.PreviousSlice or id == TraceCommands.NextSlice
        {
            return not timeline.document.contains(adjacentSlice(timeline, id == TraceCommands.PreviousSlice))
        }

        if id == TraceCommands.Analyze or id == TraceCommands.ClearMeasurement
        {
            return not timeline.measurement.hasDuration()
        }

        if id == TraceCommands.PreviousTrack or id == TraceCommands.NextTrack
        {
            return timeline.neighboringTrack(id == TraceCommands.PreviousTrack) == NoIndex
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
           id != TraceCommands.SortAnalysis and
           id != TraceCommands.OccurrenceFilters and
           id != TraceCommands.SortOccurrences and
           id != TraceCommands.SetGroupCollapsed and
           id != TraceCommands.FilterTracks and
           id != TraceCommands.SelectTrack and
           id != TraceCommands.SetFrameBudget and
           id != TraceCommands.InspectCounter and
           id != TraceCommands.FollowFlow
        {
            fail BadParameterError{"This trace command takes no arguments"}
        }

        switch id
        {
        case TraceCommands.ZoomMenu:
            .showZoomMenu()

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

        case TraceCommands.HideTracks, TraceCommands.ShowTracks, TraceCommands.ExpandTracks,
             TraceCommands.CollapseTracks, TraceCommands.ExpandAllTracks,
             TraceCommands.CollapseAllTracks, TraceCommands.PinTracks, TraceCommands.UnpinTracks:
            view.runTrackCommand(id)

        case TraceCommands.FindTracks:
            .toggleTrackFinder()

        case TraceCommands.FilterTracks:
            var request: TrackFilterRequest
            let parsed = try CommandLine.parse(ref request, arguments)
            if not parsed.isSet(ref request.query)
            {
                fail BadParameterError{texts().args_FilterTracks}
            }

            view.setTrackFilter(request.query)
            .syncTrackFilter()

        case TraceCommands.SetGroupCollapsed:
            var request: GroupCollapseRequest
            let parsed = try CommandLine.parse(ref request, arguments)
            if not parsed.isSet(ref request.group) or
               not parsed.isSet(ref request.collapsed) or
               request.group >= view.groups.count or
               not view.groupHasHeading(ref view.groups[request.group])
            {
                fail BadParameterError{texts().err_SetGroupCollapsed}
            }

            view.setGroupCollapsed(request.group, request.collapsed)

        case TraceCommands.SelectTrack:
            var request: TrackSelectionRequest
            let parsed = try CommandLine.parse(ref request, arguments)
            if not parsed.isSet(ref request.track) or
               request.track >= view.tracks.count or
               not view.tracks[request.track].shown
            {
                fail BadParameterError{texts().args_SelectTrack}
            }

            view.focusTrack(request.track)

        case TraceCommands.PreviousTrack, TraceCommands.NextTrack:
            view.focusTrack(view.neighboringTrack(id == TraceCommands.PreviousTrack))

        case TraceCommands.InspectTrackLayout:
            if receive
            {
                try receive(view.readTrackLayout())
            }

        case TraceCommands.InspectFlows:
            if receive
            {
                try receive(view.document.inspectFlows(view.selection))
            }

        case TraceCommands.FollowFlow:
            var request: FollowFlowRequest
            let parsed = try CommandLine.parse(ref request, arguments)
            let target = view.document.flowNeighbor(view.selection, request.link)
            if not parsed.isSet(ref request.link) or not view.document.contains(target)
            {
                fail BadParameterError{texts().err_FollowFlow}
            }

            view.select(target, reveal: true, frame: false)

        case TraceCommands.ListCounters:
            if receive
            {
                var report: Array!{CounterSeriesInfo}
                for ref track, index in view.document.tracks where track.role == .Counter
                {
                    report.add(track.inspectCounter(cast(u32, index)))
                }

                try receive(CounterSeriesList{report})
            }

        case TraceCommands.InspectCounter:
            var request: CounterRangeRequest
            let parsed = try CommandLine.parse(ref request, arguments)
            if not parsed.isSet(ref request.track) or
               request.track >= view.document.tracks.count or
               view.document.tracks[request.track].role != .Counter
            {
                fail BadParameterError{texts().err_CounterTrack}
            }

            let hasStart = parsed.isSet(ref request.startUs)
            let hasEnd   = parsed.isSet(ref request.endUs)
            let interval = hasStart and hasEnd ? TraceInterval{request.startUs, request.endUs} :
                           view.measurement.hasDuration() ? view.measurement :
                           TraceInterval{view.start, Math.min(view.document.duration, view.start + view.span)}
            if hasStart != hasEnd or
               not Math.isFinite(interval.startUs) or
               not Math.isFinite(interval.endUs) or
               interval.startUs < 0 or
               not interval.hasDuration() or
               interval.endUs > view.document.duration
            {
                fail BadParameterError{texts().err_Range}
            }

            if receive
            {
                let track  = ref view.document.tracks[request.track]
                let bounds = track.counterBounds(track.counterIndex(interval.startUs), track.counterIndex(interval.endUs, after: true))
                try receive(CounterRangeReport{series: track.inspectCounter(request.track), interval: interval,
                                               samples: bounds.count, minimum: bounds.count ? bounds.minimum : 0,
                                               maximum: bounds.count ? bounds.maximum : 0})
            }

        case TraceCommands.ToggleFrameAnalysis:
            .toggleFrameAnalysis()

        case TraceCommands.SetFrameBudget:
            let pane    = unwrap .frameAnalysis
            var request = pane.options
            discard try CommandLine.parse(ref request, arguments)
            if request.budgetMs <= 0 or not Math.isFinite(request.budgetMs * 1000)
            {
                fail BadParameterError{texts().err_FrameBudget}
            }

            pane.options = request
            pane.refresh()

        case TraceCommands.InspectFrameAnalysis:
            if receive
            {
                try receive(.frameAnalysis!.report())
            }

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

        case TraceCommands.ToggleOccurrences:
            .toggleOccurrences()

        case TraceCommands.SortOccurrences:
            var request: SortRangeRequest
            let parsed = try CommandLine.parse(ref request, arguments)
            if not parsed.isSet(ref request.column) or request.column >= 4
            {
                fail BadParameterError{texts().err_OccurrenceSort}
            }

            .occurrences!.sort(request.column, request.descending)

        case TraceCommands.InspectOccurrences:
            if receive
            {
                var report = .occurrences!.state
                report.filters = .occurrenceFilters
                for ref row in report.rows
                {
                    row.hidden = not view.tracks[row.location.track].shown
                }

                try receive(report)
            }

        case TraceCommands.OccurrenceFilters:
            try .setOccurrenceFilters(arguments)

        case TraceCommands.PreviousSlice, TraceCommands.NextSlice:
            view.select(adjacentSlice(view, id == TraceCommands.PreviousSlice), reveal: true, frame: false)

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

            view.select(location, reveal: request.reveal, frame: request.frame)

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

// Returns the struct the tokens of the window command `id` are parsed into.
private func traceArgumentType(id: string)->typeinfo
{
    switch id
    {
    case TraceCommands.SortAnalysis, TraceCommands.SortOccurrences: return SortRangeRequest
    case TraceCommands.OccurrenceFilters: return OccurrenceFilters
    case TraceCommands.SetGroupCollapsed: return GroupCollapseRequest
    case TraceCommands.FilterTracks:      return TrackFilterRequest
    case TraceCommands.SelectTrack:       return TrackSelectionRequest
    case TraceCommands.SetFrameBudget:    return FrameAnalysisOptions
    default: return TraceInterval
    }
}

private func traceArgumentHelp(id: string)->string
{
    switch id
    {
    case TraceCommands.SortAnalysis:      return texts().args_AnalysisSort
    case TraceCommands.SortOccurrences:   return texts().args_OccurrenceSort
    case TraceCommands.OccurrenceFilters: return texts().args_OccurrenceFilters
    case TraceCommands.SetGroupCollapsed: return texts().args_SetGroupCollapsed
    case TraceCommands.FilterTracks:      return texts().args_FilterTracks
    case TraceCommands.SelectTrack:       return texts().args_SelectTrack
    case TraceCommands.SetFrameBudget:    return texts().args_SetFrameBudget
    default: return texts().args_Range
    }
}

private func adjacentSlice(view: *const Timeline, previous: bool)->Location
{
    let selected = view.selection
    if not view.document.contains(selected)
    {
        return {}
    }

    if previous
    {
        return selected.event ? Location{selected.track, selected.event - 1} : Location{}
    }

    return selected.event + 1 < view.document.tracks[selected.track].events.count ?
           Location{selected.track, selected.event + 1} : Location{}
}

impl Panel
{
    private mtd setOccurrenceFilters(arguments: [..] const string) fail
    {
        var request: OccurrenceFilters
        let parsed  = try CommandLine.parse(ref request, arguments)
        let current = ref .occurrenceFilters
        if not parsed.isSet(ref request.selectedTracks)
        {
            request.selectedTracks = current.selectedTracks
        }

        if not parsed.isSet(ref request.measuredRange)
        {
            request.measuredRange = current.measuredRange
        }

        if not request.replacePredicates
        {
            if not parsed.isSet(ref request.minDurationUs)
            {
                request.minDurationUs = current.minDurationUs
            }

            if not parsed.isSet(ref request.maxDurationUs)
            {
                request.maxDurationUs = current.maxDurationUs
            }

            if not parsed.isSet(ref request.argumentKey)
            {
                request.argumentKey = current.argumentKey
            }

            if not parsed.isSet(ref request.argumentValue)
            {
                request.argumentValue = current.argumentValue
            }
        }

        if not Math.isFinite(request.minDurationUs) or
           not Math.isFinite(request.maxDurationUs) or
           request.minDurationUs < 0 or
           request.maxDurationUs < request.minDurationUs or
           (request.argumentKey.isEmpty() and not request.argumentValue.isEmpty())
        {
            fail BadParameterError{texts().err_OccurrenceFilters}
        }

        request.replacePredicates = false
        .occurrenceFilters        = #move request
        .occurrences?.updateScope()
        .services.searchChanged(me)
    }
}
