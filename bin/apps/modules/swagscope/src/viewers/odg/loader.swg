#global internal
#global namespace Viewers.Odg

using Core

private func loadDrawing(fileName: string, firstPage: bool)->Pptx.Presentation fail
{
    if Latin1.compare(Path.extension(fileName) orelse "", ".fodg", ignoreCase: true) == 0
    {
        return try Odp.loadFlatGraphics(fileName, texts().err_Invalid, texts().err_TooLarge, firstPage: firstPage)
    }

    return try Odp.loadGraphics(fileName, texts().err_Invalid, texts().err_TooLarge, texts().err_Encrypted, firstPage: firstPage)
}

func load(fileName: string)->Pptx.Presentation fail => try loadDrawing(fileName, firstPage: false)

// Reads a bounded first page through the same parser as the complete drawing.
func loadPreviewDrawing(fileName: string)->Pptx.Presentation fail => try loadDrawing(fileName, firstPage: true)
