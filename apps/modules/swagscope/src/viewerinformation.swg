#global internal

using Core, Gui, Pixel, Video

// The viewer-owned information session used by both a selected file and an open document.
// It creates the corresponding viewer without playback, reuses its information callback, and
// enriches its identity asynchronously through the same privacy-aware artwork service.
struct ViewerInformation
{
    using wnd:           Wnd
    late window:         *ViewerWindow
    viewer:              maybe *EmbeddedViewer
    entry:               ExplorerEntry
    hasSubject:          bool
    location:            String
    subjectLocation:     String
    archivePath:         String
    archiveRevision:     u64
    extracted:           String
    extractedRange:      Viewers.Archive.MemberRange
    linkTarget:          String
    extractedBudget:     Viewers.Archive.PreviewBudget
    retiredExtractions:  Array!{String}
    onlinePending:       bool
    extractionAttempted: bool
    extractionTimer:     maybe *Timer     // Tries again once other previews release their decode work.
    extractionFailure:   String
    locationName:        String
    status:              String
    selectedChoice:      ViewerPluginChoice
    isArchive:           bool
    archive:             Viewers.Archive.Zip
    archiveVerification: Viewers.Archive.MemberVerification
    album:               bool
    preview:             ExplorerPreview
    settings:            String
    loadedSettings:      String
    loadedPath:          String
    digest:              ViewerFileDigest
    selectedFileFacts:   ViewerFileFacts
    picture:             Texture
    pdfPreview:          ViewerPdfPreview
    refreshing:          bool
    includeAction:       bool
    includeTechnical:    bool = true
    includeFile:         bool = true
    refreshPosted:       bool
    needsRetirement:     bool
}

impl ViewerInformation
{
    const ExtractionRetryDelay: Time.Duration = 50_ms

    func create(parent: *Wnd, window: *ViewerWindow)->*ViewerInformation
    {
        let result = Wnd.create!{ViewerInformation}(parent, "scope.information.source")
        result.window    = window
        result.dockStyle = .None
        result.hide()
        result.hookOnChildEvent = func|source = result|(_, evt)
        {
            if evt is TaskEvent
            {
                source.postRefresh()
            }

            return false
        }

        return result
    }

    mtd selectExplorer(explorer: *Explorer)
    {
        if explorer.listing.isArchive and
           (.archivePath != explorer.listing.path or .archiveRevision != explorer.listingRevision)
        {
            .hasSubject = false
        }

        if explorer.selected < explorer.entries.count
        {
            let entry = ref explorer.entries[explorer.selected]
            .select(entry, localFile: not explorer.listing.isArchive)
            .archiveVerification = explorer.archiveMemberVerification(entry.archiveIndex)
        }
        else
        {
            .hasSubject          = false
            .entry               = {}
            .selectedFileFacts   = {}
            .archiveVerification = {}
            .stop()
        }

        .location = explorer.listing.isArchive ? explorer.folder : explorer.listing.path
        Path.normalize(ref .location)
        .subjectLocation = explorer.locationText()
        .archivePath     = explorer.listing.path
        .archiveRevision = explorer.listingRevision
        .locationName    = explorer.locationName()
        .status          = explorer.status.text()
        .isArchive       = explorer.listing.isArchive
        .archive         = explorer.listing.archive
        .album           = explorer.grid.board == .Album
    }

    mtd selectFile()
    {
        let path = .window.currentFile.toString()
        var entry: ExplorerEntry
        entry.path = path
        entry.name = Path.fileName(path) orelse path
        let observed = ref .window.fileWatch.current
        if observed.availability == .Present
        {
            entry.size = ViewerFileWatch.observedSize(observed)
            if not observed.info.fullName.isEmpty()
            {
                entry.creationStamp = Hash.hash64(observed.info.creationTime)
                entry.modifiedStamp = Hash.hash64(observed.info.lastWriteTime)
                entry.modified      = observed.info.lastWriteTime.toString(.DateTimeIsoHm)
            }
        }

        .select(ref entry, localFile: false)
        .location = Path.directoryName(path) orelse ""
        Path.normalize(ref .location)
        .locationName        = ViewerHome.folderText(path)
        .isArchive           = false
        .archiveVerification = {}
        .album               = false
    }

