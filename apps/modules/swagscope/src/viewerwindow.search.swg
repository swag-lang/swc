using Core, Gui

impl ViewerWindow
{
    mtd findNext()
    {
        .navigateSearch(1)
    }

    mtd findPrevious()
    {
        .navigateSearch(-1)
    }

    private mtd offersSearchResults()->bool =>
        not .isExploring() and
        not .lineComparison() and
        .fileWatch.current.hasVersion and
        (.currentView is Viewers.PlainText.Panel or .currentView is Viewers.Code.Panel)

    private mtd canOpenSearchResults()->bool =>
        .offersSearchResults() and
        .searchComplete and
        not .searchMatches.isEmpty() and
        not .searchCancelled and
        .searchResults.version.sameVersion(.fileWatch.current.version)

    private mtd toggleSearchResults()
    {
        if .searchResults.projected
        {
            .searchResults.showInline()
            .refreshSearchReadout()
            .refreshSearchHighlight()
            .searchResults.list.setFocus()
        }
        else if .searchResults.isLocallyVisible()
        {
            .closeSearchResults()
        }
        else if .canOpenSearchResults()
        {
            if not .searchShown
            {
                .showSearch()
            }

            .searchResults.open()
            .layoutSearchBar()
            .searchResults.list.setFocus()
        }
    }

    private mtd canProjectSearchResults()->bool => .searchShown and .canOpenSearchResults()

    private mtd toggleSearchProjection()
    {
        if .searchResults.projected
        {
            .closeSearchResults()
        }
        else if .canProjectSearchResults()
        {
            .searchResults.openProjection()
            .layoutSearchBar()
            if .searchResults.projected
            {
                .searchOverlay.hide()
                .searchResults.list.setFocus()
            }
        }
    }

    mtd closeSearchResults()
    {
        let wasProjected = .searchResults.projected
        .searchResults.close()
        if wasProjected
        {
            .refreshSearchReadout()
            if not .searchResults.unavailable
            {
                .refreshSearchHighlight()
            }
        }
        else
        {
            .layoutSearchBar()
        }

        if .searchShown
        {
            .searchBox.setFocus()
        }
    }

    mtd revealSearchResult(index: u64)
    {
        .selectSearchMatch(index)
        .refreshSearchReadout()
    }

    mtd lineComparison()->maybe *SceneComparison
    {
        let workspace = .workspace
        let compare   = workspace?.comparison
        if workspace and
           compare and
           compare.isLocallyVisible() and
           compare.hasLineNumbers() and
           workspace.activeDocument() == me
        {
            return compare
        }

        return null
    }

    private mtd searchOptions()->Viewer.SearchOptions =>
    {
        matchCase: .searchMatchCaseOption,
        wholeWord: .searchWholeWordOption,
        regularExpression: .searchRegexOption}

    // Pops up the search options: search or filter mode when the active viewer can filter, then
    // match case, whole word and regular expression. The same choices are entries of the lens;
    // [[ViewerWindow.setSearchOption]] applies either.
    private mtd showSearchOptionsMenu()
    {
        discard .createSearchOptionsMenu().doModal(.searchOptionsButton, autoDestroy: true)
    }

    // Builds the current search choices. Kept module-visible so the menu's checked state can be
    // verified without entering a modal loop in the headless test host.
    internal mtd createSearchOptionsMenu()->*MenuCtrl
        where ends any SurfaceWnd.children
        where ends any Wnd
    {
        let texts     = appStrings()
        let menu      = MenuCtrl.createPopup(me, owner: me)
        let canFilter = not .lineComparison() and
                        .activeChoiceIndex < .instances.count and
                        .instances[.activeChoiceIndex].filterSearch != null
        if canFilter
        {
            menu.addRadioItem(texts.ui_SearchMode, ViewerCommands.SearchMode, checked: not .searchFilterMode)
            menu.addRadioItem(texts.ui_FilterMode, ViewerCommands.FilterMode, checked: .searchFilterMode)
            menu.addSeparator()
        }

        if .isExploring() and .explorer!.canSearchBelow()
        {
            let below = .explorer!.search.below
            menu.addRadioItem(texts.explore_SearchFolder, ViewerCommands.SearchFolder, checked: not below)
            menu.addRadioItem(texts.explore_SearchBelow, ViewerCommands.SearchBelow, checked: below)
            menu.addSeparator()
        }

        menu.addItem(texts.ui_SearchMatchCase, ViewerCommands.MatchCase, checked: .searchMatchCaseOption)
        menu.addItem(texts.ui_SearchWholeWord, ViewerCommands.WholeWord, checked: .searchWholeWordOption)
        menu.addItem(texts.ui_SearchRegularExpression, ViewerCommands.RegularExpression, checked: .searchRegexOption)
        if .canOpenSearchResults()
        {
            menu.addSeparator()
            menu.addItem(texts.cmd_SearchResults, ViewerCommands.SearchResults, checked: .searchResults.isLocallyVisible() and not .searchResults.projected)
            if .canProjectSearchResults()
            {
                menu.addItem(texts.cmd_SearchProjection, ViewerCommands.SearchProjection, checked: .searchResults.projected)
            }
        }

        return menu
    }

