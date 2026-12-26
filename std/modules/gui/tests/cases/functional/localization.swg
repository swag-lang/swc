using Swag, Core, Pixel

// A private table with its own language file, as an application would register one.
struct TestStrings
{
    hello:  string = "Hello"
    stay:   string = "Stay"
    quoted: string = "Plain"
}

var g_TestStrings: TextTable!{TestStrings}

// Gives the text of a menu and of a label in the active language.
func localizedCancelMenuLabel()->string => strings().dlg_Cancel

// A second table, registered only once a language is already active, the way a plugin library
// loaded on demand registers its own.
struct LateStrings
{
    hello: string = "Hello"
}

var g_LateStrings:   TextTable!{LateStrings}
var g_BrokenStrings: TextTable!{LateStrings}

const LateFrench = "hello Bonjour\n"
const TestFrench = "# comment\nhello Bonjour\nquoted \"  Salut\"\n"

// An application-wide notification visits each window exactly once. It is a broadcast over the
// tree, not a routed child event that parents should receive again for every descendant.
#test
{
    var rootNotifications, childNotifications: u32
    var host: Testing.HeadlessHost
    host.setup(320, 180)

    let child = Wnd.create!{Wnd}(ref host.root)
    host.root.hookOnEvent = func|count = ref rootNotifications|(_, evt)
    {
        if evt is NotifyEvent as notify where notify.kind == .LanguageChanged
        {
            deref count += 1
        }

        return false
    }

    child.hookOnEvent = func|count = ref childNotifications|(_, evt)
    {
        if evt is NotifyEvent as notify where notify.kind == .LanguageChanged
        {
            deref count += 1
        }

        return false
    }

    host.notify(.LanguageChanged)
    Swag.require(rootNotifications == 1)
    Swag.require(childNotifications == 1)
}

// The reference wording is the declared one, and 'en' is always active at start.
#test
{
    Swag.require(strings().dlg_Ok == "OK")
    Swag.require(strings().dlg_Cancel == "Cancel")
    Swag.require(activeLanguage() == "en")
}

// A label bound to a catalog field follows application language changes until literal text replaces it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 120)
    defer discard catch host.app.setLanguage(ReferenceLanguage)

    expect host.app.setLanguage(ReferenceLanguage)
    let label = Label.create(ref host.root, null, {10, 10, 180, 28})
    label.setLocalizedText(ref localizedCancelMenuLabel)
    Swag.require(label.text() == "Cancel")

    let popup = MenuCtrl.createPopup(ref host.root)
    let bar   = MenuCtrl.createBar(ref host.root, {0, 48, 300, 0})
    bar.addPopup(ref localizedCancelMenuLabel, popup)
    bar.computeLayoutBar()
    Swag.require(bar.items[0]!.name.text == "Cancel")

    expect host.app.setLanguage("fr")
    Swag.require(label.text() == "Annuler")
    Swag.require(bar.dirtyLayout)
    bar.computeLayoutBar()
    Swag.require(bar.items[0]!.name.text == "Annuler")

    label.setText("Literal")
    expect host.app.setLanguage(ReferenceLanguage)
    Swag.require(label.text() == "Literal")
}

// A language switch retargets every registered table, keeps omitted keys, decodes
// quoted values, and 'en' restores the reference strings.
#test
{
    var res: Resources.Bundle
    registerDefaultStrings(ref res)
    registerStrings!{TestStrings}(ref g_TestStrings, "testtable")
    res.addEmbedded("lang/fr/testtable.tweak", cast([..] const u8, TestFrench))

    // Whatever this test asserts, the next test starts from the reference language.
    defer discard catch applyLanguage(ref res, "en")

    expect applyLanguage(ref res, "fr")
    Swag.require(activeLanguage() == "fr")
    Swag.require(g_TestStrings.values().hello == "Bonjour")
    Swag.require(g_TestStrings.values().stay == "Stay")
    Swag.require(g_TestStrings.values().quoted == "  Salut")

    // The GUI table follows the same switch through its embedded translation.
    Swag.require(strings().dlg_Cancel == "Annuler")
    Swag.require(strings().dlg_ConfirmTitle == "Veuillez confirmer")

    expect applyLanguage(ref res, "en")
    Swag.require(activeLanguage() == "en")
    Swag.require(g_TestStrings.values().hello == "Hello")
    Swag.require(strings().dlg_Cancel == "Cancel")
}