    private mtd select(selection: *const ExplorerEntry, localFile = true)
    {
        var subject = deref selection
        if not localFile or
           selection.directory or
           not .hasSubject or
           not Path.equals(selection.path, .entry.path)
        {
            .selectedFileFacts = {}
        }

        if localFile and not selection.directory and not selection.path.isEmpty()
        {
            catch
            {
                let info     = try File.info(selection.path)
                let modified = Hash.hash64(info.lastWriteTime)
                let created  = Hash.hash64(info.creationTime)
                let known    = selection.modifiedStamp != 0 or selection.creationStamp != 0
                let changed  = known and
                               (selection.size != info.size or
                                (selection.modifiedStamp != 0 and selection.modifiedStamp != modified) or
                                (selection.creationStamp != 0 and selection.creationStamp != created))
                if changed
                {
                    subject = {name: selection.name, path: selection.path}
                }

                .selectedFileFacts    = ViewerFileFacts.fromMetadata(ref info)
                subject.size          = info.size
                subject.creationStamp = created
                subject.modifiedStamp = modified
                subject.modified      = info.lastWriteTime.toString(.DateTimeIsoHm)
            }
        }

        let entry = ref subject
        if not .hasSubject or
           .entry.path != entry.path or
           .entry.name != entry.name or
           .entry.size != entry.size or
           .entry.archiveIndex != entry.archiveIndex or
           .entry.modifiedStamp != entry.modifiedStamp
        {
            .closePdfPreview()
            .preview.task.cancel()
            .onlinePending       = false
            .extractionAttempted = false
            .extractionFailure.clear()
            .linkTarget.clear()
            .extractedRange = {}
            if not .extracted.isEmpty()
            {
                .retiredExtractions.add(.extracted)
                .extracted.clear()
            }

            .needsRetirement = .viewer != null
            .loadedPath.clear()
            .loadedSettings.clear()
            .app().renderer.removeTexture(ref .picture)
            .entry      = deref entry
            .hasSubject = true
            if entry.archiveLink or (.isArchive and .archive.isDebian())
            {
                .selectedChoice = {}
            }
            else if .window.activeChoiceIndex < .window.choices.count and
                    not entry.path.isEmpty() and
                    Path.equals(.window.currentFile, entry.path)
            {
                .selectedChoice = .window.choices[.window.activeChoiceIndex]
            }
            else
            {
                .selectedChoice = {}
                let choices = .window.index.choices(entry.path.isEmpty() ? entry.name.toString() : entry.path.toString())
                if not choices.isEmpty()
                {
                    .selectedChoice = choices[0]
                }
            }
        }
        else if not .picture.isValid() and
                (entry.path.isEmpty() or
                 not entry.movie().title.isEmpty() or
                 not entry.music().title.isEmpty() or
                 not entry.music().track.isEmpty())
        {
            // Reuse already published artwork, without taking its texture ownership.
            .entry = deref entry
        }
    }