    // Validates the query in the search box: a viewer with its own query syntax judges it,
    // otherwise the text options decide whether it is a valid pattern. An empty query is valid.
    private mtd validateSearchEdit(edit: *EditBox)->EditBoxCheckResult
    {
        if not (edit.text()).count
        {
            return .Valid
        }

        if .explorerActive and .explorer
        {
            // Explorer.fill compiles the pattern once per filter pass using its own limits.
            let explorer = .explorer
            return .searchRegexOption and
                   explorer.filter.text() == edit.text() and
                   explorer.nameFilterStatus == .InvalidPattern ? .InvalidVisible : .Valid
        }

        if .lineComparison()
        {
            return .searchRegexOption and .searchRegexInvalid and .searchQuery == edit.text() ? .InvalidVisible : .Valid
        }

        if .activeChoiceIndex < .instances.count
        {
            let instance = ref .instances[.activeChoiceIndex]
            if instance.view and instance.prepareSearch
            {
                var plan: Viewer.SearchPlan
                return instance.prepareSearch(edit.text(), ref plan)
            }

            if .searchRegexOption and
               not .searchFilterMode and
               (instance.reportRegexSearch or (not instance.collectMatches and not instance.collectFileMatches))
            {
                // The viewer or the file worker compiles this query within its own limits.
                // Keep a rejection only while the edit still contains the rejected pattern.
                return .searchRegexInvalid and .searchQuery == edit.text() ? .InvalidVisible : .Valid
            }
        }

        return Viewer.patternIsValid(edit.text(), .searchOptions()) ? .Valid : .InvalidVisible
    }

    // Applies the active viewer's search wording and capabilities to the search group: placeholder,
    // tooltip, options button and field width. Leaves filter mode when the viewer cannot filter.
    private mtd refreshSearchPresentation()
    {
        if .isExploring()
        {
            let theme    = .theme()
            let iconSize = themeActionIconSize(.themeMetrics())
            .searchToolTip = appStrings().ui_FilterFiles
            .searchBox.setPlaceholder(.searchToolTip)
            .searchBox.toolTip = .searchToolTip
            .searchBox.setIcon(theme.icon(.Search, iconSize))
            .searchOptionsButton.show()
            .searchOptionsButton.setIcon(theme.icon(.MatchWholeWord, iconSize))
            .searchOptionsButton.toolTip = appStrings().ui_SearchOptions
            .searchNavigation.hide()
            .searchBox.resize(SearchFieldWidth, 36)
            .searchGroup.applyLayout()
            .layoutSearchBar()
            return
        }

        .searchNavigation.show()
        var presentation: Viewer.SearchPresentation
        presentation.placeholder = appStrings().ui_Search
        if not .lineComparison() and .activeChoiceIndex < .instances.count
        {
            let instance = ref .instances[.activeChoiceIndex]
            if instance.view and instance.describeSearch
            {
                instance.describeSearch(ref presentation)
            }
        }

        if not presentation.canFilter
        {
            .searchFilterMode = false
        }

        if .searchFilterMode
        {
            .searchToolTip = #move presentation.filterToolTip
            .searchPlaceholder = #move presentation.filterPlaceholder
        }
        else
        {
            .searchToolTip = #move presentation.toolTip
            .searchPlaceholder = #move presentation.placeholder
        }

        .searchBox.toolTip = .searchToolTip
        .searchOptionsButton.show(presentation.useTextOptions or presentation.canFilter)
        let theme    = .theme()
        let iconSize = themeActionIconSize(.themeMetrics())
        if presentation.canFilter
        {
            .searchOptionsButton.setIcon(theme.icon(.searchFilterMode ? .Filter : .Search, iconSize))
            .searchBox.setIcon({})
        }
        else
        {
            // The gear belongs to the options of the viewer, in its own bar; the matching rules
            // of the search take a glyph of their own.
            .searchOptionsButton.setIcon(theme.icon(.MatchWholeWord, iconSize))
            .searchBox.setIcon(theme.icon(.Search, iconSize))
        }

        var searchToolTip = appStrings().ui_SearchOptions
        if presentation.canFilter
        {
            searchToolTip = .searchFilterMode ? appStrings().ui_FilterMode : appStrings().ui_SearchMode
        }

        .searchOptionsButton.toolTip = searchToolTip

        // With no options button, let the enlarged field meet navigation directly. Keeping the
        // usual inter-group gap as well would leave an empty button-sized visual group.
        let hasMenu = presentation.useTextOptions or presentation.canFilter
        .searchBox.resize(hasMenu ? SearchFieldWidth : SearchNoOptionsFieldWidth, 36)
        discard .searchBox.revalidate()
        .searchGroup.applyLayout()
        .layoutSearchBar()
    }

    // A query edited over scrolled source text updates the count until the reader navigates.
    private mtd hasScrolledSource()->bool
    {
        if .lineComparison()
        {
            return false
        }

        switch .currentView
        {
        case Viewers.Code.Panel as view:      return view.editor.scrollPosition().y > 0
        case Viewers.PlainText.Panel as view: return view.editor.scrollPosition().y > 0
        default: return false
        }
    }

