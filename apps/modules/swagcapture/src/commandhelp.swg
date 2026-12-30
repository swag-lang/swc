#global #[Swag.StrictSafety]
using Core

// What each command of Swag Capture is for, in the language of the application.
//
// The lens shows it under the command line of a command, and MCP lists it as the description of
// the command. [[Gui.Lens.View.addHelp]] registers this function with the lens; a test of the
// application checks that every command of its window has one.
func commandHelp(id: string)->string
{
    switch id
    {
    case "capture.screen.area":               return appStrings().help_ScreenArea
    case ActionCapture.CopyAreaAndQuit:       return appStrings().help_ScreenCopyAreaAndQuit
    case "capture.screen.record":             return appStrings().help_ScreenRecord
    case "capture.screen.recordVideo":        return appStrings().help_ScreenRecordVideo
    case "capture.screen.recordScreen":       return appStrings().help_ScreenRecordScreen
    case "capture.screen.recordActiveWindow": return appStrings().help_ScreenRecordActiveWindow
    case "capture.screen.lastArea":           return appStrings().help_ScreenLastArea
    case "capture.screen.doIt":               return appStrings().help_ScreenDoIt
    case "capture.screen.fullScreen":         return appStrings().help_ScreenFullScreen
    case "capture.screen.activeWnd":          return appStrings().help_ScreenActiveWnd
    case "capture.screen.hideEditor":         return appStrings().help_ScreenHideEditor
    case "capture.screen.captureCursor":      return appStrings().help_ScreenCaptureCursor
    case "capture.screen.toInPlace":          return appStrings().help_ScreenToInPlace
    case "capture.screen.toEditor":           return appStrings().help_ScreenToEditor
    case "capture.screen.toClipboard":        return appStrings().help_ScreenToClipboard
    case "capture.menu.capture":              return appStrings().help_MenuCapture
    case "capture.delay.delay0":              return appStrings().help_DelayDelay0
    case "capture.delay.delay3":              return appStrings().help_DelayDelay3
    case "capture.delay.delay5":              return appStrings().help_DelayDelay5
    case "capture.delay.delay10":             return appStrings().help_DelayDelay10
    case "capture.file.openImage":            return appStrings().help_FileOpenImage
    case "capture.file.newImage":             return appStrings().help_FileNewImage
    case "capture.file.newFromClipboard":     return appStrings().help_FileNewFromClipboard
    case "capture.file.saveAsImage":          return appStrings().help_FileSaveAsImage
    case "capture.file.saveAsLinkedImage":    return appStrings().help_FileSaveAsLinkedImage
    case "capture.file.print":                return appStrings().help_FilePrint
    case "capture.file.renameCapture":        return appStrings().help_FileRenameCapture
    case "capture.file.dupCapture":           return appStrings().help_FileDupCapture
    case "capture.file.captureFileLocation":  return appStrings().help_FileCaptureFileLocation
    case "capture.file.fileDetails":          return appStrings().help_FileFileDetails
    case "capture.file.deleteCapture":        return appStrings().help_FileDeleteCapture
    case "capture.file.updateLinkedImage":    return appStrings().help_FileUpdateLinkedImage
    case "capture.file.linkedFileLocation":   return appStrings().help_FileLinkedFileLocation
    case "capture.file.unlinkImage":          return appStrings().help_FileUnlinkImage
    case "capture.window.showLibrary":        return appStrings().help_WindowShowLibrary
    case "capture.clipboard.copyAsImage":     return appStrings().help_ClipboardCopyAsImage
    case "capture.clipboard.duplicate":       return appStrings().help_ClipboardDuplicate
    case "capture.clipboard.copy":            return appStrings().help_ClipboardCopy
    case "capture.clipboard.cut":             return appStrings().help_ClipboardCut
    case "capture.clipboard.paste":           return appStrings().help_ClipboardPaste
    case "capture.edit.editText":             return appStrings().help_EditEditText
    case "capture.edit.bold":                 return appStrings().help_EditBold
    case "capture.edit.italic":               return appStrings().help_EditItalic
    case "capture.edit.resetRotation":        return appStrings().help_EditResetRotation
    case "capture.history.doUndo":            return appStrings().help_HistoryDoUndo
    case "capture.history.doRedo":            return appStrings().help_HistoryDoRedo
    case "capture.selection.deleteSelection": return appStrings().help_SelectionDeleteSelection
    case "capture.selection.selectAll":       return appStrings().help_SelectionSelectAll
    case "capture.selection.selectSameAll":   return appStrings().help_SelectionSelectSameAll
    case "capture.selection.deSelectAll":     return appStrings().help_SelectionDeSelectAll
    case "capture.selection.invertSelection": return appStrings().help_SelectionInvertSelection
    case "capture.selection.freeze":          return appStrings().help_SelectionFreeze
    case "capture.selection.snap":            return appStrings().help_SelectionSnap
    case "capture.selection.move.left1":      return appStrings().help_SelectionMoveLeft1
    case "capture.selection.move.right1":     return appStrings().help_SelectionMoveRight1
    case "capture.selection.move.top1":       return appStrings().help_SelectionMoveTop1
    case "capture.selection.move.bottom1":    return appStrings().help_SelectionMoveBottom1
    case "capture.selection.move.left":       return appStrings().help_SelectionMoveLeft
    case "capture.selection.move.right":      return appStrings().help_SelectionMoveRight
    case "capture.selection.move.top":        return appStrings().help_SelectionMoveTop
    case "capture.selection.move.bottom":     return appStrings().help_SelectionMoveBottom
    case "capture.group.group":               return appStrings().help_GroupGroup
    case "capture.group.ungroup":             return appStrings().help_GroupUngroup
    case "capture.align.alignLeft":           return appStrings().help_AlignAlignLeft
    case "capture.align.alignCenter":         return appStrings().help_AlignAlignCenter
    case "capture.align.alignRight":          return appStrings().help_AlignAlignRight
    case "capture.align.alignTop":            return appStrings().help_AlignAlignTop
    case "capture.align.alignMiddle":         return appStrings().help_AlignAlignMiddle
    case "capture.align.alignBottom":         return appStrings().help_AlignAlignBottom
    case "capture.align.sendToFront":         return appStrings().help_AlignSendToFront
    case "capture.align.sendToBack":          return appStrings().help_AlignSendToBack
    case "capture.align.moveForward":         return appStrings().help_AlignMoveForward
    case "capture.align.moveBackward":        return appStrings().help_AlignMoveBackward
    case "capture.image.restoreOrg":          return appStrings().help_ImageRestoreOrg
    case "capture.image.resizeImage":         return appStrings().help_ImageResizeImage
    case "capture.image.expandImage":         return appStrings().help_ImageExpandImage
    case "capture.image.expandCapture":       return appStrings().help_ImageExpandCapture
    case "capture.image.trimCapture":         return appStrings().help_ImageTrimCapture
    case "capture.flatten.flatten":           return appStrings().help_FlattenFlatten
    case "capture.flatten.flattenAll":        return appStrings().help_FlattenFlattenAll
    case "capture.image.flipImage":           return appStrings().help_ImageFlipImage
    case "capture.image.mirrorImage":         return appStrings().help_ImageMirrorImage
    case "capture.image.rotateImageRight":    return appStrings().help_ImageRotateImageRight
    case "capture.image.rotateImageLeft":     return appStrings().help_ImageRotateImageLeft
    case "capture.tool.pixSel":               return appStrings().help_ToolPixSel
    case "capture.quickStyle.apply":          return appStrings().help_QuickStyleApply
    case "capture.quickStyle.rename":         return appStrings().help_QuickStyleRename
    case "capture.quickStyle.replace":        return appStrings().help_QuickStyleReplace
    case "capture.quickStyle.remove":         return appStrings().help_QuickStyleRemove
    case "capture.quickStyle.reset":          return appStrings().help_QuickStyleReset
    case "capture.quickStyle.keep":           return appStrings().help_QuickStyleKeep
    case "capture.properties.color":          return appStrings().help_PropertiesColor
    case "capture.properties.textAlignment":  return appStrings().help_PropertiesTextAlignment
    case "capture.properties.choice":         return appStrings().help_PropertiesChoice
    case "capture.properties.imageKind":      return appStrings().help_PropertiesImageKind
    case "capture.properties.stepNumber":     return appStrings().help_PropertiesStepNumber
    case "capture.tool.selection":            return appStrings().help_ToolSelection
    case "capture.tool.arrow":                return appStrings().help_ToolArrow
    case "capture.tool.line":                 return appStrings().help_ToolLine
    case "capture.tool.draw":                 return appStrings().help_ToolDraw
    case "capture.tool.highlight":            return appStrings().help_ToolHighlight
    case "capture.tool.shape":                return appStrings().help_ToolShape
    case "capture.tool.poly":                 return appStrings().help_ToolPoly
    case "capture.tool.text":                 return appStrings().help_ToolText
    case "capture.tool.callout":              return appStrings().help_ToolCallout
    case "capture.tool.step":                 return appStrings().help_ToolStep
    case "capture.tool.img":                  return appStrings().help_ToolImg
    case "capture.tool.favorites":            return appStrings().help_ToolFavorites
    case "capture.inPlace.tool":              return appStrings().help_InPlaceTool
    case "capture.inPlace.color":             return appStrings().help_InPlaceColor
    case "capture.inPlace.kind":              return appStrings().help_InPlaceKind
    case "capture.inPlace.pin":               return appStrings().help_InPlacePin
    case "capture.inPlace.editor":            return appStrings().help_InPlaceEditor
    case "capture.inPlace.save":              return appStrings().help_InPlaceSave
    case "capture.inPlace.copy":              return appStrings().help_InPlaceCopy
    case ActionInPlace.CopyAndQuit:           return appStrings().help_InPlaceCopyAndQuit
    case "capture.inPlace.record":            return appStrings().help_InPlaceRecord
    case "capture.inPlace.followTarget":      return appStrings().help_InPlaceFollowTarget
    case "capture.inPlace.cancel":            return appStrings().help_InPlaceCancel
    case "capture.inPlace.lens":              return appStrings().help_InPlaceLens
    case "capture.view.inspector":            return appStrings().help_ViewInspector
    case "capture.view.recent":               return appStrings().help_ViewRecent
    case "capture.view.clip":                 return appStrings().help_ViewClip
    case "capture.zoom.zoomIn":               return appStrings().help_ZoomZoomIn
    case "capture.zoom.zoomOut":              return appStrings().help_ZoomZoomOut
    case "capture.zoom.zoom1":                return appStrings().help_ZoomZoom1
    case "capture.zoom.zoomFit":              return appStrings().help_ZoomZoomFit
    case "capture.menu.size":                 return appStrings().help_MenuSize
    case "capture.menu.zoom":                 return appStrings().help_MenuZoom
    case "capture.options.options":           return appStrings().help_OptionsOptions
    case "capture.options.shortcuts":         return appStrings().help_OptionsShortcuts
    case "capture.window.minimize":           return appStrings().help_WindowMinimize
    case "capture.window.showHub":            return appStrings().help_WindowShowHub
    case "capture.about":                     return appStrings().help_About
    case "capture.window.exit":               return appStrings().help_WindowExit
    }

    if endsWithNumber(id, "capture.screen.screen")
    {
        return appStrings().help_ScreenN
    }

    if endsWithNumber(id, "capture.screen.recordScreen")
    {
        return appStrings().help_RecordScreenN
    }

    return ""
}

// Reports whether `id` is `prefix` followed by digits only, the name of a command per screen.
private func endsWithNumber(id, prefix: string)->bool
{
    if id.count <= prefix.count or not Utf8.startsWith(id, prefix)
    {
        return false
    }

    for i in prefix.count until id.count where not Latin1.isDigit(id[i])
    {
        return false
    }

    return true
}