    mtd request()
    {
        if .refreshing
        {
            return
        }

        .refreshing = true
        defer .refreshing = false
        if .needsRetirement and .viewer
        {
            let viewer: Viewer.Embedded = .viewer
            if not viewer.retire()
            {
                return
            }

            .needsRetirement = false
        }

        for file in .retiredExtractions
        {
            .window.archivePreviews.remove(deref file)
        }

        .retiredExtractions.clear()
        if not .window.infoSheet.isLocallyVisible() or
           not .hasSubject or
           .entry.directory or
           (.isArchive and .archive.isDebian())
        {
            return
        }

        if .pdfPreview.active
        {
            if .canPreviewPdf()
            {
                .requestPdfPreview()
                return
            }

            .closePdfPreview()
        }

        if .isArchive and .extracted.isEmpty() and not .matchesCurrentFile()
        {
            if not .preview.started and
               not .extractionAttempted and
               not .extractionTimer and
               .entry.archiveIndex < .archive.entries.count
            {
                .extractionAttempted    = true
                .preview.path           = .entry.path
                .preview.archivePath    = .archivePath
                .preview.generation     = .archiveRevision
                .preview.index          = .entry.archiveIndex
                .preview.entry          = .archive.entries[.entry.archiveIndex]
                .preview.archiveBudget  = .window.explorer?.archiveBudgetFor(.archivePath) orelse {}
                .preview.archiveVersion = .archive.sourceVersion
                .preview.opening        = true
                .preview.online         = false
                .preview.musicArtwork   = false
                .preview.durationHint   = 0
                .preview.privacy        = .window.privacy.policy(.archivePath)
                .preview.start(me)
            }

            return
        }

        let file    = .isArchive ? .extracted.toString() : .entry.path.toString()
        let showing = .matchesCurrentFile() and .window.activeChoiceIndex < .window.instances.count
        if not showing and not File.exists(file)
        {
            return
        }

        if not showing and not .viewer
        {
            .viewer = EmbeddedViewer.create(me, .window)
            .viewer.informationOnly = true
            .viewer.hide()
        }

        if not showing and .viewer and .viewer.fileName != file
        {
            let viewer: Viewer.Embedded = .viewer
            if not viewer.retire()
            {
                return
            }

            if .isArchive
            {
                .viewer.archiveBudget = .extractedBudget
            }

            catch viewer.open(file, .entry.name)
        }

        if not showing and .viewer
        {
            for choice, index in .viewer.choices where choice.key == .selectedChoice.key and index != .viewer.activeIndex
            {
                discard .viewer.activate(cast(u32, index))
                break
            }
        }

        if .isArchive or not .hasMediaSelection()
        {
            return
        }

        let settings = ThumbnailSettings.capture(.window, ref .entry)
        if not .settings.isEmpty() and settings != .settings
        {
            .onlinePending = false
            let previous = catch ThumbnailSettings.decode(.settings) orelse {}
            let current  = catch ThumbnailSettings.decode(settings) orelse {}
            if previous.onlineMovies and not current.onlineMovies
            {
                .entry.media.setMovie({})
            }

            if previous.onlineMusic and not current.onlineMusic
            {
                .entry.media.setMusic({})
            }
        }

        .settings = settings
        if .preview.started
        {
            if .preview.path != .entry.path or .preview.settings != .settings
            {
                .preview.task.cancel()
            }

            return
        }

        if .loadedPath == .entry.path and .loadedSettings == .settings
        {
            return
        }

        .preview.path = .entry.path
        .preview.archivePath.clear()
        .preview.opening      = false
        .preview.settings     = .settings
        .preview.online       = .onlinePending
        .preview.musicArtwork = .window.onlineMusic and albumAudio(file)
        .preview.durationHint = .entry.duration
        .preview.privacy      = .window.privacy.policy(.entry.path)
        .preview.start(me)
    }

    mtd hasPendingWork()->bool => .extractionTimer != null or
                                  (.preview.started and not .preview.isDone()) or
                                  (.pdfPreview.started and not .pdfPreview.isDone()) or
                                  (.digest.load.started and not .digest.load.isDone()) or
                                  .needsRetirement

    mtd stop()
    {
        .closePdfPreview()
        .preview.task.cancel()
        if .digest.load.started
        {
            .forgetDigest()
        }

        .needsRetirement = .viewer != null
        .request()
    }

    // Refresh only after the viewer has finished handling its event, so retirement cannot
    // destroy a viewer while one of its own callbacks is still on the stack.
    mtd postRefresh()
        where ends any Application
        where ends me
    {
        if .refreshPosted
        {
            return
        }

        .refreshPosted = true
        .postCommandEvent("scope.information.ready")
    }

    // Dispatches the entire sheet to the corresponding viewer, including its shared file identity.
    mtd describe(sheet: *InfoSheet, includeAction = false, includeTechnical = true, includeFile = true)
    {
        .includeAction    = includeAction
        .includeTechnical = includeTechnical
        .includeFile      = includeFile
        if .matchesCurrentFile() and .window.activeChoiceIndex < .window.choices.count
        {
            .selectedChoice = .window.choices[.window.activeChoiceIndex]
        }

        .request()
        if .pdfPreview.active and sheet == .window.infoSheet
        {
            return
        }

        let instance = .session()
        if instance and instance.describeInformation
        {
            instance.describeInformation(sheet)
        }
        else
        {
            .present(sheet)
        }
    }