    // Searches the active viewer again for the text of the search box. Filter mode hands the query
    // to the viewer's filter; otherwise matches come from the viewer or a scan of the file.
    // A restored or scrolled document can rebuild results without moving its viewport.
    mtd restartSearch(keepPosition = false, direction = 0_s32)
    {
        if .isExploring()
        {
            // The Explorer stays visible until the file viewer replaces it. The shared field is
            // cleared for that file, but its empty text must not erase the folder's filter.
            if .explorerTransition
            {
                return
            }

            if .explorer!.filter.text() == .searchBox.text()
            {
                .explorer.applyQuery()
            }
            else
            {
                .explorer.filter.setText(.searchBox.text())
            }

            .refreshSearchReadout()
            return
        }

        if let comparison = .lineComparison()
        {
            .forgetSearch()
            .searchComparison       = comparison
            .searchQuery            = .searchBox.text()
            .searchPendingDirection = direction
            .searchKeepPosition     = keepPosition
            if not .searchQuery.isEmpty()
            {
                let status = comparison.collectMatches(.searchQuery, .searchOptions(), ref .searchMatches, ref .searchMatchesCapped)
                .searchRegexInvalid = status == .InvalidPattern
                .searchCancelled    = status == .Cancelled
                if not .searchCancelled
                {
                    .searchError = viewerRegexSearchError(status) orelse ""
                }

                discard .searchBox.revalidate()
            }

            .finishSearch()
            comparison.invalidate()
            return
        }

        // Capture viewer-owned query context before clearing the previous result presentation.
        // A hexadecimal selection is also the scope for a `selection:` query, and clearing the
        // old search mark may collapse that selection.
        var preparedPlan:    Viewer.SearchPlan
        var preparedState  = EditBoxCheckResult.Incomplete
        var hasPreparedPlan: bool
        let requestedQuery = .searchBox.text()
        if .searchBox.isEnabled() and
           not .currentFile.isEmpty() and
           .activeChoiceIndex < .instances.count and
           not .searchFilterMode and
           requestedQuery.count
        {
            let candidate = ref .instances[.activeChoiceIndex]
            if candidate.prepareSearch and candidate.view and not candidate.collectMatches
            {
                preparedState   = candidate.prepareSearch(requestedQuery, ref preparedPlan)
                hasPreparedPlan = true
            }
        }

        .forgetSearch()
        .searchPendingDirection = direction
        .searchKeepPosition     = keepPosition
        switch .currentView
        {
        case Viewers.Trace.Panel as trace where trace.occurrences and trace.occurrences.isLocallyVisible(): .searchKeepPosition = true
        }

        .searchQuery     = requestedQuery
        .searchSpan      = Math.max(.searchQuery.length, 1)
        .searchStartedAt = Time.monotonicMicroseconds()
        .searchError.clear()
        defer .refreshSearchReadout()

        if not .searchBox.isEnabled() or
           .currentFile.isEmpty() or
           .activeChoiceIndex >= .instances.count
        {
            return
        }

        let instance = ref .instances[.activeChoiceIndex]
        if .searchFilterMode and instance.filterSearch and instance.view
        {
            instance.filterSearch(.searchQuery, .searchOptions())
            .searchComplete = true
            return
        }

        // Leaving filter mode restores the complete report before the same field starts finding
        // occurrences in it. An empty filter is also delivered above, so clearing the field is an
        // immediate return to the unfiltered tree.
        if instance.filterSearch and instance.view
        {
            instance.filterSearch("", .searchOptions())
        }

        if .searchQuery.isEmpty()
        {
            return
        }

        let ownsRegex = .searchRegexOption and instance.reportRegexSearch and instance.view
        if not .searchBox.isValid() and not ownsRegex and not (instance.prepareSearch and instance.view)
        {
            .searchComplete = true
            return
        }

        if instance.collectMatches and instance.view
        {
            .searchProgress = 0
            if .collectViewerMatches()
            {
                .finishSearch()
            }
            else
            {
                .continueViewerSearch()
            }

            return
        }

        if instance.prepareSearch and instance.view
        {
            var plan  = preparedPlan
            let state = hasPreparedPlan ? preparedState : instance.prepareSearch(.searchQuery, ref plan)
            if state != .Valid
            {
                .searchComplete   = true
                .searchIncomplete = state == .Incomplete
                if state == .InvalidVisible
                {
                    .searchError = #move plan.error
                }

                return
            }

            .searchSpan      = Math.max(plan.span, 1)
            .searchByteRange = plan.byteRange
        }

        if instance.useSearchMatches and instance.view
        {
            instance.useSearchMatches(ref .searchMatches)
        }

        .beginSearch()
    }

    // Asks the active viewer for the matches it can answer for now, and reports whether it has
    // answered for the whole document.
    //
    // A viewer that extracts its text in the background answers a page at a time. Its first match
    // is revealed as soon as it exists rather than once the last page has been read, and the rest
    // of the document keeps being read behind it.
    private mtd collectViewerMatches()->bool
    {
        let instance = ref .instances[.activeChoiceIndex]
        var options  = .searchOptions()
        var expression: Parser.RegExp
        if options.regularExpression and not instance.reportRegexSearch
        {
            catch expression.compile(.searchQuery, ignoreCase: not options.matchCase) { return true }
            options.expression = ref expression
        }

        let complete = instance.collectMatches!(.searchQuery, options, ref .searchProgress, ref .searchMatches)
        if complete and options.regularExpression and instance.reportRegexSearch
        {
            var report = instance.reportRegexSearch()
            .searchRegexInvalid  = report.invalidPattern
            .searchCancelled     = report.cancelled
            .searchMatchesCapped = report.capped
            .searchError         = #move report.error
            discard .searchBox.revalidate()
        }

        if .searchMatches.count > SearchMatchLimit
        {
            .searchMatches.resize(SearchMatchLimit)
            .searchMatchesCapped = true
            return true
        }

        return complete
    }

    // Comes back to a viewer still reading its document from the search timer.
    private mtd continueViewerSearch()
    {
        .searchTimer = .addTimer(Viewer.BackgroundPollInterval)
        .presentSearchResults()
    }

