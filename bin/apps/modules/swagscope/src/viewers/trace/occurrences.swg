#global internal
#global namespace Viewers.Trace

using Core, Gui, Pixel

struct OccurrenceFilters
{
    #[CommandLine.ArgParams(help: "Keep only the selected tracks.")]
    selectedTracks: bool

    #[CommandLine.ArgParams(help: "Keep only the measured interval.")]
    measuredRange: bool

    #[CommandLine.ArgParams(help: "Shortest duration to keep, in microseconds.")]
    minDurationUs: f64

    #[CommandLine.ArgParams(help: "Longest duration to keep, in microseconds.")]
    maxDurationUs: f64 = Swag.F64.Max

    #[CommandLine.ArgParams(help: "Name of an argument the event must have.")]
    argumentKey: String

    #[CommandLine.ArgParams(help: "Value that argument must have.")]
    argumentValue: String

    #[CommandLine.ArgParams(help: "Drop the filters in force before these.")]
    replacePredicates: bool
}

struct Occurrence
{
    location: Location
    startUs, durationUs: f64
    hidden:   bool
}

struct OccurrenceState
{
    query:   String
    filters: OccurrenceFilters
    complete, capped, cancelled: bool
    rows:    Array!{Occurrence}
}

#[Swag.ReflectPublic]
struct OccurrencePane
{
    using wnd: Wnd

    late
    {
        panel:       *Panel
        list:        *ListCtrl
        status:      *Label
        selectedTracks, measuredRange: *CheckButton
        filtersEdit: *EditBox
    }

    state:      OccurrenceState
    sortColumn: u32  = 3
    descending: bool = true
}

impl OccurrencePane
{
    func create(parent: *Wnd, panel: *Panel)->*OccurrencePane
    {
        let size  = parent.themeMetrics()
        let words = texts()
        let pane  = Wnd.create!{OccurrencePane}(parent, "scope.trace.occurrences", {0, 0, 0, 8 * size.list_LineHeight})
        pane.panel     = panel
        pane.dockStyle = .Bottom
        pane.margin.y  = TraceSpacing
        let header = Wnd.create!{Wnd}(pane, "scope.trace.occurrences.controls", {0, 0, 0, size.control_InspectorHeight})
        header.dockStyle = .Top
        with let close = Viewer.createReadingButton(header, .WndClose)
        {
            .dockStyle  = .Right
            .toolTip    = words.cmd_ToggleOccurrences
            .sigPressed += func|pane|(_) { pane.sendCommandEvent(TraceCommands.ToggleOccurrences) }
        }

        with pane.selectedTracks = CheckButton.create(header, words.ui_OccurrenceSelected)
        {
            .dockStyle  = .Left
            .margin.z   = TraceSpacing
            .sigChanged += func|pane|(_)
            {
                pane.sendCommandEvent(TraceCommands.OccurrenceFilters, [pane.selectedTracks.isChecked() ?
                                                                        "--selected-tracks=true" : "--selected-tracks=false"])
            }
        }

        with pane.measuredRange = CheckButton.create(header, words.ui_OccurrenceMeasured)
        {
            .dockStyle  = .Left
            .margin.z   = TraceSpacing
            .sigChanged += func|pane|(_)
            {
                pane.sendCommandEvent(TraceCommands.OccurrenceFilters, [pane.measuredRange.isChecked() ?
                                                                        "--measured-range=true" : "--measured-range=false"])
            }
        }

        with pane.filtersEdit = EditBox.create(header, "", id: "scope.trace.occurrences.filters")
        {
            .dockStyle = .Center
            .setPlaceholder(words.ui_OccurrenceFilters)
            .setToolTip(words.args_OccurrencePredicates)
            .addToolTipHint(Input.formatKeyShortcut(.None, .Return), words.hint_Apply)
            .hookOnEvent = func|pane|(_, event)
            {
                switch event
                {
                case KeyEvent as key where key.kind == .Pressed and key.key == .Return:
                    pane.applyPredicates()
                    key.accepted = true
                    return true
                }

                return false
            }
        }

        with pane.status = Label.create(pane, words.ui_OccurrencePrompt, {0, 0, 0, size.control_InspectorHeight}, flags: .Ellipsis)
        {
            .dockStyle = .Top
            .margin.x  = size.list_Padding
            .setTextAlignment(.Left, .OpticalCenter)
        }

        with pane.list = ListCtrl.createMultiColumns(pane, {}, "scope.trace.occurrences.rows")
        {
            .dockStyle = .Center
            .updateFlags(.HotTrack | .Ellipsis | .StretchFirstColumn)
            .setSelectionMode(.Single)
            .setFirstColumnIconMargin(false)
            .header.form = .Transparent
            .addColumn(words.ui_AnalysisEvent, 150)
            .addColumn(words.ui_AnalysisTrack, 138)
            .addColumn(words.ui_OccurrenceStart, 110, align: .Right)
            .addColumn(words.ui_OccurrenceDuration, 108, align: .Right)
            .header.setSortIndicator(pane.sortColumn, .Descending)
            .onFillVirtualLine = func(list, line, index)
            {
                if line
                {
                    list.ancestorByType!{OccurrencePane}()!.fillRow(line, index)
                }
            }

            .header.sigColumnClicked += func|pane|(_, column)
            {
                let reverse = pane.sortColumn == column ? not pane.descending : column == 3
                let arg     = Format.toString("--column=%", column)
                pane.sendCommandEvent(TraceCommands.SortOccurrences, [arg.toString(), reverse ? "--descending=true" : "--descending=false"])
            }

            .sigSelectionChanged += func|pane|(_)
            {
                pane.jump(false)
            }

            .sigLeftDoubleClicked += func|pane|(_, _)
            {
                pane.jump(true)
            }

            .sigKeyPressed += func|pane|(_, evt)
            {
                if evt.key == .Return
                {
                    pane.jump(evt.modifiers == .Control)
                    evt.accepted = true
                }
            }
        }

        pane.updateScope()
        pane.translate()
        return pane
    }