    // Completes a viewer's information callback with its media identity, artwork and file readings.
    mtd present(sheet: *InfoSheet)
    {
        let page = sheet.pageIndex
        sheet.clear()
        let media = .hasMediaSelection()
        if media
        {
            sheet.beginPage(MediaInfoRow{field: .Media}.label())
        }

        .describeContent(sheet, .includeAction, includeTechnical: .includeTechnical and not media, includeFile: .includeFile and not media)
        if sheet == .window.infoSheet and .canPreviewPdf()
        {
            let preview = sheet.setSecondaryAction(Viewers.PdfDocument.texts().ui_PreviewPages, "scope.pdf.preview")
            preview.sigPressed += func|information = me|(_) { information.openPdfPreview() }
        }

        if media and .includeTechnical
        {
            sheet.beginPage(MediaInfoRow{field: .Technical}.label())
            .describeSelectedTechnical(sheet, includeFile: .includeFile, labelled: false)
        }

        sheet.selectPage(page)
    }

    private mtd matchesCurrentFile()->bool
    {
        if .entry.archiveLink or .window.currentFile.isEmpty()
        {
            return false
        }

        if Path.equals(.window.currentFile, .entry.path)
        {
            return true
        }

        if .window.explorer and .isArchive
        {
            let logical = Format.toString("%/%", .window.explorer.logicalPath(.archivePath), .entry.path)
            return Path.equals(.window.explorer.logicalPath(.window.currentFile), logical)
        }

        return false
    }

    private mtd session()->maybe *ViewerSession
    {
        if .matchesCurrentFile() and .window.activeChoiceIndex < .window.instances.count
        {
            return ref .window.instances[.window.activeChoiceIndex]
        }

        if .viewer and
           (.viewer.fileName == .entry.path or (.isArchive and .viewer.fileName == .extracted)) and
           .viewer.activeIndex < .viewer.instances.count
        {
            return ref .viewer.instances[.viewer.activeIndex]
        }

        return null
    }

    private mtd openActionName()->String
    {
        let point = .entry.directory ? null : .window.resumePoint(.entry.path)
        return point ? point.positionText() : String.from(appStrings().cmd_OpenChosen)
    }