    // Moves to the next or previous match. During a scan, remember a move beyond the
    // current results until more arrive or wrapping is possible.
    private mtd navigateSearch(direction: s32)
    {
        if not .searchBox.isEnabled() or
           .isExploring() or
           .searchFilterMode or
           not (.searchBox.text()).count
        {
            return
        }

        if .searchQuery != .searchBox.text()
        {
            .restartSearch(direction: direction)
            return
        }

        if .searchResults.projected
        {
            .searchResults.navigateProjection(direction)
            return
        }

        .searchPendingDirection = direction
        .presentSearchResults()
    }

    private mtd presentSearchResults()
    {
        defer .refreshSearchReadout()
        let count = .searchMatches.count
        if not count
        {
            return
        }

        let direction = .searchPendingDirection
        let selected  = .searchIndex < count
        if not direction
        {
            if not selected and .searchKeepPosition and .searchComplete and .searchBox.hasFocus()
            {
                .selectVisibleSourceResult()
            }
            else if not selected and not .searchKeepPosition
            {
                .selectSearchMatch(0)
            }

            return
        }

        var index: u64
        if direction < 0
        {
            if .searchComplete or (selected and .searchIndex > 0)
            {
                index = selected and .searchIndex > 0 ? .searchIndex - 1 : count - 1
            }
            else
            {
                return
            }
        }
        else if selected and .searchIndex + 1 < count
        {
            index = .searchIndex + 1
        }
        else if selected and not .searchComplete
        {
            return
        }

        .searchPendingDirection = 0
        .selectSearchMatch(index, direction)
    }

    private mtd selectVisibleSourceResult()
    {
        let matches = .searchMatches.toSlice()
        var index   = Swag.U64.Max
        switch .currentView
        {
        case Viewers.Code.Panel as view: index = Viewer.selectVisibleSourceMatch(view.editor, view.residentText, view.encoding, view.residentStart, view.bytesRead, matches)
        case Viewers.PlainText.Panel as view where view.displayedEncoding == view.encoding: index = Viewer.selectVisibleSourceMatch(view.editor, view.residentText, view.encoding, view.residentStart, view.bytesRead, matches)
        }

        if index < matches.count
        {
            .searchIndex = index
            .searchMatch = matches[index].offset
            .refreshSearchHighlight()
        }
    }

    // Shows the search state in the count label, its tooltip and the navigation buttons: an error,
    // an invalid pattern, a running count, no match, or the current position.
    mtd refreshSearchReadout()
    {
        defer .layoutSearchBar()
        if .isExploring()
        {
            .searchCountLabel.setText("")
            .searchCountLabel.toolTip = ""
            .searchPrevious.enable(false)
            .searchNext.enable(false)
            .searchCancelButton.show(false)
            .searchCancelButton.enable(false)
            .searchBox.toolTip = viewerRegexSearchError(.explorer!.nameFilterStatus) orelse .searchToolTip.toString()
            return
        }

        if .searchFilterMode
        {
            .searchCountLabel.setText("")
            .searchCountLabel.toolTip = ""
            .searchPrevious.enable(false)
            .searchNext.enable(false)
            .searchCancelButton.show(false)
            .searchCancelButton.enable(false)
            .searchBox.toolTip = .searchBox.isValid() ? .searchToolTip.toString() : appStrings().ui_SearchInvalidRegularExpression
            return
        }

        switch .currentView
        {
        case Viewers.Trace.Panel as trace: trace.occurrences?.publish(.searchMatches.toSlice(), .searchQuery, .searchComplete, .searchMatchesCapped, .searchCancelled)
        }

        if .searchQuery.isEmpty() or .searchIncomplete
        {
            .searchCountLabel.setText("")
            .searchCountLabel.toolTip = ""
        }
        else if not .searchError.isEmpty()
        {
            .searchCountLabel.setText("!")
            .searchCountLabel.toolTip = .searchError
        }
        else if not .searchBox.isValid()
        {
            .searchCountLabel.setText("!")
            .searchCountLabel.toolTip = appStrings().ui_SearchInvalidRegularExpression
        }
        else if not .searchComplete
        {
            var total = Format.toString("%", .searchMatches.count)
            if .searchMatchesCapped
            {
                total += "+"
            }

            let selected = .searchIndex < .searchMatches.count
            let status   = selected ? Format.toString("%/%…", .searchIndex + 1, total) :
                           .searchMatches.count ? Format.toString("%…", total) : String.from("…")
            .searchCountLabel.toolTip = appStrings().ui_Searching
            if .searchStream.isOpen()
            {
                let processed = displaySize(.searchProcessed)
                .searchCountLabel.toolTip = Format.toString(appStrings().ui_SearchProgress,
                                                            processed,
                                                            displaySize(.searchTotalBytes))
            }

            if .searchMatchesCapped
            {
                .searchCountLabel.toolTip += Format.toString(" · %",
                                                             Format.toString(appStrings().ui_SearchResultsLimited, SearchMatchLimit))
            }

            .searchCountLabel.setText(status)
        }
        else if .searchMatches.isEmpty()
        {
            .searchCountLabel.setText(.searchCancelled ? "0…" : "0/0")
            .searchCountLabel.toolTip = .searchCancelled ?
                                        .searchCancelledText() :
                                        appStrings().ui_NoMatch
            if not .searchCancelled and .activeChoiceIndex < .instances.count
            {
                let instance = ref .instances[.activeChoiceIndex]
                if instance.view and instance.explainSearch
                {
                    let reason = instance.explainSearch(.searchQuery)
                    if not reason.isEmpty()
                    {
                        .searchCountLabel.toolTip = Format.toString("% · %", appStrings().ui_NoMatch, reason)
                    }
                }
            }
        }
        else
        {
            var total = Format.toString("%", .searchMatches.count)
            if .searchMatchesCapped
            {
                total += "+"
            }

            let ordinal  = .searchResults.projected ? cast(u64, .searchResults.list.focusIndex) : .searchIndex
            let selected = ordinal < .searchMatches.count
            .searchCountLabel.setText(selected ? Format.toString("%/%", ordinal + 1, total) : total)
            .searchCountLabel.toolTip = selected ? String.from(.searchCountLabel.text()) :
                                        Format.toString(appStrings().ui_SearchUnselected, total)
            if .searchMatchesCapped
            {
                .searchCountLabel.toolTip = Format.toString(appStrings().ui_SearchResultsLimited, SearchMatchLimit)
            }

            if .searchCancelled
            {
                .searchCountLabel.setText(Format.toString("%…", .searchCountLabel.text()))
                .searchCountLabel.toolTip = .searchCancelledText()
                if .searchMatchesCapped
                {
                    .searchCountLabel.toolTip += Format.toString(" · %",
                                                                 Format.toString(appStrings().ui_SearchResultsLimited, SearchMatchLimit))
                }
            }

            // A count over a document some of which could not be read says what it leaves out.
            if .activeChoiceIndex < .instances.count
            {
                let instance = ref .instances[.activeChoiceIndex]
                if instance.view and instance.explainSearch
                {
                    let reason = instance.explainSearch(.searchQuery)
                    if not reason.isEmpty()
                    {
                        // Mark a count whose search could not cover the whole document. The
                        // tooltip names the missing pages or unreadable text.
                        .searchCountLabel.setText(Format.toString("%*", .searchCountLabel.text()))
                        .searchCountLabel.toolTip = Format.toString("% · %", .searchCountLabel.text(), reason)
                    }
                }
            }
        }

        let canNavigate = not .searchQuery.isEmpty() and
                          not .searchIncomplete and
                          .searchError.isEmpty() and
                          .searchBox.isValid() and
                          (not .searchComplete or not .searchMatches.isEmpty())
        .searchPrevious.enable(canNavigate)
        .searchNext.enable(canNavigate)
        let canCancel = .searchTimer and Time.monotonicMicroseconds() - .searchStartedAt >= SearchCancelDelayMicroseconds
        .searchCancelButton.show(canCancel)
        .searchCancelButton.enable(canCancel)
        .searchBox.toolTip = .searchError.isEmpty() ? .searchToolTip.toString() : .searchError.toString()
    }

