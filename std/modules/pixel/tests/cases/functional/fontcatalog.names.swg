#global #[Swag.StrictSafety]
#global private

using Core

#test
{
    let regular = makeNamedFontFile("Catalog Sans", "Regular", "Catalog Sans", "Regular", 400)
    defer discard catch File.delete(regular)
    let light = makeNamedFontFile("Catalog Sans Light", "Regular", "Catalog Sans", "Light", 300)
    defer discard catch File.delete(light)
    let semibold = makeNamedFontFile("Catalog Sans SemiBold", "Regular", "Catalog Sans", "SemiBold", 600)
    defer discard catch File.delete(semibold)
    let unrelated = makeNamedFontFile("Catalog Sans", "Bold", "Another Family", "Bold", 700)
    defer discard catch File.delete(unrelated)
    var catalog: FontCatalog
    for path in [semibold, unrelated, light, regular]
    {
        discard expect catalog.addFile(path.toString())
    }

    let names = catalog.familyNames()
    Swag.require(names.count == 2 and names[0] == "Another Family" and names[1] == "Catalog Sans")
    Swag.require((unwrap catalog.findFace("catalog sans")).path == regular)
    Swag.require((unwrap catalog.findFace("Catalog Sans", .Light)).path == light)
    Swag.require((unwrap catalog.findFace("Catalog Sans", .SemiBold)).path == semibold)
    Swag.require((unwrap catalog.findFace("Catalog Sans", .Bold)).path == semibold)
    let legacy = unwrap catalog.findFace("Catalog Sans Light")
    Swag.require(legacy.path == light and legacy.metadata.typographicStyleName == "Light")
    Swag.require((unwrap catalog.findFace("Catalog Sans SemiBold")).path == semibold)
    Swag.require((unwrap catalog.findFace("Another Family", .Bold)).path == unrelated)
}

// A family answers to the name another language of Windows shows, after its ordinary names.
#test
{
    let gothic = makeNamedFontFile("Catalog Gothic", "Regular", "Catalog Gothic", "Regular", 400, "カタログ ゴシック")
    defer discard catch File.delete(gothic)
    let homonym = makeNamedFontFile("カタログ ゴシック", "Regular", "Catalog Other", "Regular", 400)
    defer discard catch File.delete(homonym)
    var catalog: FontCatalog
    discard expect catalog.addFile(gothic)
    let localized = catalog.toSlice()[0].metadata.localizedFamilyNames
    Swag.require(localized.count == 1 and localized[0] == "カタログ ゴシック")
    Swag.require((unwrap catalog.findFace("カタログ ゴシック")).path == gothic)
    Swag.require(catalog.familyNames().count == 1)
    discard expect catalog.addFile(homonym)
    Swag.require((unwrap catalog.findFace("カタログ ゴシック")).path == homonym)
}