    // Describes the chosen item in `sheet`: its picture, its title, the figures and the readings
    // known of it, then the file itself; with nothing chosen, the location and how much it holds.
    private mtd describeContent(sheet: *InfoSheet, includeAction = true, includeTechnical = true, includeFile = true)
    {
        let strings = appStrings()
        if not .hasSubject
        {
            sheet.setSubjectFile(.archivePath, directory: not .isArchive)
            sheet.setTitle(.locationName)
            sheet.setIdentity(.subjectLocation)
            sheet.addText(.status)
            return
        }

        let entry = ref .entry
        if not entry.archiveLink
        {
            sheet.setSubjectFile(entry.name, directory: entry.directory)
        }

        if .hasMediaSelection() and entry.texture.isValid() and entry.texture.width > 1
        {
            sheet.setPicture(entry.texture)
            sheet.setPictureBeside(true)
        }

        sheet.setTitle(safeMediaText(.selectionTitle(entry)))
        sheet.setIdentity(.selectionIdentity(entry))

        // A film is headed by its poster, its title, its year and length, and its rating, the
        // figure a reader of a film comes for, with its source as its unit; then the action, what
        // it tells, who made it and played in it, and at its foot who said so.
        if not entry.movie().title.isEmpty()
        {
            sheet.setPictureBeside(true)
            if not entry.movie().imdbRating.isEmpty()
            {
                var rating = safeMediaText(entry.movie().imdbRating)
                let slash  = Utf8.indexOf(rating, "/")
                if slash != Swag.U64.Max
                {
                    rating = String.from(rating.toString()[0 until slash])
                }

                sheet.addFact(rating, entry.movie().ratingSource == "TMDB" ? "TMDB" : "IMDb")
            }

            .addMediaFigures(sheet)
            if includeAction
            {
                sheet.setAction(.openActionName(), ViewerCommands.OpenChosen)
            }

            for genre in Tokenize.split(entry.movie().genre, ",")
            {
                let name = Latin1.trim(genre)
                if name.count
                {
                    sheet.addTag(safeMediaText(name))
                }
            }

            if entry.movie().overview.length
            {
                sheet.addText(safeMediaText(entry.movie().overview))
            }

            addSheetReading(sheet, strings.explore_Director, entry.movie().director)
            addSheetReading(sheet, strings.explore_Cast, entry.movie().actors)
            if includeTechnical
            {
                .describeSelectedTechnical(sheet, includeFile: includeFile)
            }

            if not entry.movie().sources.isEmpty()
            {
                sheet.addFootnote(Format.toString("% %", strings.explore_Sources, safeMediaText(entry.movie().sources)))
            }

            return
        }

        // A recording, or an album, is headed by its cover and its length; then what it is part
        // of, and at its foot where these readings came from.
        if not entry.music().track.isEmpty() or not entry.music().title.isEmpty()
        {
            if entry.texture.isValid() and entry.texture.width > 1
            {
                sheet.setPictureBeside(true)
            }

            if entry.duration
            {
                sheet.addFact(formatDuration(entry.duration))
            }

            .addMediaFigures(sheet)

            // The album page already offers Play in Voltage: its sheet keeps the quiet form.
            if includeAction
            {
                sheet.setAction(.openActionName(), ViewerCommands.OpenChosen, quiet: .album)
            }

            if not entry.directory and not entry.music().track.isEmpty()
            {
                addSheetReading(sheet, strings.explore_Album, entry.music().title)
            }

            addSheetReading(sheet, strings.explore_Artist, entry.music().artist)
            if entry.music().albumArtist != entry.music().artist
            {
                addSheetReading(sheet, strings.explore_AlbumArtist, entry.music().albumArtist)
            }

            addSheetReading(sheet, strings.explore_FirstRelease, entry.music().date)
            if includeTechnical
            {
                .describeSelectedTechnical(sheet, includeFile: includeFile)
            }

            if entry.music().source == "tags"
            {
                sheet.addFootnote(Format.toString("% %", strings.explore_Source, strings.explore_FileTags))
            }
            else if not entry.music().source.isEmpty()
            {
                sheet.addFootnote(Format.toString("% %", strings.explore_Source, "MusicBrainz"))
            }

            return
        }

        // A rating is the figure a reader of a film comes for, with its source as its unit.
        if not entry.movie().imdbRating.isEmpty()
        {
            sheet.addFact(safeMediaText(entry.movie().imdbRating), entry.movie().ratingSource == "TMDB" ? "TMDB" : "IMDb")
        }

        if entry.duration
        {
            addFigure(sheet, sheetDuration(entry.duration))
        }

        .addMediaFigures(sheet)

        if .isArchive and entry.archiveIndex < .archive.entries.count
        {
            if includeAction and not entry.archiveLink and not .archive.isDebian()
            {
                sheet.setAction(strings.cmd_OpenChosen, ViewerCommands.OpenChosen)
                sheet.setSecondaryAction(strings.cmd_Extract, ViewerCommands.ExtractChosen)
            }

            if includeTechnical
            {
                .describeSelectedTechnical(sheet, includeFile: includeFile)
            }

            return
        }

        if includeAction
        {
            sheet.setAction(.openActionName(), ViewerCommands.OpenChosen)
            if .isArchive and not .archive.isDebian()
            {
                sheet.setSecondaryAction(strings.cmd_Extract, ViewerCommands.ExtractChosen)
            }
        }

        if includeTechnical
        {
            .describeSelectedTechnical(sheet, includeFile: includeFile)
        }
        else if includeFile
        {
            sheet.addSection(strings.explore_FileProperties)
            .describeSelectedFile(sheet)
        }

        // A film without online details says how to get them.
        if isFilmFile(entry) and not .window.onlineMovies
        {
            sheet.addFootnote(strings.explore_OnlineOff, strings.explore_TurnOn, ViewerCommands.OnlineMovies)
        }
    }

    // Adds what tells a film or a recording apart at a glance: the size and rate of its picture, or
    // how its sound was taken, then the size of its file.
    private mtd addMediaFigures(sheet: *InfoSheet)
    {
        if not .hasMediaSelection() or .entry.directory
        {
            return
        }

        switch .session()?.view orelse null
        {
        case Viewers.Film.Panel as film:
            for ref row in film.information.rows where row.field == .Dimensions or row.field == .FrameRate
            {
                addFigure(sheet, row.value)
            }

        case Viewers.Sound.Panel as sound:
            let tenths = (sound.sound.sampleRateHz() + 50) / 100
            let rate   = tenths % 10 ? Format.toString("%.%", tenths / 10, tenths % 10) : Format.toString("%", tenths / 10)
            sheet.addFact(rate, "kHz")
            sheet.addFact(channelsText(cast(u32, sound.sound.numChannels())))

        default:
            break
        }

        if .entry.size
        {
            addFigure(sheet, displaySize(.entry.size), .displayedFileFacts().sizeText())
        }
    }