    private mtd searchCancelledText()->String
    {
        if not .searchTotalBytes
        {
            return String.from(appStrings().ui_SearchStopped)
        }

        return Format.toString(appStrings().ui_SearchCancelled, displaySize(.searchProcessed))
    }

    // Scrolls the active viewer to the current match and refreshes the readout and highlight, leaving
    // the keyboard in the search box when the reveal started there.
    private mtd selectSearchMatch(index: u64, direction = 1_s32)
    {
        defer .searchResults.follow(.searchIndex)
        let preserveSearchFocus = .searchBox.hasFocus()
        defer if preserveSearchFocus
        {
            .searchBox.setFocus()
        }

        var candidate = index
        while candidate < .searchMatches.count
        {
            let match = .searchMatches[candidate]
            if .revealSearchMatch(match)
            {
                .searchIndex = candidate
                .searchMatch = match.offset
                .refreshSearchHighlight()
                return
            }

            // A viewer that still opens its file has no location for any match yet: the match waits for the load to end.
            if .isViewerLoading()
            {
                return
            }

            // A viewer may reject an occurrence that no longer has a location to reveal.
            .searchMatches.removeAtOrdered(candidate)
            if .searchIndex == candidate
            {
                .searchIndex = Swag.U64.Max
                .searchMatch = Swag.U64.Max
                .searchOverlay.hide()
            }
            else if .searchIndex != Swag.U64.Max and .searchIndex > candidate
            {
                .searchIndex -= 1
            }

            if .searchMatches.isEmpty()
            {
                return
            }

            if direction < 0
            {
                candidate = candidate ? candidate - 1 : .searchMatches.count - 1
            }
            else if candidate == .searchMatches.count and .searchComplete
            {
                candidate = 0
            }

            if candidate == .searchIndex
            {
                return
            }
        }
    }

    private mtd const isViewerLoading()->bool
    {
        if .activeChoiceIndex >= .instances.count
        {
            return false
        }

        let instance = ref .instances[.activeChoiceIndex]
        return instance.view and instance.isLoading and instance.isLoading()
    }

    // Selects the first match of a search whose matches arrived while the viewer was still opening its file.
    mtd selectLoadedSearchMatch()
    {
        if .searchIndex >= .searchMatches.count and not .searchKeepPosition and not .isViewerLoading()
        {
            .selectSearchMatch(0)
            .refreshSearchReadout()
        }
    }

    private mtd revealSearchMatch(match: Viewer.SearchMatch)->bool
    {
        if let comparison = .searchComparison
        {
            if comparison != .lineComparison()
            {
                return false
            }

            comparison.revealLineRow(match.major)
            return true
        }

        if .activeChoiceIndex >= .instances.count
        {
            return false
        }

        let instance = ref .instances[.activeChoiceIndex]
        return instance.revealMatch and instance.view and instance.revealMatch(match, .searchQuery)
    }

