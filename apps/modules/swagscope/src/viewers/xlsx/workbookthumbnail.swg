#global internal
#global namespace Viewers.Xlsx

using Core, Pixel, Gui

private func thumbnailPackageLimit()->u64 => Hardware.memoryShare(16 * 1024 * 1024_u64)

// Paints the opening sheet with the actual grid, including its visible drawings and charts.
func renderWorkbookThumbnail(fileName: string, side: u32, colors: maybe *const ThemeColors, load: func(string)->Workbook fail)->Image fail
{
    if not side or Swag.isCancelled() or (try File.info(fileName)).size > thumbnailPackageLimit()
    {
        return {}
    }

    var loaded = catch load(fileName) { return {} }
    let book   = Memory.new!{Workbook}()
    defer Memory.delete(book)
    deref book = #move loaded
    return try paintWorkbookThumbnail(book, side, colors)
}

func paintWorkbookThumbnail(book: *Workbook, side: u32, colors: maybe *const ThemeColors)->Image fail
{
    var index = book.activeSheet
    if index >= book.sheets.count or book.sheets[index].hidden or not book.sheetReady(index)
    {
        index = Swag.U64.Max
        for ref sheet, candidate in book.sheets where not sheet.hidden and book.sheetReady(candidate)
        {
            index = candidate
            break
        }
    }

    if index == Swag.U64.Max
    {
        return {}
    }

    var paper: ThemeColors
    paper.setLight()
    let sheet = ref book.sheets[index]
    return try renderViewerThumbnail(side, colors orelse ref paper, func|book, sheet, index|(root)
    {
        let inset        = root.themeMetrics().floating_Inset
        with let content = Wnd.create!{Wnd}(root)
        {
            .dockStyle = .Center
            .margin    = {inset, inset, inset, inset}
        }

        let grid = Grid.create(content, sheet, ref book.styles, ref book.formats, false, thumbnail: true)
        grid.validationSheets = book.sheets.toSlice()
        grid.richText         = book.sheetRichText(index)
        root.applyLayout()
        grid.restoreSavedView(sheet.savedView)
    })
}
