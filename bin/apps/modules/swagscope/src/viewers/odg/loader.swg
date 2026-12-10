#global internal
#global namespace Viewers.Odg

using Core

func load(fileName: string)->Pptx.Presentation fail
{
    if String.toLower(Path.extension(fileName)) == ".fodg"
    {
        return try Odp.loadFlatGraphics(fileName, texts().err_Invalid, texts().err_TooLarge)
    }

    return try Odp.loadGraphics(fileName, texts().err_Invalid, texts().err_TooLarge, texts().err_Encrypted)
}