    // Returns the title the sheet gives `entry`: what a film or a recording is called, the title
    // a film's own file name gives, or its name.
    private mtd selectionTitle(entry: *const ExplorerEntry)->String
    {
        if not entry.movie().title.isEmpty()
        {
            return String.from(entry.movie().title)
        }

        if not entry.directory and not entry.music().track.isEmpty()
        {
            return String.from(entry.music().track)
        }

        if not entry.music().title.isEmpty()
        {
            return String.from(entry.music().title)
        }

        if isFilmFile(entry)
        {
            let query = MovieQuery.fromFile(entry.name)
            if not query.title.isEmpty()
            {
                return query.title
            }
        }

        return String.from(entry.name)
    }

    // Returns the identity line of `entry`: a film's year and length, a recording's artist and
    // album, or the kind of a file and where it stands, after the year a film's file name gives.
    private mtd selectionIdentity(entry: *const ExplorerEntry)->String
    {
        let strings = appStrings()
        if not entry.movie().title.isEmpty()
        {
            var parts: Array!{String}
            if entry.movie().date.length >= 4
            {
                parts.add(String.from(entry.movie().date.toString()[0 until 4]))
            }

            if entry.duration >= 60
            {
                let minutes = Format.toString("%{02}", (entry.duration / 60) % 60)
                parts.add(Format.toString(strings.explore_Length, entry.duration / 3600, minutes))
            }

            return parts.isEmpty() ? String.from(entry.name) : joinMeasures(parts.toSlice())
        }

        if not entry.music().track.isEmpty() or not entry.music().title.isEmpty()
        {
            var parts: Array!{String}
            parts.add(safeMediaText(entry.music().artist))
            if not entry.directory and not entry.music().track.isEmpty()
            {
                parts.add(safeMediaText(entry.music().title))
            }
            else if entry.music().date.length
            {
                parts.add(safeMediaText(entry.music().date))
            }

            let identity = joinMeasures(parts.toSlice())
            return identity.isEmpty() ? String.from(entry.name) : identity
        }

        // A file is placed by its kind and by the folder, or the archive folder, it stands in.
        var place = String.from(.location)
        if place.length and place.back() == '/'
        {
            place.removeBack()
        }

        let kind = String.toUpper(Path.extension(entry.name) orelse "", .Unicode)
        if entry.directory or entry.archiveLink or kind.length <= 1
        {
            return place
        }

        let identity = Format.toString("% · %", kind.toString()[1 to], place)
        let year     = isFilmFile(entry) ? MovieQuery.fromFile(entry.name).year : String.from("")
        return year.isEmpty() ? identity : Format.toString("% · %", year, identity)
    }

    // Adds the measurements already read for a thumbnail or a listing cell; the size of a picture
    // is one of the figures heading the sheet.
    private mtd describeTechnical(sheet: *InfoSheet, entry: *const ExplorerEntry, labelled = true)
    {
        var data = MediaInfoData{}
        if labelled
        {
            data.add(.Technical, group: true)
        }

        for row in entry.technical.rows
        {
            data.rows.add(row)
        }

        if entry.width and entry.height
        {
            data.add(.Dimensions, Format.toString("% × % px", entry.width, entry.height))
        }

        if entry.pages
        {
            data.add(.Pages, Format.toString("%", entry.pages))
        }

        if entry.lines
        {
            data.add(.Lines, Format.toString("%", entry.lines))
        }

        if entry.sections
        {
            data.add(.Sections, Format.toString("%", entry.sections))
        }

        if entry.members
        {
            data.add(.Members, Format.toString("%", entry.members))
        }

        if not entry.face.isEmpty()
        {
            data.add(.Typeface, entry.face)
        }

        data.describe(sheet)
    }

