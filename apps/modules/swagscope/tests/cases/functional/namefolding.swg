#global private

using Core, Swag, Gui

// The shared filters and the file query fold letters outside Latin-1.
#test
{
    func check(name, query: string)
    {
        var filter = assume Viewer.createNameFilter(query, {})
        Swag.require(filter.isMatch(name), query)
        var matcher = assume Viewer.createNameMatcher(query, {})
        Swag.require(matcher.isMatch(name), query)
        var exact = assume Viewer.createNameMatcher(query, {matchCase: true})
        Swag.require(not exact.isMatch(name), query)
    }

    func checkPath(path, query: string)
    {
        var search = FileSearchQuery.create(query)
        Swag.require(search.matches(path, false), query)
    }

    check("Červen.txt", "červen")
    check("МОСКВА.txt", "москва")
    check("ΣΟΦΙΑ.txt", "σοφια")
    checkPath("/tmp/Červen.txt", "červen")
    checkPath("/tmp/МОСКВА.txt", "москва")
    checkPath("/home/ФОТО/ČERVEN.txt", "фото/červen")
}