    mtd arrange(available: f32)
    {
        let height = Math.min(available * 0.44, 13 * .themeMetrics().list_LineHeight)
        .resize(.position.width, height, computeLayout: false)
    }

    mtd updateScope()
    {
        .selectedTracks.setState(.panel.occurrenceFilters.selectedTracks ? .Checked : .Unchecked)
        .measuredRange.setState(.panel.occurrenceFilters.measuredRange ? .Checked : .Unchecked)
    }

    private mtd applyPredicates()
    {
        var failure: Swag.Error
        catch
        {
            var tokens = try CommandLine.tokenize(.filtersEdit.text())
            var args: Array!{string}
            args.add("--replace-predicates=true")
            for ref token in tokens
            {
                args.add(token.toString())
            }

            try .panel.runCommand(TraceCommands.OccurrenceFilters, args.toSlice())
        } into failure

        if not failure.isEmpty()
        {
            .status.setText(texts().err_OccurrenceFilters)
        }
    }

    private mtd fillRow(line: *ListLine, index: u32)
    {
        if index >= .state.rows.count
        {
            return
        }

        let row      = ref .state.rows[index]
        let timeline = unwrap .panel.timeline
        let track    = ref timeline.document.tracks[row.location.track]
        line.setItem(0, timeline.document.eventName(row.location))
        let hidden = not timeline.tracks[row.location.track].shown
        let label  = hidden ? Format.toString(texts().ui_OccurrenceHidden, track.label) : track.label
        line.setItem(1, label)
        for ref value, column in [timeText(row.startUs), timeText(row.durationUs)]
        {
            with let item = line.setItem(cast(u32, column) + 2, value.toString())
            {
                .mono      = true
                .horzAlign = .Right
            }
        }
    }

