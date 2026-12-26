#global internal
#global namespace Viewers.Odg

using Core, Gui

struct Texts
{
    ui_Name:       string = "OpenDocument Drawing"
    err_Invalid:   string = "This OpenDocument drawing has a damaged structure."
    err_TooLarge:  string = "This drawing is too large to open safely."
    err_Encrypted: string = "This drawing is password-protected."
}

private const FrenchStringsName = "lang/fr/scope.odg.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.odg.tweak")
private var g_Texts: Gui.TextTable!{Texts}

func texts()->*const Texts => g_Texts.values()

func registerTexts(app: *Application)
    where ends app
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.odg")
}

#run { expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true) }