    // Adds the readings of the file of the chosen item: its name when the sheet is titled by
    // what it holds, and when it changed.
    mtd describeSelectedFile(sheet: *InfoSheet)
        where ends sheet
    {
        if not .hasSubject
        {
            return
        }

        let entry   = ref .entry
        let strings = appStrings()
        if .selectionTitle(entry) != entry.name
        {
            sheet.addReading(strings.explore_Name, entry.name)
        }

        let kind = entry.directory ? strings.ui_Folder : (Path.extension(entry.name) orelse strings.explore_FileProperties)
        sheet.addReading(strings.explore_Type, kind)

        let facts = .displayedFileFacts()
        if not .isArchive and not entry.directory
        {
            let size = facts.available ? facts.size : entry.size
            sheet.addReading(strings.explore_Size, displaySize(size), copyValue: Format.toString("%", size))
        }

        if not entry.modified.isEmpty()
        {
            sheet.addReading(strings.explore_Modified, safeMediaText(entry.modified), copyValue: ViewerFileFacts.timeText(.isArchive ? entry.when : facts.modified))
        }

        if facts.available and facts.created.isValid()
        {
            sheet.addReading(strings.explore_Created,
                             facts.created.toLocal().toString(.DateTimeIsoHm),
                             copyValue: ViewerFileFacts.timeText(facts.created))
        }

        if facts.available and facts.accessed.isValid()
        {
            sheet.addReading(strings.explore_Accessed,
                             facts.accessed.toLocal().toString(.DateTimeIsoHm),
                             copyValue: ViewerFileFacts.timeText(facts.accessed))
        }

        if not .isArchive and not entry.attributesText().isEmpty()
        {
            sheet.addReading(strings.explore_Attributes,
                             entry.attributesText(),
                             copyValue: entry.attributesText())
        }

        .describeDigest(sheet)
    }

    private mtd displayedFileFacts()->ViewerFileFacts
    {
        if .isArchive or .entry.directory
        {
            return {}
        }

        if .matchesCurrentFile()
        {
            return ViewerFileFacts.fromOpened(ref .window.fileWatch.current)
        }

        return .selectedFileFacts
    }

    // Films and recordings keep the same two pages even while online enrichment is off or pending.
    mtd hasMediaSelection()->bool => .hasSubject and
                                     (.selectedChoice.key == "video" or
                                      .selectedChoice.key == "sound" or
                                      not .entry.movie().title.isEmpty() or
                                      not .entry.music().title.isEmpty() or
                                      not .entry.music().track.isEmpty())

    // Adds the technical page of the chosen item: what its thumbnail measured, then its file.
    //
    // On its own page the readings need no section label: the page is named for them.
    mtd describeSelectedTechnical(sheet: *InfoSheet, includePreview = true, includeFile = true, labelled = true)
    {
        if not .hasSubject
        {
            return
        }

        let entry = ref .entry
        if includePreview
        {
            let instance = .session()
            if instance and instance.localInformation
            {
                instance.localInformation(sheet)
            }
            else if instance and not instance.details.isEmpty()
            {
                sheet.addText(instance.details)
            }
            else
            {
                .describeTechnical(sheet, entry, labelled)
            }

            if instance and not instance.failureReason.isEmpty()
            {
                sheet.addNote(instance.failureReason)
            }
            else if not .extractionFailure.isEmpty()
            {
                sheet.addNote(.extractionFailure)
            }
        }

        if not includeFile
        {
            return
        }

        if entry.directory and entry.children != Swag.U64.Max
        {
            addFigure(sheet, entry.children == 1 ? appStrings().explore_OneItem : Format.toString(appStrings().explore_Count, entry.children))
        }
        else if not entry.directory and not entry.converted
        {
            addFigure(sheet, displaySize(entry.size), .displayedFileFacts().sizeText())
        }

        if .isArchive and entry.archiveIndex < .archive.entries.count
        {
            let child  = .matchesCurrentFile() ? .window.explorer?.tryFindArchiveChild(.window.currentFile) : null
            let member = child ? ref child.member : ref .archive.entries[entry.archiveIndex]
            var range  = child ? child.packedRange : .extractedRange
            if not range.known and .archiveVerification.range.known
            {
                range = .archiveVerification.range
            }

            Viewers.Archive.describeMember(sheet, member, range, .linkTarget, debianVersion: .archive.debianVersion)
            if .archiveVerification.state != .None
            {
                sheet.addReading(Viewers.Archive.texts().ui_ColVerification, Viewers.Archive.verificationText(.archiveVerification.state), mono: false)
                if not .archiveVerification.detail.isEmpty()
                {
                    sheet.addNote(.archiveVerification.detail)
                }
            }
        }

        sheet.addSection(appStrings().explore_FileProperties)
        .describeSelectedFile(sheet)
        .describeViewerChoice(sheet)
    }