// A table registered after the switch takes the active language on the spot. This is the whole
// reason a viewer plugin loaded on demand opens in the language of the window around it instead
// of in English until the next switch.
#test
{
    var res: Resources.Bundle
    registerDefaultStrings(ref res)
    res.addEmbedded("lang/fr/latetable.tweak", cast([..] const u8, LateFrench))
    defer discard catch applyLanguage(ref res, "en")

    expect applyLanguage(ref res, "fr")
    Swag.require(g_LateStrings.values().hello == "Hello")

    registerStrings!{LateStrings}(ref g_LateStrings, "latetable")
    Swag.require(g_LateStrings.values().hello == "Bonjour")

    // And it follows every later switch like any other table.
    expect applyLanguage(ref res, "en")
    Swag.require(g_LateStrings.values().hello == "Hello")
}

// A table that arrives with a file that has a mistake keeps all its reference strings.
#test
{
    var res: Resources.Bundle
    registerDefaultStrings(ref res)
    res.addEmbedded("lang/fr/brokentable.tweak", cast([..] const u8, TestFrench))
    defer discard catch applyLanguage(ref res, ReferenceLanguage)

    // `LateStrings` has no field for the last line of this file.
    expect applyLanguage(ref res, "fr")
    registerStrings!{LateStrings}(ref g_BrokenStrings, "brokentable")
    Swag.require(g_BrokenStrings.values().hello == "Hello")

    // The next change of language reads the file again, fails, and changes no table.
    let before = strings()
    requireError(try applyLanguage(ref res, "fr"), Core.Errors.SyntaxError)
    Swag.require(strings() == before)
    Swag.require(g_BrokenStrings.values().hello == "Hello")
}

// Strings read before a change of language stay as they were, and a text in an open window follows the change.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 120)
    defer discard catch host.app.setLanguage(ReferenceLanguage)

    expect host.app.setLanguage(ReferenceLanguage)
    let box   = Wnd.create!{Wnd}(ref host.root, null, {0, 0, 300, 100})
    let first = Label.create(ref host.root, null, {10, 10, 180, 28})
    let inner = Label.create(box, null, {10, 50, 180, 28})
    first.setLocalizedText(func()->string => strings().dlg_Cancel)
    inner.setLocalizedText(func()->string => strings().dlg_ConfirmTitle)

    let english     = strings()
    let englishText = english.dlg_Cancel
    expect host.app.setLanguage("fr")
    let french = strings()
    Swag.require(first.text() == "Annuler" and inner.text() == "Veuillez confirmer")
    Swag.require(english.dlg_Cancel == "Cancel" and englishText == "Cancel")

    expect host.app.setLanguage(ReferenceLanguage)
    Swag.require(first.text() == "Cancel" and inner.text() == english.dlg_ConfirmTitle)
    Swag.require(french.dlg_Cancel == "Annuler" and strings() == english)
}

// An unregistered tag fails without touching the tables.
#test
{
    var res: Resources.Bundle
    registerDefaultStrings(ref res)

    requireError(try applyLanguage(ref res, "xx"), Core.Errors.BadParameterError)
    Swag.require(activeLanguage() == "en")
    Swag.require(strings().dlg_Ok == "OK")
}

// A registered tag with no language file for any table fails the same way.
#test
{
    var res: Resources.Bundle
    registerDefaultStrings(ref res)
    registerLanguage("xx", "Xhosa")

    requireError(try applyLanguage(ref res, "xx"), Core.Errors.FileNotFoundError)
    Swag.require(activeLanguage() == "en")
    Swag.require(strings().dlg_Ok == "OK")
}