    // Places the highlight over the current match, clipped to the viewer, and keeps polling its bounds
    // on a timer while it stays current. Hides the highlight when the viewer cannot locate the match.
    private mtd refreshSearchHighlight()
    {
        if .searchResults.projected or
           .searchComparison or
           .searchIndex >= .searchMatches.count or
           .activeChoiceIndex >= .instances.count
        {
            .searchOverlay.hide()
            return
        }

        let instance = ref .instances[.activeChoiceIndex]
        if not instance.view or not instance.searchBounds
        {
            .searchOverlay.hide()
            return
        }

        var bounds: Math.Rectangle
        if instance.searchBounds(.searchMatches[.searchIndex], ref bounds)
        {
            let viewport = instance.view.surfaceRect()
            bounds.intersect(viewport)
            if not bounds.isEmpty()
            {
                .searchOverlay.showMatch(bounds)
            }
            else
            {
                .searchOverlay.hide()
            }
        }
        else
        {
            .searchOverlay.hide()
        }

        // A streamed document can materialize the result after revealMatch returns, and any
        // viewer can still adjust its scroll or layout. Follow the geometry for as long as this
        // occurrence is current rather than freezing an overlay at yesterday's coordinates.
        if not .searchBoundsTimer
        {
            .searchBoundsTimer = .addTimer(SearchBoundsPoll)
        }
    }

    private mtd finishSearch()
    {
        .stopSearch(clearPresentation: false)
        .searchComplete = true
        .presentSearchResults()
        .searchPendingDirection = 0
    }

    // Stops the current scan immediately while preserving matches already found.
    mtd cancelSearch()
    {
        if not .searchTimer
        {
            return
        }

        if .searchRegexOption and .activeChoiceIndex < .instances.count
        {
            let instance = ref .instances[.activeChoiceIndex]
            if instance.view and instance.reportRegexSearch and instance.clearSearch
            {
                instance.clearSearch()
            }
        }

        .searchCancelled        = true
        .searchPendingDirection = 0
        .finishSearch()
    }

    // Opens the search strip above the document and gives it the keyboard.
    mtd showSearch()
    {
        if not .searchBox.isEnabled()
        {
            return
        }

        if .isExploring()
        {
            .explorer!.openFilter()
            return
        }

        // In a shallow cell the second overlay would leave no readable sheet.
        // Trace embeds its field in the very header a floating sheet covers.
        let inlineTrace = .traceSearchNavigation() != null
        if .infoSheet.isLocallyVisible() and not .infoSheet.docked and (inlineTrace or .clientRect().height < 280)
        {
            .closeInformation()
        }

        if not inlineTrace
        {
            .searchShown = true
            if not .searchBar.isLocallyVisible()
            {
                discard .app().animator.arrive(.searchBar, {0, -.themeMetrics().motion_AnchorTravel})
            }
        }

        if .searchComparison != .lineComparison()
        {
            .updateSearchAvailability(keepPosition: .hasScrolledSource())
        }

        .updateDocumentInsets()
        .documentHost.applyLayout()
        .layoutFloatingParts()
        .explorer?.layoutTools()
        .searchBox.setFocus()
        .searchBox.selectAll()
    }

    // Puts the find bar away and gives the keyboard back to the document. The query stays: the
    // next and previous matches still answer their keys, and the bar comes back holding it.
    mtd hideSearch()
    {
        if .isExploring()
        {
            // An empty field closes; one holding a query stays open for it to be edited.
            if .searchBox.text().count == 0
            {
                .explorer!.closeFilter()
            }
            else
            {
                .explorer!.focusContent()
            }

            return
        }

        if .traceSearchNavigation()
        {
            .viewerFocusTarget()?.setFocus()
            return
        }

        .searchShown = false
        let wasProjected = .searchResults.projected
        .searchResults.close()
        if wasProjected and not .searchResults.unavailable
        {
            .refreshSearchHighlight()
        }

        discard .app().animator.leave(.searchBar)
        .updateDocumentInsets()
        .documentHost.applyLayout()
        .layoutFloatingParts()
        .viewerFocusTarget()?.setFocus()
    }

    // Keeps document navigation available while the search field owns the keyboard. Page keys
    // also work from the rest of the action bar; when focus is already inside the viewer the
    // forwarding helper declines and the original event follows its normal path.
    mtd routeSearchNavigationKey(evt: *KeyEvent)->bool
    {
        if .forwardingViewerKey or evt.kind != .Pressed
        {
            return false
        }

        let focus     = .focusedWindow()
        let searching = .searchGroup.isVisible() and focus and .searchGroup.isOwnerOf(focus)
        if searching and evt.key == .Escape
        {
            if .searchResults.projected
            {
                .closeSearchResults()
            }
            else
            {
                .hideSearch()
            }

            return true
        }

        if searching and evt.key == .Return and evt.modifiers == .Shift
        {
            .findPrevious()
            return true
        }

        if .searchResults.projected
        {
            return false
        }

        if Viewer.pageKeyDirection(evt)
        {
            return .forwardKeyToViewer(evt, takeFocus: false)
        }

        if .searchIndex >= .searchMatches.count
        {
            return false
        }

        let pageKey         = evt.modifiers == .None and (evt.key == .PageUp or evt.key == .PageDown)
        let focused         = .focusedWindow()
        let inSearchField   = focused and (focused == .searchBox or .searchBox.isOwnerOf(focused))
        let fieldNavigation = inSearchField and
                              ((evt.modifiers == .None and (evt.key == .Up or evt.key == .Down)) or
                               (evt.modifiers == .Control and (evt.key == .Home or evt.key == .End)))
        if not pageKey and not fieldNavigation
        {
            return false
        }

        return .forwardKeyToViewer(evt, takeFocus: false)
    }