    private mtd jump(frame: bool)
    {
        if .list.focusIndex < .state.rows.count
        {
            sendSelection(me, .state.rows[.list.focusIndex].location, true, frame: frame)
        }
    }

    mtd clearRows()
    {
        .state = {}
        .list.setVirtualCount(0)
        .status.setText(texts().ui_OccurrencePrompt)
    }

    mtd publish(matches: [..] const Viewer.SearchMatch, query: string, complete, capped, cancelled: bool)
    {
        if not .isLocallyVisible()
        {
            return
        }

        if not query.count
        {
            return
        }

        if .state.query == query and
           .state.complete == complete and
           .state.capped == capped and
           .state.cancelled == cancelled
        {
            return
        }

        .clearRows()
        .state = {query: query, filters: .panel.occurrenceFilters, complete: complete, capped: capped, cancelled: cancelled}
        if complete
        {
            let timeline = unwrap .panel.timeline
            for ref match in matches
            {
                let location = Location{cast(u32, match.major), cast(u32, match.minor)}
                let event    = timeline.document.event(location)
                .state.rows.add({location, event.start, event.end - event.start, not timeline.tracks[location.track].shown})
            }

            .sort(.sortColumn, .descending)
        }

        .refreshStatus()
    }

    mtd translate()
    {
        let words = texts()
        .selectedTracks.name.set(words.ui_OccurrenceSelected)
        .measuredRange.name.set(words.ui_OccurrenceMeasured)
        .selectedTracks.invalidateLayout()
        .measuredRange.invalidateLayout()
        .filtersEdit.setPlaceholder(words.ui_OccurrenceFilters)
        .filtersEdit.setToolTip(words.args_OccurrencePredicates)
        .filtersEdit.addToolTipHint(Input.formatKeyShortcut(.None, .Return), words.hint_Apply)
        for title, index in [words.ui_AnalysisEvent, words.ui_AnalysisTrack, words.ui_OccurrenceStart, words.ui_OccurrenceDuration]
        {
            .list.header.itemForColumn(cast(u32, index)).name = title
        }

        .list.header.invalidate()
        .refreshStatus()
    }

    private mtd refreshStatus()
    {
        let words = texts()
        if .state.query.isEmpty()
        {
            .status.setText(words.ui_OccurrencePrompt)
            return
        }

        let timeline   = unwrap .panel.timeline
        let needsRange = .panel.occurrenceFilters.measuredRange and not timeline.measurement.hasDuration()
        let status     = needsRange ? String.from(words.ui_AnalysisNeedsRange) :
                         .state.cancelled ? Format.toString(words.ui_OccurrenceCancelled, .state.rows.count) :
                         not .state.complete ? String.from(words.ui_AnalysisPending) :
                         .state.capped ? Format.toString(words.ui_OccurrenceCapped, .state.rows.count) :
                         .state.rows.count == 1 ? String.from(words.ui_OccurrenceOne) :
                         Format.toString(words.ui_OccurrenceCount, .state.rows.count)
        .status.setText(status)
    }

    mtd sort(column: u32, descending: bool)
    {
        let timeline = unwrap .panel.timeline
        let document = ref timeline.document
        .sortColumn = column
        .descending = descending
        .state.rows.sort(func|column, descending, document|(a, b)
        {
            var compare: s32
            switch column
            {
            case 0: compare = Utf8.compare(document.eventName(a.location), document.eventName(b.location), .UnicodeNoCase)
            case 1: compare = Utf8.compare(document.tracks[a.location.track].label, document.tracks[b.location.track].label, .UnicodeNoCase)
            case 2: compare = a.startUs <=> b.startUs
            case 3: compare = a.durationUs <=> b.durationUs
            }

            if compare
            {
                return descending ? -compare : compare
            }

            return a.location.track == b.location.track ? a.location.event <=> b.location.event : a.location.track <=> b.location.track
        })

        .list.header.setSortIndicator(column, descending ? .Descending : .Ascending)
        .list.setVirtualCount(cast(u32, .state.rows.count))
    }
}
