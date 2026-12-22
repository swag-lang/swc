#global private

using Swag

// Words combine in any order; alternatives bind tighter than the space between groups.
#test
{
    let words = expect Text.NameFilter.create("bistro .glb")
    Swag.require(words.isMatch("Bistro_Exterior.glb"))
    Swag.require(words.isMatch("scene.glb.bistro"))
    Swag.require(not words.isMatch("Bistro_Exterior.png"))
    Swag.require(not words.isMatch("chair.glb"))

    for query in ["bistro .glb|.gltf", "bistro .glb | .gltf", ".glb|.gltf bistro", "|bistro .glb||.gltf|"]
    {
        let either = expect Text.NameFilter.create(query)
        Swag.require(either.isMatch("bistro.glb") and either.isMatch("bistro.gltf"))
        Swag.require(not either.isMatch("bistro.png") and not either.isMatch("chair.gltf"))
    }
}

#test
{
    let excluded = expect Text.NameFilter.create("bistro !night")
    Swag.require(excluded.isMatch("bistro_day") and not excluded.isMatch("bistro_NIGHT"))
    let onlyExcluded = expect Text.NameFilter.create("!night")
    Swag.require(onlyExcluded.isMatch("day") and not onlyExcluded.isMatch("night"))
    let mark = expect Text.NameFilter.create("! hello!")
    Swag.require(mark.isMatch("hello!") and not mark.isMatch("hello"))

    let phrase = expect Text.NameFilter.create("\"red chair\" !\"old one\"")
    Swag.require(phrase.isMatch("A red chair") and not phrase.isMatch("red big chair"))
    Swag.require(not phrase.isMatch("red chair, old one"))
    let unfinished = expect Text.NameFilter.create("\"red ch")
    Swag.require(unfinished.isMatch("red chair") and not unfinished.isMatch("chair red"))
    let literal = expect Text.NameFilter.create("\"!a|b*\"", wildcards: true)
    Swag.require(literal.isMatch("x!a|b*y") and not literal.isMatch("b"))
}

// Wildcards describe the whole name, and stay ordinary characters unless enabled.
#test
{
    let extension = expect Text.NameFilter.create("*.glb bistro", wildcards: true)
    Swag.require(extension.isMatch("Bistro.GLB") and not extension.isMatch("bistro.glb.bak"))
    let single = expect Text.NameFilter.create("caf?.*", wildcards: true)
    Swag.require(single.isMatch("Café.png") and not single.isMatch("cafés.png") and not single.isMatch("caf.png"))
    let several = expect Text.NameFilter.create("a*b*c", wildcards: true)
    Swag.require(several.isMatch("aXbbXbYc") and not several.isMatch("acb"))
    let exact = expect Text.NameFilter.create("A*", {matchCase: true}, wildcards: true)
    Swag.require(exact.isMatch("Abc") and not exact.isMatch("abc"))
    let plain = expect Text.NameFilter.create("why?")
    Swag.require(plain.isMatch("Tell me why?") and not plain.isMatch("whys"))
}

#test
{
    for query in ["", "  ", "|", "\"\""]
    {
        let empty = expect Text.NameFilter.create(query)
        Swag.require(empty.isEmpty() and empty.isMatch("anything"))
    }

    // Several texts can describe one item together.
    let fields = expect Text.NameFilter.create("trip paris !draft")
    Swag.require(fields.isMatch(["Paris.png", "Summer trip"]))
    Swag.require(not fields.isMatch(["Paris.png", "Summer trip", "draft"]))

    let expression = expect Text.NameFilter.create("a b|c", {regularExpression: true})
    Swag.require(expression.isMatch("a b") and expression.isMatch("c") and not expression.isMatch("b a"))
}

#test
{
    let filter = expect Text.NameFilter.create("ist bis !zzz .glb")
    let spans  = filter.findAll("bistro.glb")
    Swag.require(spans.count == 2)
    Swag.require(spans[0].start == 0 and spans[0].length == 4)
    Swag.require(spans[1].start == 6 and spans[1].length == 4)
}