    // Offers the find bar only while the active viewer can reveal matches, keeps it on screen
    // while the reader asked for it, and restarts the search for the new viewer. An open lens asks
    // the new viewer for its rows as well.
    mtd updateSearchAvailability(keepPosition = false)
    {
        let active    = .activeChoiceIndex < .instances.count
        let available = (.isExploring() and not .explorer!.treeMode and not .explorer!.showingPlaces()) or
                        .lineComparison() != null or
                        (active and .instances[.activeChoiceIndex].revealMatch != null)
        let focused        = .focusedWindow()
        let searchHadFocus = focused and (focused == .searchGroup or .searchGroup.isOwnerOf(focused))

        .refreshSearchPresentation()
        .searchBox.enable(available)
        .searchOptionsButton.enable(available)
        .searchBar.show(available and .searchShown and not .traceSearchNavigation() and not .isExploring())
        .updateDocumentInsets()
        .documentHost.applyLayout()
        .currentActions?.show()
        .layoutSearchBar()
        .restartSearch(keepPosition: keepPosition)
        if not available and searchHadFocus
        {
            .viewerFocusTarget()?.setFocus()
        }

        // The rows a viewer gave the lens run on that viewer, which a failure, a reload or another
        // file may have destroyed while the lens stayed open.
        if .lens.isOpen()
        {
            .lens.refresh()
        }
    }

    // Cancels the search in progress and hides its highlight; `clearPresentation` also clears the
    // matches the viewer highlights.
    mtd stopSearch(clearPresentation = true)
    {
        .stopTimer(ref .searchTimer)
        .fileRegex.cancel()

        .searchStream.close()
        .searchCarry.clear()
        if clearPresentation
        {
            .searchResults.close()
            .searchResults.version = {}
            .searchComparison?.invalidate()
            .searchComparison = null
        }

        if clearPresentation and .activeChoiceIndex < .instances.count
        {
            let instance = ref .instances[.activeChoiceIndex]
            if instance.view and instance.useSearchMatches
            {
                instance.useSearchMatches(null)
            }

            if instance.view and instance.clearSearch
            {
                instance.clearSearch()
            }
        }

        if clearPresentation
        {
            .stopTimer(ref .searchBoundsTimer)
            .searchOverlay.hide()
        }
    }

    // Stops the search and forgets its query, its matches, and the match it was on.
    mtd forgetSearch()
    {
        .stopSearch()
        .searchQuery.clear()
        .searchMatches.clear()
        .searchIndex            = Swag.U64.Max
        .searchMatch            = Swag.U64.Max
        .searchComplete         = false
        .searchIncomplete       = false
        .searchTotalBytes       = 0
        .searchMatchesCapped    = false
        .searchCancelled        = false
        .searchRegexInvalid     = false
        .searchPendingDirection = 0
        .searchByteRange        = {}
        .searchBytesRead        = 0
        .searchProcessed        = 0
        .searchError.clear()
    }

    mtd beginSearch()
    {
        .searchMatchesCapped = false
        .searchCancelled     = false
        if .offersSearchResults()
        {
            .searchResults.version = .fileWatch.current.version
        }

        let instance = ref .instances[.activeChoiceIndex]
        let decoder  = instance.fileEncoding
        .searchEncoding = decoder ? decoder() : .Utf8
        if .searchRegexOption and not instance.collectFileMatches
        {
            .advanceFileRegex()
            return
        }

        .searchStream = catch File.openReadLive(.currentFile)
        {
            .searchError = .searchByteRange.length ? appStrings().ui_SearchRangeUnavailable : appStrings().ui_SearchReadFailed

            .finishSearch()
            return
        }

        .searchTotalBytes = 0
        catch { .searchTotalBytes = try .searchStream.size() }

        .searchBytesRead = 0
        .searchCarryBase = 0
        if .searchByteRange.length > 0
        {
            let byteRange = .searchByteRange
            if .searchTotalBytes < byteRange.offset or byteRange.length > .searchTotalBytes - byteRange.offset
            {
                .searchError = appStrings().ui_SearchRangeUnavailable
                .finishSearch()
                return
            }

            catch .searchStream.seek(.Begin, byteRange.offset)
            {
                .searchError = appStrings().ui_SearchRangeUnavailable
                .finishSearch()
                return
            }

            .searchTotalBytes = byteRange.length
            .searchCarryBase  = byteRange.offset
        }

        .searchProcessed = 0
        .searchCarry.clear()
        .searchTimer = .addTimer(1_ms)
        .refreshSearchReadout()
    }