// The reference language always comes first, and the module registers what it ships.
#test
{
    var res: Resources.Bundle
    registerDefaultStrings(ref res)

    let all = languages()
    Swag.require(all.count >= 2)
    Swag.require(all[0].tag == ReferenceLanguage)
    Swag.require(all[0].builtin)
    Swag.require(all[0].nativeName == "English")

    let french = findLanguage("fr")
    Swag.require(french != null)
    Swag.require(french.nativeName == "Français")
    Swag.require(not french.builtin)
    Swag.require(findLanguage("zz") == null)

    // The account language decides, and an unshipped one falls back to the reference.
    Swag.require(findLanguage(systemLanguage()) != null)
}

// Validation rejects an unknown key and a malformed line, with the faulty line number.
#test
{
    expect validateStrings!{TestStrings}("hello Bonjour\n")

    var errOutcome: Swag.Error
    discard catch validateStrings!{TestStrings}("helo Bonjour\n") into errOutcome
    let err = errOutcome.value()
    Swag.require(err != null)
    Swag.require(err is Core.Errors.SyntaxError)
    Swag.require(assume cast (*const Core.Errors.SyntaxError, err).line == 1)

    var err2Outcome: Swag.Error
    discard catch validateStrings!{TestStrings}("hello ok\n1bad value\n") into err2Outcome
    let err2 = err2Outcome.value()
    Swag.require(err2 != null)
    Swag.require(assume cast (*const Core.Errors.SyntaxError, err2).line == 2)
}

// Repeating a key cannot stand in for one omitted by a complete translation.
#test
{
    expect validateStrings!{TestStrings}("hello Bonjour\nstay Stay\nquoted \"\"\n", requireComplete: true)

    var outcome: Swag.Error
    discard catch validateStrings!{TestStrings}("hello Bonjour\nquoted Salut\nhello Bienvenue\n", requireComplete: true) into outcome
    let error = outcome.value()
    Swag.require(error is Core.Errors.SyntaxError)
    Swag.require(Utf8.contains(Core.Errors.message(error), "stay"))
}

// A theme sheet drives colors, metrics, and atlas rects, with '$' references.
#test
{
    var theme: Theme
    let sheet = "/ThemeColors\nbtnPush_Bk 0xFF102030\n/ThemeMetrics\nbtnPush_Height 44\n/ThemeImageRects\nbtnPush_Normal {{1 29 27 27} 5}\nbtnPush_Hot $btnPush_Normal\n"
    expect theme.applySheet(sheet)

    Swag.require(theme.colors.btnPush_Bk.argb == 0xFF102030)
    Swag.require(theme.metrics.btnPush_Height == 44)
    Swag.require(theme.rects.btnPush_Normal.rect.y == 29)
    Swag.require(theme.rects.btnPush_Normal.corner == 5)
    Swag.require(theme.rects.btnPush_Hot.rect.x == 1)
    Swag.require(theme.rects.btnPush_Hot.corner == 5)

    // An unknown key is a sheet error carrying its line.
    requireError(try theme.applySheet("/ThemeColors\nnotAColor 0xFF000000\n"), Core.Errors.SyntaxError)
}

// A sheet resource resolves through a bundle, embedded content included.
#test
{
    const CustomSheet = "/ThemeMetrics\nbtnPush_Width 123\n"

    var res: Resources.Bundle
    res.addEmbedded("themes/custom.tweak", cast([..] const u8, CustomSheet))

    var theme: Theme
    expect theme.loadSheet(ref res, "themes/custom.tweak")
    Swag.require(theme.metrics.btnPush_Width == 123)

    requireError(try theme.loadSheet(ref res, "themes/missing.tweak"), Core.Errors.FileNotFoundError)
}