    private mtd describeViewerChoice(sheet: *InfoSheet)
    {
        let choice = ref .selectedChoice
        if choice.key.isEmpty() or choice.pluginIndex >= .window.index.plugins.count
        {
            return
        }

        let strings = appStrings()
        let plugin  = ref .window.index.plugins[choice.pluginIndex]
        sheet.addReading(strings.ui_Viewer, plugin.displayName(), mono: false)

        var evidence: String
        switch choice.source
        {
        case .Unknown:   return
        case .FileName:  evidence = Format.toString(strings.explore_DetectionName, choice.selector)
        case .Extension: evidence = Format.toString(strings.explore_DetectionExtension, choice.selector)
        case .Content:   evidence = strings.explore_DetectionContent
        case .Fallback:  evidence = strings.explore_DetectionFallback
        }

        sheet.addReading(strings.explore_Detection, evidence, mono: false)
    }
}

impl IWnd for ViewerInformation
{
    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if .finishDigest(evt)
        {
            return
        }

        if .finishPdfPreview(evt)
        {
            return
        }

        if .preview.claim(evt)
        {
            .preview.wait()
            let sameSubject = .preview.opening ?
                              .isArchive and
                              .preview.archivePath == .archivePath and
                              .preview.index == .entry.archiveIndex and
                              .preview.generation == .archiveRevision :
                              .preview.settings == .settings
            if not .preview.task.isCancelled() and .preview.path == .entry.path and sameSubject
            {
                if .preview.opening and .preview.poolBusy
                {
                    .extractionAttempted = false
                    if not .extractionTimer
                    {
                        .extractionTimer = .addTimer(ExtractionRetryDelay)
                    }
                }
                else if .preview.opening
                {
                    .extractionFailure = .preview.error
                    .extracted         = .preview.temporary
                    .extractedBudget   = .preview.archiveBudget
                    .extractedRange    = .preview.archiveRange
                    .linkTarget        = #move .preview.linkTarget
                    .preview.temporary.clear()
                    if not .extracted.isEmpty()
                    {
                        .window.privacy.inherit(.extracted, .archivePath)
                    }
                }

                .onlinePending  = .preview.needsOnline
                .entry.duration = Math.max(.entry.duration, .preview.durationHint)
                .loadedPath     = .preview.path
                .loadedSettings = .preview.settings
                if .preview.image.isValid()
                {
                    .app().renderer.removeTexture(ref .picture)
                    .picture        = .app().renderer.addImage(ref .preview.image)
                    .entry.texture  = .picture
                    .entry.duration = thumbnailDuration(ref .preview.image)
                    let movie = MovieSummary.fromImage(ref .preview.image)
                    let music = MusicSummary.fromImage(ref .preview.image)
                    if not movie.title.isEmpty()
                    {
                        .entry.media.setMovie(movie)
                    }

                    if not music.title.isEmpty() or not music.track.isEmpty()
                    {
                        .entry.media.setMusic(music)
                    }
                }

                if .preview.needsOnline
                {
                    .loadedSettings.clear()
                    .preview.online = true
                }
            }

            .preview.clearTemporary()
            .window.explorer?.releasePreviews()
        }
        else
        {
            evt.accepted = false
        }

        .request()
        if .window.infoSheet.isLocallyVisible()
        {
            .window.refreshInformation()
        }
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if evt.timer != .extractionTimer
        {
            return
        }

        .stopTimer(ref .extractionTimer)
        .request()
    }

    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        if evt.id != "scope.information.ready"
        {
            evt.accepted = false
            return
        }

        .refreshPosted = false
        .request()
        if .window.infoSheet.isLocallyVisible()
        {
            .window.refreshInformation()
        }
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .pdfPreview.cancel(.app().renderer)
        .pdfPreview.wait()
        .pdfPreview.clearDocument()
        .preview.task.cancel()
        .preview.wait()
        .preview.clearTemporary()
        .app().renderer.removeTexture(ref .picture)
        .window.archivePreviews.remove(.extracted)
        for file in .retiredExtractions
        {
            .window.archivePreviews.remove(deref file)
        }
    }
}

private func isFilmFile(entry: *const ExplorerEntry)->bool => not entry.directory and not albumAudio(entry.name) and Reader.canOpen(entry.name)

// Adds a reading of `value` under `label` to the sheet, unless nothing is known of it.
private func addSheetReading(sheet: *InfoSheet, label, value: string, mono = false)
{
    if value.count
    {
        sheet.addReading(label, safeMediaText(value), mono: mono)
    }
}
