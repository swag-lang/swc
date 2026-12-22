using Core

// What each command of Swag Scope is for, in the language of the application.
//
// The lens shows it under the command line of a command, and MCP lists it as the description of
// the command. [[Gui.Lens.View.addHelp]] registers this function with the lens; a test of the
// application checks that every command of its window has one.
func commandHelp(id: string)->string
{
    switch id
    {
    case "scope.model.options":                     return appStrings().help_ModelOptions
    case "scope.model.configure":                   return appStrings().help_ModelConfigure
    case "scope.model.naturalLighting":             return appStrings().help_ModelNaturalLighting
    case "scope.model.neutralLighting":             return appStrings().help_ModelNeutralLighting
    case "scope.model.renderView.normals":          return appStrings().help_ModelRenderNormals
    case "scope.model.renderView.roughness":        return appStrings().help_ModelRenderRoughness
    case "scope.model.renderView.ambientOcclusion": return appStrings().help_ModelRenderOcclusion
    case "scope.model.enableSolarSky":              return appStrings().help_ModelSolarSky
    case "scope.model.environment.off":             return appStrings().help_ModelDisableSky
    case "scope.model.environmentLeft":             return appStrings().help_ModelEnvironmentLeft
    case "scope.model.environmentRight":            return appStrings().help_ModelEnvironmentRight
    case "scope.model.exposureUp":                  return appStrings().help_ModelExposureUp
    case "scope.model.exposureDown":                return appStrings().help_ModelExposureDown
    case "scope.model.grid":                        return appStrings().help_ModelGrid
    case "scope.model.wireframe":                   return appStrings().help_ModelWireframe
    case "scope.model.bounds":                      return appStrings().help_ModelBounds
    case "scope.model.normals":                     return appStrings().help_ModelNormals
    case "scope.model.resetOptions":                return appStrings().help_ModelResetOptions
    case "scope.model.environmentBackground":       return appStrings().help_ModelEnvironmentBackground
    case "scope.model.environment.texture":         return appStrings().help_ModelTextureSky
    case "scope.model.earlierSolarTime":            return appStrings().help_ModelEarlierSolarTime
    case "scope.model.laterSolarTime":              return appStrings().help_ModelLaterSolarTime
    case "scope.open":                              return appStrings().help_Open
    case "scope.explore":                           return appStrings().help_Explore
    case "scope.print":                             return appStrings().help_Print
    case "scope.close":                             return appStrings().help_Close
    case "scope.fullScreen":                        return appStrings().help_FullScreen
    case "scope.generalOptions":                    return appStrings().help_GeneralOptions
    case "scope.viewer.choose":                     return appStrings().help_ViewerChoose
    case "scope.text.setZoom":                      return appStrings().help_TextSetZoom
    case "scope.text.bookmark.goTo":                return appStrings().help_TextBookmarkGoTo
    case "scope.text.history.back":                 return appStrings().help_TextHistoryBack
    case "scope.text.history.forward":              return appStrings().help_TextHistoryForward
    case "scope.text.bookmark.add":                 return appStrings().help_TextBookmarkAdd
    case "scope.text.bookmark.previous":            return appStrings().help_TextBookmarkPrevious
    case "scope.text.bookmark.next":                return appStrings().help_TextBookmarkNext
    case "scope.text.bookmark.clear":               return appStrings().help_TextBookmarkClear
    case "scope.text.bookmark.rename":              return appStrings().help_TextBookmarkRename
    case "scope.text.wrap":                         return appStrings().help_TextWrap
    case "scope.text.numbers":                      return appStrings().help_TextNumbers
    case "scope.text.blanks":                       return appStrings().help_TextBlanks
    case "scope.text.tabWidth.2":                   return appStrings().help_TextTabWidth2
    case "scope.text.tabWidth.4":                   return appStrings().help_TextTabWidth4
    case "scope.text.tabWidth.8":                   return appStrings().help_TextTabWidth8
    case "scope.text.monospace":                    return appStrings().help_TextMonospace
    case "scope.viewer.zoomIn":                     return appStrings().help_ViewerZoomIn
    case "scope.viewer.zoomOut":                    return appStrings().help_ViewerZoomOut
    case "scope.viewer.zoomReset":                  return appStrings().help_ViewerZoomReset
    case "scope.text.zoomMenu":                     return appStrings().help_TextZoomMenu
    case "scope.text.options":                      return appStrings().help_TextOptions
    case "scope.file.openSibling":                  return appStrings().help_FileOpenSibling
    case "scope.viewer.revealOffset":               return appStrings().help_ViewerRevealOffset
    case "scope.reload":                            return appStrings().help_Reload
    case "scope.previousFile":                      return appStrings().help_PreviousFile
    case "scope.nextFile":                          return appStrings().help_NextFile
    case "scope.information.computeSha256":         return appStrings().help_InformationComputeSha256
    case "scope.file.openDefault":                  return appStrings().help_FileOpenDefault
    case "scope.file.openWith":                     return appStrings().help_FileOpenWith
    case "scope.file.locate":                       return appStrings().help_FileLocate
    case "scope.file.copyPath":                     return appStrings().help_FileCopyPath
    case "scope.file.copyName":                     return appStrings().help_FileCopyName
    case "scope.file.forget":                       return appStrings().help_FileForget
    case "scope.file.openLink":                     return appStrings().help_FileOpenLink
    case "scope.sameKind":                          return appStrings().help_SameKind
    case "scope.file.copyFacts":                    return appStrings().help_FileCopyFacts
    case ViewerCommands.ViewerRecent:               return appStrings().help_ViewerRecent
    case ViewerCommands.OpenViewerRecent:           return appStrings().help_OpenViewerRecent
    case ViewerCommands.ClearViewerRecent:          return appStrings().help_ClearViewerRecent
    case ViewerCommands.KeepViewerRecent:           return appStrings().help_KeepViewerRecent
    case "scope.clearHistory":                      return appStrings().help_ClearHistory
    case "scope.explore.openPlace":                 return appStrings().help_ExploreOpenPlace
    case "scope.places":                            return appStrings().help_Places
    case "scope.explore.onlineMovies":              return appStrings().help_ExploreOnlineMovies
    case "scope.explore.onlineMusic":               return appStrings().help_ExploreOnlineMusic
    case "scope.goToLine":                          return appStrings().help_GoToLine
    case "scope.find":                              return appStrings().help_Find
    case "scope.findNext":                          return appStrings().help_FindNext
    case "scope.findPrevious":                      return appStrings().help_FindPrevious
    case "scope.search.match":                      return appStrings().help_SearchMatch
    case "scope.search.matchCase":                  return appStrings().help_SearchMatchCase
    case "scope.search.wholeWord":                  return appStrings().help_SearchWholeWord
    case "scope.search.regularExpression":          return appStrings().help_SearchRegularExpression
    case "scope.information":                       return appStrings().help_Information
    case "scope.play.once":                         return appStrings().help_PlayOnce
    case "scope.play.repeat":                       return appStrings().help_PlayRepeat
    case "scope.play.folder":                       return appStrings().help_PlayFolder
    case "scope.play.shuffle":                      return appStrings().help_PlayShuffle
    case "scope.about":                             return appStrings().help_About
    case "scope.quit":                              return appStrings().help_Quit
    case "scope.outline":                           return appStrings().help_Outline
    case "scope.outline.goToHeading":               return appStrings().help_OutlineGoToHeading
    case "scope.code.setZoom":                      return appStrings().help_CodeSetZoom
    case "scope.code.zoomMenu":                     return appStrings().help_CodeZoomMenu
    case "scope.code.language.swag":                return appStrings().help_CodeLanguageSwag
    case "scope.code.matchingDelimiter":            return appStrings().help_CodeMatchingDelimiter
    case "scope.code.wrap":                         return appStrings().help_CodeWrap
    case "scope.code.numbers":                      return appStrings().help_CodeNumbers
    case "scope.code.blanks":                       return appStrings().help_CodeBlanks
    case "scope.code.options":                      return appStrings().help_CodeOptions
    case "scope.table.goToRow":                     return appStrings().help_TableGoToRow
    case "scope.table.sortColumn":                  return appStrings().help_TableSortColumn
    case "scope.table.firstRecord":                 return appStrings().help_TableFirstRecord
    case "scope.table.columnFrequencies":           return appStrings().help_TableColumnFrequencies
    case "scope.table.copyRows":                    return appStrings().help_TableCopyRows
    case "scope.table.copyRowsNames":               return appStrings().help_TableCopyRowsNames
    case "scope.markdown.configure":                return appStrings().help_MarkdownConfigure
    case "scope.markdown.zoomMenu":                 return appStrings().help_MarkdownZoomMenu
    case "scope.markdown.back":                     return appStrings().help_MarkdownBack
    case "scope.markdown.forward":                  return appStrings().help_MarkdownForward
    case "scope.markdown.options":                  return appStrings().help_MarkdownOptions
    case "scope.html.setZoom":                      return appStrings().help_HtmlSetZoom
    case "scope.html.readerView":                   return appStrings().help_HtmlReaderView
    case "scope.html.zoomMenu":                     return appStrings().help_HtmlZoomMenu
    case "scope.image.options":                     return appStrings().help_ImageOptions
    case "scope.image.tipPrevious":                 return appStrings().help_ImageTipPrevious
    case "scope.image.tipNext":                     return appStrings().help_ImageTipNext
    case "scope.image.transform":                   return appStrings().help_ImageTransform
    case "scope.image.rotateCounterClockwise":      return appStrings().help_ImageRotateCounterClockwise
    case "scope.image.rotateClockwise":             return appStrings().help_ImageRotateClockwise
    case "scope.image.mirrorHorizontal":            return appStrings().help_ImageMirrorHorizontal
    case "scope.image.mirrorVertical":              return appStrings().help_ImageMirrorVertical
    case "scope.image.resetTransform":              return appStrings().help_ImageResetTransform
    case "scope.image.copyImage":                   return appStrings().help_ImageCopyImage
    case "scope.image.tipFit":                      return appStrings().help_ImageTipFit
    case "scope.image.zoom25":                      return appStrings().help_ImageZoom25
    case "scope.image.zoom50":                      return appStrings().help_ImageZoom50
    case "scope.image.zoom100":                     return appStrings().help_ImageZoom100
    case "scope.image.zoom200":                     return appStrings().help_ImageZoom200
    case "scope.image.zoomIn":                      return appStrings().help_ImageZoomIn
    case "scope.image.zoomOut":                     return appStrings().help_ImageZoomOut
    case "scope.image.panLeft":                     return appStrings().help_ImagePanLeft
    case "scope.image.panRight":                    return appStrings().help_ImagePanRight
    case "scope.image.panUp":                       return appStrings().help_ImagePanUp
    case "scope.image.panDown":                     return appStrings().help_ImagePanDown
    case "scope.image.goToPage":                    return appStrings().help_ImageGoToPage
    case "scope.image.previousPage":                return appStrings().help_ImagePreviousPage
    case "scope.image.nextPage":                    return appStrings().help_ImageNextPage
    case "scope.image.zoomMenu":                    return appStrings().help_ImageZoomMenu
    case "scope.image.playPause":                   return appStrings().help_ImagePlayPause
    case "scope.image.playMode":                    return appStrings().help_ImagePlayMode
    case "scope.midi.configure":                    return appStrings().help_MidiConfigure
    case "scope.midi.zoom25":                       return appStrings().help_MidiZoom25
    case "scope.midi.zoom50":                       return appStrings().help_MidiZoom50
    case "scope.midi.zoom100":                      return appStrings().help_MidiZoom100
    case "scope.midi.zoom200":                      return appStrings().help_MidiZoom200
    case "scope.midi.options":                      return appStrings().help_MidiOptions
    case "scope.midi.zoomIn":                       return appStrings().help_MidiZoomIn
    case "scope.midi.zoomOut":                      return appStrings().help_MidiZoomOut
    case "scope.midi.zoomReset":                    return appStrings().help_MidiZoomReset
    case "scope.midi.zoomPitchIn":                  return appStrings().help_MidiZoomPitchIn
    case "scope.midi.zoomPitchOut":                 return appStrings().help_MidiZoomPitchOut
    case "scope.midi.fit":                          return appStrings().help_MidiFit
    case "scope.midi.zoomMenu":                     return appStrings().help_MidiZoomMenu
    case "scope.midi.tempoMarks":                   return appStrings().help_MidiTempoMarks
    case "scope.sound.goToLandmark":                return appStrings().help_SoundGoToLandmark
    case "scope.sound.goToTime":                    return appStrings().help_SoundGoToTime
    case "scope.sound.playPause":                   return appStrings().help_SoundPlayPause
    case "scope.sound.waveformChannels":            return appStrings().help_SoundWaveformChannels
    case "scope.sound.stop":                        return appStrings().help_SoundStop
    case "scope.sound.seekBackward":                return appStrings().help_SoundSeekBackward
    case "scope.sound.seekForward":                 return appStrings().help_SoundSeekForward
    case "scope.sound.goToBeginning":               return appStrings().help_SoundGoToBeginning
    case "scope.sound.goToSampleFrame":             return appStrings().help_SoundGoToSampleFrame
    case "scope.sound.waveformRange":               return appStrings().help_SoundWaveformRange
    case "scope.sound.navigationBack":              return appStrings().help_SoundNavigationBack
    case "scope.sound.navigationForward":           return appStrings().help_SoundNavigationForward
    case "scope.sound.previousLandmark":            return appStrings().help_SoundPreviousLandmark
    case "scope.sound.nextLandmark":                return appStrings().help_SoundNextLandmark
    case "scope.sound.addMarker":                   return appStrings().help_SoundAddMarker
    case "scope.sound.mute":                        return appStrings().help_SoundMute
    case "scope.sound.volumeUp":                    return appStrings().help_SoundVolumeUp
    case "scope.sound.volumeDown":                  return appStrings().help_SoundVolumeDown
    case "scope.sound.options":                     return appStrings().help_SoundOptions
    case "scope.sound.playMode":                    return appStrings().help_SoundPlayMode
    case "scope.sound.faster":                      return appStrings().help_SoundFaster
    case "scope.sound.slower":                      return appStrings().help_SoundSlower
    case "scope.sound.copyTime":                    return appStrings().help_SoundCopyTime
    case "scope.sound.loopStart":                   return appStrings().help_SoundLoopStart
    case "scope.sound.loopEnd":                     return appStrings().help_SoundLoopEnd
    case "scope.subtitle.goToTime":                 return appStrings().help_SubtitleGoToTime
    case "scope.subtitle.goToCue":                  return appStrings().help_SubtitleGoToCue
    case "scope.subtitle.copyCue":                  return appStrings().help_SubtitleCopyCue
    case "scope.subtitle.inspectCue":               return appStrings().help_SubtitleInspectCue
    case "scope.subtitle.copyDialogue":             return appStrings().help_SubtitleCopyDialogue
    case "scope.subtitle.copySelectedCues":         return appStrings().help_SubtitleCopySelectedCues
    case "scope.subtitle.copyNormalized":           return appStrings().help_SubtitleCopyNormalized
    case "scope.subtitle.exportNormalized":         return appStrings().help_SubtitleExportNormalized
    case "scope.subtitle.filterDuration":           return appStrings().help_SubtitleFilterDuration
    case "scope.subtitle.previousCue":              return appStrings().help_SubtitlePreviousCue
    case "scope.subtitle.nextCue":                  return appStrings().help_SubtitleNextCue
    case "scope.subtitle.firstCue":                 return appStrings().help_SubtitleFirstCue
    case "scope.subtitle.lastCue":                  return appStrings().help_SubtitleLastCue
    case "scope.xlsx.goToSheet":                    return appStrings().help_XlsxGoToSheet
    case "scope.xlsx.moreSheets":                   return appStrings().help_XlsxMoreSheets
    case "scope.xlsx.filter":                       return appStrings().help_XlsxFilter
    case "scope.xlsx.goToCell":                     return appStrings().help_XlsxGoToCell
    case "scope.xlsx.goToPivot":                    return appStrings().help_XlsxGoToPivot
    case "scope.xlsx.pivotGroup":                   return appStrings().help_XlsxPivotGroup
    case "scope.xlsx.pivotColumn":                  return appStrings().help_XlsxPivotColumn
    case "scope.xlsx.pivotStatus":                  return appStrings().help_XlsxPivotStatus
    case "scope.xlsx.choosePivotValues":            return appStrings().help_XlsxChoosePivotValues
    case "scope.xlsx.pivotPage":                    return appStrings().help_XlsxPivotPage
    case "scope.xlsx.goToPage":                     return appStrings().help_XlsxGoToPage
    case "scope.xlsx.previous":                     return appStrings().help_XlsxPrevious
    case "scope.xlsx.next":                         return appStrings().help_XlsxNext
    case "scope.xlsx.grid":                         return appStrings().help_XlsxGrid
    case "scope.xlsx.readText":                     return appStrings().help_XlsxReadText
    case "scope.xlsx.setZoom":                      return appStrings().help_XlsxSetZoom
    case "scope.xlsx.copyCell":                     return appStrings().help_XlsxCopyCell
    case "scope.pdf.zoom50":                        return appStrings().help_PdfZoom50
    case "scope.pdf.zoomActual":                    return appStrings().help_PdfZoomActual
    case "scope.pdf.zoom125":                       return appStrings().help_PdfZoom125
    case "scope.pdf.zoom150":                       return appStrings().help_PdfZoom150
    case "scope.pdf.zoom200":                       return appStrings().help_PdfZoom200
    case "scope.pdf.goToPage":                      return appStrings().help_PdfGoToPage
    case "scope.pdf.previous":                      return appStrings().help_PdfPrevious
    case "scope.pdf.next":                          return appStrings().help_PdfNext
    case "scope.pdf.thumbnails":                    return appStrings().help_PdfThumbnails
    case "scope.pdf.unlock":                        return Viewers.PdfDocument.texts().help_Unlock
    case "scope.pdf.exportMenu":                    return appStrings().help_PdfExportMenu
    case "scope.pdf.exportPage":                    return appStrings().help_PdfExportPage
    case "scope.pdf.exportRange":                   return appStrings().help_PdfExportRange
    case "scope.pdf.exportXmpPacket":               return appStrings().help_PdfExportXmpPacket
    case "scope.binary.extractAttachments":         return appStrings().help_PdfExtractAttachments
    case "scope.pdf.extractAttachments":            return appStrings().help_PdfExtractAttachments
    case "scope.pdf.extractImages":                 return appStrings().help_PdfExtractImages
    case "scope.pdf.back":                          return appStrings().help_PdfBack
    case "scope.pdf.forward":                       return appStrings().help_PdfForward
    case "scope.pdf.zoomIn":                        return appStrings().help_PdfZoomIn
    case "scope.pdf.zoomOut":                       return appStrings().help_PdfZoomOut
    case "scope.pdf.fit":                           return appStrings().help_PdfFit
    case "scope.pdf.fitWidth":                      return appStrings().help_PdfFitWidth
    case "scope.pdf.layoutContinuous":              return appStrings().help_PdfLayoutContinuous
    case "scope.pdf.layoutSingle":                  return appStrings().help_PdfLayoutSingle
    case "scope.pdf.presentation":                  return appStrings().help_PdfPresentation
    case "scope.pdf.zoomMenu":                      return appStrings().help_PdfZoomMenu
    case "scope.pdf.copyText":                      return appStrings().help_PdfCopyText
    case "scope.pdf.selectPage":                    return appStrings().help_PdfSelectPage
    case "scope.pdf.copyRegionImage":               return appStrings().help_PdfCopyRegionImage
    case "scope.font.showCharacter":                return appStrings().help_FontShowCharacter
    case "scope.font.chooseFace":                   return appStrings().help_FontChooseFace
    case "scope.font.goToPage":                     return appStrings().help_FontGoToPage
    case "scope.font.tables":                       return appStrings().help_FontTables
    case "scope.font.range":                        return appStrings().help_FontRange
    case "scope.font.editSample":                   return appStrings().help_FontEditSample
    case "scope.font.previousPage":                 return appStrings().help_FontPreviousPage
    case "scope.font.nextPage":                     return appStrings().help_FontNextPage
    case "scope.font.back":                         return appStrings().help_FontBack
    case "scope.font.forward":                      return appStrings().help_FontForward
    case "scope.pptx.goToPage":                     return appStrings().help_PptxGoToPage
    case "scope.pptx.previous":                     return appStrings().help_PptxPrevious
    case "scope.pptx.next":                         return appStrings().help_PptxNext
    case "scope.pptx.first":                        return appStrings().help_PptxFirst
    case "scope.pptx.last":                         return appStrings().help_PptxLast
    case "scope.pptx.thumbnails":                   return appStrings().help_PptxThumbnails
    case "scope.pptx.showSlides":                   return appStrings().help_PptxShowSlides
    case "scope.pptx.readText":                     return appStrings().help_PptxReadText
    case "scope.pptx.readNotes":                    return appStrings().help_PptxReadNotes
    case "scope.docx.setMarkup":                    return appStrings().help_DocxSetMarkup
    case "scope.docx.nextChange":                   return appStrings().help_DocxNextChange
    case "scope.docx.previousChange":               return appStrings().help_DocxPreviousChange
    case "scope.docx.goToChange":                   return appStrings().help_DocxGoToChange
    case "scope.explore.up":                        return appStrings().help_ExploreUp
    case "scope.explore.refresh":                   return appStrings().help_ExploreRefresh
    case "scope.explore.location":                  return appStrings().help_ExploreLocation
    case "scope.explore.mode.0":                    return appStrings().help_ExploreMode0
    case "scope.explore.mode.1":                    return appStrings().help_ExploreMode1
    case "scope.explore.mode.2":                    return appStrings().help_ExploreMode2
    case "scope.explore.mode.3":                    return appStrings().help_ExploreMode3
    case "scope.explore.mode.4":                    return appStrings().help_ExploreMode4
    case ViewerCommands.ModeAuto:                   return appStrings().help_ExploreModeAuto
    case "scope.explore.back":                      return appStrings().help_ExploreBack
    case "scope.explore.forward":                   return appStrings().help_ExploreForward
    case "scope.explore.clearCaches":               return appStrings().help_ExploreClearCaches
    case "scope.explore.chooseFolder":              return appStrings().help_ExploreChooseFolder
    case "scope.explore.location.copy":             return appStrings().help_ExploreLocationCopy
    case "scope.explore.location.revealArchive":    return appStrings().help_ExploreLocationRevealArchive
    case "scope.explore.sort.name":                 return appStrings().help_ExploreSortName
    case "scope.explore.sort.type":                 return appStrings().help_ExploreSortType
    case "scope.explore.sort.size":                 return appStrings().help_ExploreSortSize
    case "scope.explore.sort.modified":             return appStrings().help_ExploreSortModified
    case "scope.explore.sort.ascending":            return appStrings().help_ExploreSortAscending
    case "scope.explore.sort.descending":           return appStrings().help_ExploreSortDescending
    case "scope.explore.filter.all":                return appStrings().help_ExploreFilterAll
    case "scope.explore.filter.videos":             return appStrings().help_ExploreFilterVideos
    case "scope.explore.filter.images":             return appStrings().help_ExploreFilterImages
    case "scope.explore.filter.audio":              return appStrings().help_ExploreFilterAudio
    case "scope.explore.filter.documents":          return appStrings().help_ExploreFilterDocuments
    case "scope.explore.filter.subtitles":          return appStrings().help_ExploreFilterSubtitles
    case "scope.explore.filter.archives":           return appStrings().help_ExploreFilterArchives
    case "scope.explore.filter.folders":            return appStrings().help_ExploreFilterFolders
    case "scope.explore.chooseMusic":               return appStrings().help_ExploreChooseMusic
    case "scope.explore.openChosen":                return appStrings().help_ExploreOpenChosen
    case "scope.explore.extractAll":                return appStrings().help_ExploreExtractAll
    case "scope.explore.extractChosen":             return appStrings().help_ExploreExtractChosen
    case "scope.archive.testArchive":               return appStrings().help_ExploreTestArchive
    case "scope.archive.cancelArchiveTest":         return appStrings().help_ExploreCancelArchiveTest
    case "scope.comic.goToPage":                    return appStrings().help_ComicGoToPage
    case "scope.comic.previous":                    return appStrings().help_ComicPrevious
    case "scope.comic.next":                        return appStrings().help_ComicNext
    case "scope.comic.first":                       return appStrings().help_ComicFirst
    case "scope.comic.last":                        return appStrings().help_ComicLast
    case "scope.comic.rightToLeft":                 return appStrings().help_ComicRightToLeft
    case "scope.epub.setZoom":                      return appStrings().help_EpubSetZoom
    case "scope.epub.goToPage":                     return appStrings().help_EpubGoToPage
    case "scope.epub.back":                         return appStrings().help_EpubBack
    case "scope.epub.forward":                      return appStrings().help_EpubForward
    case "scope.epub.flow":                         return appStrings().help_EpubFlow
    case "scope.epub.paged":                        return appStrings().help_EpubPaged
    case "scope.epub.setBookmark":                  return appStrings().help_EpubSetBookmark
    case "scope.epub.previous":                     return appStrings().help_EpubPrevious
    case "scope.epub.next":                         return appStrings().help_EpubNext
    case "scope.epub.zoomMenu":                     return appStrings().help_EpubZoomMenu
    case "scope.epub.compactColumn":                return appStrings().help_EpubCompactColumn
    case "scope.epub.comfortableColumn":            return appStrings().help_EpubComfortableColumn
    case "scope.epub.wideColumn":                   return appStrings().help_EpubWideColumn
    case "scope.binary.menuGoTo":                   return appStrings().help_BinaryMenuGoTo
    case "scope.binary.toggleStructure":            return appStrings().help_BinaryToggleStructure
    case "scope.binary.menuBack":                   return appStrings().help_BinaryMenuBack
    case "scope.binary.menuForward":                return appStrings().help_BinaryMenuForward
    case "scope.binary.menuCopyAll":                return appStrings().help_BinaryMenuCopyAll
    case "scope.binary.menuCopyLine":               return appStrings().help_BinaryMenuCopyLine
    case "scope.binary.menuExpand":                 return appStrings().help_BinaryMenuExpand
    case "scope.binary.menuCollapse":               return appStrings().help_BinaryMenuCollapse
    case "scope.search.mode.search":                return appStrings().help_SearchModeSearch
    case "scope.search.mode.filter":                return appStrings().help_SearchModeFilter
    case "scope.video.setSpeed":                    return appStrings().help_VideoSetSpeed
    case "scope.video.selectAudioTrack":            return appStrings().help_VideoSelectAudioTrack
    case "scope.video.selectSubtitle":              return appStrings().help_VideoSelectSubtitle
    case "scope.video.setVolume":                   return appStrings().help_VideoSetVolume
    case "scope.video.subtitleStyle":               return appStrings().help_VideoSubtitleStyle
    case "scope.video.playPause":                   return appStrings().help_VideoPlayPause
    case "scope.video.stop":                        return appStrings().help_VideoStop
    case "scope.video.seekBackward":                return appStrings().help_VideoSeekBackward
    case "scope.video.seekForward":                 return appStrings().help_VideoSeekForward
    case "scope.video.previousFrame":               return appStrings().help_VideoPreviousFrame
    case "scope.video.nextFrame":                   return appStrings().help_VideoNextFrame
    case "scope.video.mute":                        return appStrings().help_VideoMute
    case "scope.video.subtitles":                   return appStrings().help_VideoSubtitles
    case "scope.video.loadSubtitles":               return appStrings().help_VideoLoadSubtitles
    case "scope.video.goToTime":                    return appStrings().help_VideoGoToTime
    case "scope.video.goToFrame":                   return appStrings().help_VideoGoToFrame
    case "scope.video.copyTime":                    return appStrings().help_VideoCopyTime
    case "scope.video.copyFrame":                   return appStrings().help_VideoCopyFrame
    case "scope.video.saveFrame":                   return appStrings().help_VideoSaveFrame
    case "scope.video.inspectFrame":                return appStrings().help_VideoInspectFrame
    case "scope.video.loopStart":                   return appStrings().help_VideoLoopStart
    case "scope.video.loopEnd":                     return appStrings().help_VideoLoopEnd
    case "scope.video.editLoopRange":               return appStrings().help_VideoEditLoopRange
    case "scope.video.undoSeek":                    return appStrings().help_VideoUndoSeek
    case "scope.video.playbackHelp":                return appStrings().help_VideoPlaybackHelp
    case "scope.video.audioTrack":                  return appStrings().help_VideoAudioTrack
    case "scope.video.tracks":                      return appStrings().help_VideoTracks
    case "scope.video.speed":                       return appStrings().help_VideoSpeed
    case "scope.video.options":                     return appStrings().help_VideoOptions
    }

    if Utf8.startsWith(id, "scope.text.encoding.encoding.")
    {
        return appStrings().help_Encoding
    }

    if Utf8.startsWith(id, "scope.code.language.sourcelanguage.")
    {
        return appStrings().help_CodeLanguage
    }

    if Utf8.startsWith(id, "scope.code.encoding.encoding.")
    {
        return appStrings().help_CodeEncoding
    }

    if Utf8.startsWith(id, "scope.code.tabWidth.")
    {
        return appStrings().help_CodeTabWidth
    }

    if Utf8.startsWith(id, "scope.font.block.")
    {
        return appStrings().help_FontBlock
    }

    return ""
}