    private mtd advanceFileRegex()
    {
        if not .fileRegex.isCurrent
        {
            if not .fileRegex.task.isPending()
            {
                .fileRegex.start(.currentFile, .searchQuery, .searchEncoding, .searchByteRange, .searchMatchCaseOption, .searchWholeWordOption)
            }

            .continueViewerSearch()
            return
        }

        if .fileRegex.task.isPending()
        {
            .continueViewerSearch()
            return
        }

        .fileRegex.isCurrent = false
        var outcome = catch .fileRegex.task.take()
        {
            .searchError = .searchByteRange.length ? appStrings().ui_SearchRangeUnavailable : appStrings().ui_SearchReadFailed
            .finishSearch()
            return
        }

        let texts = appStrings()
        switch #complete outcome.status
        {
        case .Complete:
            .searchMatches       = #move outcome.matches
            .searchMatchesCapped = outcome.capped

        case .InvalidPattern:
            .searchRegexInvalid = true
            .searchError        = texts.ui_SearchInvalidRegularExpression
            discard .searchBox.revalidate()

        case .PatternLimit:
            .searchError = texts.ui_SearchRegexPatternLimit

        case .SourceLimit:
            let size = displaySize(FileRegexSearch.SourceByteLimit)
            .searchError = Format.toString(texts.ui_SearchRegexSourceLimit, size)

        case .WorkLimit:
            .searchError = texts.ui_SearchRegexWorkLimit

        case .Cancelled:
            .searchCancelled = true
        }

        .finishSearch()
    }

    // Advances the incremental search by one timer tick, through the viewer's collector or one
    // chunk of the file. Matches near a chunk's end wait for the next chunk, so a match crossing
    // the boundary is found once and whole.
    mtd searchStep()
    {
        if .activeChoiceIndex >= .instances.count
        {
            return
        }

        if .instances[.activeChoiceIndex].collectMatches and .instances[.activeChoiceIndex].view
        {
            if .collectViewerMatches()
            {
                .finishSearch()
            }
            else
            {
                .continueViewerSearch()
            }

            return
        }

        if .searchRegexOption and not .instances[.activeChoiceIndex].collectFileMatches
        {
            .advanceFileRegex()
            return
        }

        if not .searchStream.isOpen()
        {
            return
        }

        let rangeOrigin    = .searchByteRange.length > 0 ? .searchByteRange.offset : 0
        let rangeRemaining = .searchByteRange.length > 0 ? .searchTotalBytes - .searchBytesRead : SearchChunkSize
        let requested      = Math.min(SearchChunkSize, rangeRemaining)
        var bytes: Array!{u8}
        bytes.resize(requested)
        let count = catch .searchStream.read(bytes.toSlice())
        {
            .searchError = .searchByteRange.length ? appStrings().ui_SearchRangeUnavailable : appStrings().ui_SearchReadFailed

            .finishSearch()
            return
        }

        .searchBytesRead += count
        bytes.resize(count)
        .searchCarry += cast(string, bytes.toSlice())
        let eof = count == 0 or (.searchByteRange.length > 0 and .searchBytesRead == .searchTotalBytes)
        if .searchByteRange.length > 0 and count == 0 and .searchBytesRead < .searchTotalBytes
        {
            .searchError = appStrings().ui_SearchRangeUnavailable
            .finishSearch()
            return
        }

        let instance  = ref .instances[.activeChoiceIndex]
        let unit      = Text.unitSize(.searchEncoding)
        let deferSize = (instance.collectFileMatches ? .searchSpan : .searchSpan * 4) + SearchCarryMargin * unit
        var stableEnd = 0_u64
        if eof
        {
            stableEnd = .searchCarry.length
        }
        else if .searchCarry.length > deferSize
        {
            stableEnd = .searchCarry.length - deferSize
            if not instance.collectFileMatches
            {
                stableEnd = searchCharacterBoundary(.searchCarry, stableEnd, .searchEncoding)
            }
        }

        let absoluteProcessed = rangeOrigin + .searchProcessed
        let absoluteEnd       = .searchCarryBase + stableEnd
        var next              = absoluteEnd
        var candidates: Array!{Viewer.SearchMatch}
        if instance.collectFileMatches and instance.view
        {
            instance.collectFileMatches(.searchCarry, .searchCarryBase, ref candidates)
        }
        else
        {
            next = Viewer.collectFileTextMatches(.searchCarry,
                                                 .searchQuery,
                                                 .searchEncoding,
                                                 .searchOptions(),
                                                 .searchCarryBase,
                                                 absoluteProcessed,
                                                 absoluteEnd,
                                                 ref candidates)
        }

        for match in candidates where match.offset >= absoluteProcessed and match.offset < absoluteEnd
        {
            if .searchMatches.count < SearchMatchLimit
            {
                .searchMatches.add(match)
            }
            else
            {
                .searchMatchesCapped = true
            }
        }

        .searchProcessed = next - rangeOrigin
        if eof
        {
            .finishSearch()
            return
        }

        var retainStart = stableEnd > SearchCarryMargin * unit ? stableEnd - SearchCarryMargin * unit : 0
        if not instance.collectFileMatches
        {
            retainStart = searchCharacterBoundary(.searchCarry, retainStart, .searchEncoding)
        }

        .searchCarryBase += retainStart
        .searchCarry     = .searchCarry.toString()[retainStart to]
        .searchTimer     = .addTimer(1_ms)
        .presentSearchResults()
    }
}

// Leaves a carried text window on a complete encoded character, including surrogate pairs.
private func searchCharacterBoundary(text: string, offset: u64, encoding: Text.Encoding)->u64
{
    let unit = Text.unitSize(encoding)
    var at   = offset - offset % unit
    switch encoding
    {
    case .Utf8:
        while at and at < text.count and (text[at] & 0xC0) == 0x80
        {
            at -= 1
        }

    case .Utf16Le, .Utf16Be:
        let highByte = at + (encoding == .Utf16Le ? 1 : 0)
        if at and highByte < text.count and (text[highByte] & 0xFC) == 0xDC
        {
            at -= unit
        }

    default:
        break
    }

    return at
}
