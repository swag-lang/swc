#global public
#global namespace Doc

using Core

// Address of the sources of the runtime.
private const RuntimeAddress = "https://github.com/swag-lang/swc/blob/master/runtime"

// Returns the page of the API of a module: its presentation, its guides, summaries, and one section by declaration.
//
// `input` is the one that `model` was made from.
func makeApiPage(model: *const Model, input: *const Input, options: *const Options)->Page
{
    let settings = ref options.settings
    let title    = options.title()
    var content: PageContent
    content.title = title

    var writer = ApiWriter{
        model: model,
        input: input,
        toc: ref content.toc,
        html: ref content.article,
        prose: Markdown{html: ref content.article, settings: settings, links: {}},
        hasIndex: settings.hasSymbolIndex}
    writer.readScopes()
    writer.readLinks(settings.outputName.count ? unwrap settings.outputName : "")
    writer.prose.links = {ref writer.local, ref writer.external, ref writer.pages, input.space.count ? input.space : title.toString(), []}
    writer.readGuides()
    writer.writePage(title, options.contentsTitle())
    writer.writeIndex(ref content.index)
    return {options.fileName(), makeHtml(settings, ref content, options.generator())}
}

// Names a table of an API page.
private enum Group: u8
{
    Types
    Enumerations
    Constants
    Functions
    Other
}

private const GroupNames:   [?] string = ["Types", "Enumerations", "Constants", "Functions", "Other symbols"]
private const GroupAnchors: [?] string = ["types", "enumerations", "constants", "functions", "other-symbols"]

private struct Namespace
{
    name:     string = ""
    children: Array!{string}     // Namespaces it holds
}

private struct Guide
{
    title:  String
    anchor: String
    lines:  Array!{string}
}

private struct FileComment
{
    path:  string = ""
    lines: Array!{string}
}

private struct Range
{
    start: u32
    stop:  u32
}

private struct ApiWriter
{
    model:      *const Model
    input:      *const Input
    toc:        *String
    html:       *String
    prose:      Markdown      // Writes the comments
    local:      LinkTable     // Declarations of the page
    external:   LinkTable     // Declarations of the imported modules
    pages:      HashTable!{string, String}     // Page of each imported module
    namespaces: Array!{Namespace}
    guides:     Array!{Guide}
    comments:   Array!{FileComment}
    summaries:  String                              // First line of the comment of each item, in HTML
    ranges:     Array!{Range}                       // Summary of each item
    groups:     [Group.count] Array!{u32}           // Items of each table of the whole module
    owned:      HashTable!{string, Array!{u32}}     // Items that each type holds
    direct:     HashTable!{string, Array!{u32}}     // Items that each namespace holds itself
    hasIndex:   bool                                // The table of contents has every declaration
}

private impl ApiWriter
{
    // Finds the namespaces of the items, and those around them.
    mtd readScopes()
    {
        var names: Array!{string}
        for ref item in .model.items
        {
            var name = item.space
            while name.count and not names.contains(name)
            {
                names.add(name)
                let dot = findLast(name, '.')
                name = dot == Swag.U64.Max ? "" : cut(name, 0, dot)
            }
        }

        names.sort(func(left, right)->s32 => compareNames(left, right))
        for name in names
        {
            var added = Namespace{name: name}
            for child in names
            {
                if child.count > name.count and
                   hasAt(child, 0, name) and
                   findLast(child, '.') == name.count
                {
                    added.children.add(child)
                }
            }

            .namespaces.add(#move added)
        }
    }

    // Gives their names to the declarations of the page and to those of the imported modules.
    mtd readLinks(outputName: string)
    {
        for ref item in .model.items where item.kind != .Namespace
        {
            .local.addNames({name: item.name}, item.owner.count ? .Owned : .TopLevel)
        }

        for ref item in .model.items
        {
            for ref member in item.members
            {
                .local.addNames({name: member.name}, .Member)
            }
        }

        for ref space in .namespaces
        {
            .local.addNames({name: space.name, isNamespace: true}, .TopLevel)
        }

        let dot    = findLast(outputName, '.')
        let prefix = dot == Swag.U64.Max ? "" : cut(outputName, 0, dot + 1)
        for ref import in .input.imports
        {
            var page: String = import.name == "Swag" ? RuntimePage : prefix
            if import.name != "Swag"
            {
                for c in import.name
                {
                    page.append(toLower(c))
                }

                page.append(".html")
            }

            .pages.add(import.name, page)
        }

        let table  = ref .model.table
        let shared = table.findPublic()
        for i in 1 until cast(u32, table.decls.count)
        {
            let decl   = ref table.decls[i]
            let module = table.files.isEmpty() ? 0_u32 : table.files[decl.file].module
            if (module == 0 and not .input.isRuntime) or
               isGenerated(table, i) or
               not isShown(table, i) or
               decl.kind == .EnumValue or
               table.isPrivate(i) or
               (module and module != table.runtime and not shared[i])
            {
                continue
            }

            let owner = table.decls[decl.parent].kind == .Namespace ? LinkRank.TopLevel : LinkRank.Owned
            let page  = module ? .pages.tryFind(.input.imports[module - 1].name) : null
            if decl.parent
            {
                .external.addNames({page: page ? page.value.toString() : RuntimePage, name: table.nameOf(i), isNamespace: decl.kind == .Namespace}, owner)
            }
        }
    }

    mtd readGuides()
    {
        var anchors: HashSet!{String}
        for source in .input.guides
        {
            var guide: Guide
            appendLines(ref guide.lines, source.text())
            for line, i in guide.lines where trim(line).count
            {
                if hasAt(trim(line), 0, "# ")
                {
                    guide.title = trim(cut(trim(line), 2))
                    guide.lines.removeAtOrdered(i)
                }

                break
            }

            if guide.title.count == 0
            {
                guide.title = titleOf(fileStem(source.path))
            }

            guide.anchor = "guide_"
            appendAnchor(ref guide.anchor, guide.title)
            let base   = String.from(guide.anchor)
            var suffix = 2_u32
            while anchors.contains(guide.anchor)
            {
                guide.anchor = Format.toString("%_%", base.toString(), suffix)
                suffix       += 1
            }

            anchors.add(guide.anchor)
            .guides.add(#move guide)
        }

        for ref source in .input.sources
        {
            var comment = FileComment{path: source.text.path}
            appendFileComment(ref comment.lines, source.text.text())
            if comment.lines.count
            {
                .comments.add(#move comment)
            }
        }

        .comments.sort(func(left, right)->s32 => compareBytes(left.path, right.path))
    }

    // Sorts the items by table, and writes the summary of each one.
    mtd readGroups()
    {
        .prose.html = ref .summaries
        for ref item, i in .model.items
        {
            let index = cast(u32, i)
            let group = cast(u64, groupOf(item.kind))
            let start = cast(u32, .summaries.length)
            .groups[group].add(index)
            .addTo(ref .owned, item.owner, index)
            if item.owner.count == 0
            {
                .addTo(ref .direct, item.space, index)
            }

            .prose.links.generics = item.declarations[0].generics.toSlice()
            .writeSummary(item.declarations[0].comment.toSlice())
            .ranges.add({start, cast(u32, .summaries.length)})
        }

        .prose.html = .html
        for ref group in .groups
        {
            .sort(group)
        }
    }

    mtd addTo(table: *HashTable!{string, Array!{u32}}, name: string, item: u32)
    {
        if let known = table.tryFind(name)
        {
            known.value.add(item)
            return
        }

        var items: Array!{u32}
        items.add(item)
        table.add(name, #move items)
    }

    mtd const sort(items: *Array!{u32})
    {
        let all = ref .model.items
        items.sort(func|all|(left, right)->s32
        {
            let order = compareNames(ownerQualifiedName(all[left].name), ownerQualifiedName(all[right].name))
            return order ? order : compareNames(all[left].name, all[right].name)
        })
    }

    // Writes the first line of a comment that has a text.
    mtd writeSummary(comment: [..] const string)
    {
        for line, i in comment where trim(line).count
        {
            .prose.write(comment[i to i])
            return
        }
    }

    mtd writePage(title, contentsTitle: string)
    {
        .add("<section class=\"module-overview\"><h1 id=\"overview\">", title, "</h1>\n")
        if .input.header and not .input.isRuntime
        {
            var lines: Array!{string}
            appendHeaderComment(ref lines, .input.header.text())
            if lines.count
            {
                lines.add("")
                .prose.anchorPrefix = "overview"
                .prose.write(lines.toSlice())
            }
        }

        .html.append("</section>\n")
        .prose.anchorPrefix.clear()
        .readGroups()

        .toc.append("<h2>")
        appendEscaped(.toc, contentsTitle)
        .toc.append("</h2>\n")
        .writeContents()
        .writeGuides()
        .writeSummaries()
        .writeReference()
    }

    // Appends `text` between two pieces of HTML.
    mtd add(before, text, after: string)
    {
        .html.append(before)
        appendEscaped(.html, text)
        .html.append(after)
    }

    // Appends the anchor of `name` between two pieces of HTML.
    mtd addAnchor(before, name, after: string)
    {
        .html.append(before)
        appendAnchor(.html, name)
        .html.append(after)
    }

    mtd writeContents()
    {
        .toc.append("<h3>Start here</h3>\n<ul>\n<li><a href=\"#overview\">Overview</a></li>\n")
        for ref guide in .guides
        {
            .toc.append("<li><a href=\"#")
            .toc.append(guide.anchor)
            .toc.append("\">")
            appendEscaped(.toc, guide.title)
            .toc.append("</a></li>\n")
        }

        .toc.append(.comments.count ? "<li><a href=\"#file-documentation\">File documentation</a></li>\n" : "")
        .toc.append("</ul>\n<h3>API reference</h3>\n<ul>\n<li><a href=\"#api-reference\">At a glance</a></li>\n")
        .toc.append("<li><a href=\"#detailed-reference\">Detailed reference</a></li>\n</ul>\n")
        .toc.append(.hasIndex ? "" : "<ul>\n")

        if .openContents("Namespaces", "namespaces", .namespaces.count)
        {
            for ref space in .namespaces
            {
                .writeContent("#namespace_", space.name, space.name)
            }

            .toc.append("</ul>\n</details>\n")
        }

        for ref group, i in .groups where i != cast(u64, Group.Other)
        {
            if .openContents(GroupNames[i], GroupAnchors[i], group.count)
            {
                for item in deref group
                {
                    let name = .model.items[item].name
                    .writeContent("#", name, ownerQualifiedName(name))
                }

                .toc.append("</ul>\n</details>\n")
            }
        }

        .toc.append(.hasIndex ? "" : "</ul>\n")
    }

    mtd writeContent(mark, name, label: string)
    {
        .toc.append("<li><a href=\"")
        .toc.append(mark)
        appendAnchor(.toc, name)
        .toc.append("\">")
        appendEscaped(.toc, label)
        .toc.append("</a></li>\n")
    }

    // Opens a list of the table of contents, and returns whether its entries must follow.
    //
    // A long list starts folded, so that every list stays in sight.
    mtd openContents(title, anchor: string, count: u64)->bool
    {
        const MaxOpen = 24_u64

        if count == 0
        {
            return false
        }

        if not .hasIndex
        {
            .toc.append(Format.toString("<li><a href=\"#summary-%\">%</a></li>\n", anchor, title))
            return false
        }

        .toc.append(count <= MaxOpen ? "<details class=\"toc-group\" open>\n<summary>" : "<details class=\"toc-group\">\n<summary>")
        .toc.append(Format.toString("<span class=\"toc-label\">%</span><span class=\"toc-count\">%</span></summary>\n", title, count))
        .toc.append(Format.toString("<ul class=\"toc-symbols\">\n<li><a href=\"#summary-%\">All %</a></li>\n", anchor, title))
        return true
    }

    mtd writeGuides()
    {
        for ref guide in .guides
        {
            .prose.anchorPrefix = guide.anchor
            .add(Format.toString("<section class=\"api-guide\"><h2 id=\"%\">", guide.anchor.toString()), guide.title, "</h2>\n")
            .prose.write(guide.lines.toSlice(), 1)
            .html.append("</section>\n")
        }

        if .comments.isEmpty()
        {
            return
        }

        .html.append("<section class=\"api-guide api-file-documentation\"><h2 id=\"file-documentation\">File documentation</h2>\n")
        for ref comment in .comments
        {
            let path = .shownPath(comment.path)
            .prose.anchorPrefix = "file_"
            appendAnchor(ref .prose.anchorPrefix, path)
            .add(Format.toString("<h3 id=\"%\"><code>", .prose.anchorPrefix.toString()), path, "</code></h3>\n")
            .prose.write(comment.lines.toSlice(), 2)
        }

        .html.append("</section>\n")
    }

    mtd const shownPath(path: string)->string => .input.isRuntime ? fileName(path) : relativePath(.input.directory, path)

    mtd writeSummaries()
    {
        .html.append("<section class=\"api-overview\">\n<h2 id=\"api-reference\">API reference</h2>\n<p>Use these summaries to find the right entry point. ")
        .html.append("Every linked symbol also has one standalone, fully qualified reference entry below.</p>\n")
        var names: Array!{string}
        for ref space in .namespaces
        {
            names.add(space.name)
        }

        .writeNamespaceTable("summary-namespaces", names.toSlice())
        for ref group, i in .groups where i != cast(u64, Group.Other)
        {
            .writeTable(GroupNames[i], String.join("summary-", GroupAnchors[i]), group, i == 0, false)
        }

        .html.append("</section>\n")
    }

    mtd writeNamespaceTable(anchor: string, names: [..] const string)
    {
        if names.count == 0
        {
            return
        }

        .html.append("<h3 id=\"")
        .html.append(anchor)
        .html.append("\">Namespaces</h3>\n<table class=\"api-summary\">\n<thead><tr><th>Namespace</th></tr></thead>\n<tbody>\n")
        for name in names
        {
            .addAnchor("<tr><td class=\"code-type\"><a href=\"#namespace_", name, "\">")
            .add("", name, "</a></td></tr>\n")
        }

        .html.append("</tbody>\n</table>\n")
    }

    mtd writeTable(title, anchor: string, items: *const Array!{u32}, showsKind, isShort: bool)
    {
        if items.isEmpty()
        {
            return
        }

        .html.append("<h3 id=\"")
        .html.append(anchor)
        .add("\">", title, "</h3>\n<table class=\"api-summary\">\n<thead><tr><th>Name</th>")
        .html.append(showsKind ? "<th>Kind</th>" : "")
        .html.append("<th>Description</th></tr></thead>\n<tbody>\n")
        for index in deref items
        {
            let item = ref .model.items[index]
            .addAnchor("<tr><td class=\"code-type\"><a href=\"#", item.name, "\">")
            .add("", isShort ? lastName(item.name) : ownerQualifiedName(item.name), "</a></td>")
            if showsKind
            {
                .add("<td><span class=\"kind-chip kind-", kindClass(item.kind), "\">")
                .add("", kindName(item.kind), "</span></td>")
            }

            let range = .ranges[index]
            .html.append("<td>")
            .html.append(cut(.summaries, range.start, range.stop))
            .html.append("</td></tr>\n")
        }

        .html.append("</tbody>\n</table>\n")
    }

    // Writes one table by group for the items of a scope.
    mtd writeTables(items: *const Array!{u32}, anchor: string, isOwner: bool, owner: maybe *const Item = null)
    {
        for i in cast(u64, Group.Other)
        {
            var kept: Array!{u32}
            for item in deref items where cast(u64, groupOf(.model.items[item].kind)) == i
            {
                kept.add(item)
            }

            .sort(ref kept)
            let title   = not isOwner ? GroupNames[i] : i == cast(u64, Group.Types) ? "Nested types" : i == cast(u64, Group.Functions) ? "Methods" : GroupNames[i]
            let name    = isOwner and i == cast(u64, Group.Functions) ? "methods" : GroupAnchors[i]
            var section = String.join(anchor, "_", name)
            if owner
            {
                var collides = false
                for ref member in owner.members where lastName(member.name) == name
                {
                    collides = true
                }

                for child in deref items where lastName(.model.items[child].name) == name
                {
                    collides = true
                }

                if collides
                {
                    section += "-group"
                }
            }

            .writeTable(title, section, ref kept, i == 0, isOwner)
        }
    }

    mtd writeReference()
    {
        .html.append("<h2 id=\"detailed-reference\">Detailed reference</h2>\n")
        .html.append(.namespaces.count ? "<h3 id=\"namespaces\">Namespaces</h3>\n" : "")
        for ref space in .namespaces
        {
            .writeNamespace(space)
        }

        for ref group, i in .groups where not group.isEmpty()
        {
            .html.append("<h3 id=\"")
            .html.append(GroupAnchors[i])
            .add("\">", GroupNames[i], "</h3>\n")
            for index in deref group
            {
                let item = ref .model.items[index]
                .writeItem(item)
                .writeMembers(item)
                if let owned = .owned.tryFind(item.name)
                {
                    var anchor: String
                    appendAnchor(ref anchor, item.name)
                    .writeTables(ref owned.value, anchor, true, item)
                }
            }
        }
    }

    mtd writeNamespace(space: *const Namespace)
    {
        var anchor: String = "namespace_"
        appendAnchor(ref anchor, space.name)
        .html.append("<section class=\"api-symbol\">\n<div class=\"api-item api-item-namespace\">")
        .writeTitle("namespace", anchor, space.name)
        .html.append("</div>\n")
        .add("<p>Public API declared directly in <span class=\"code-inline\">", space.name, "</span>.</p>\n")
        .writeNamespaceTable(String.join(anchor, "_namespaces"), space.children.toSlice())
        if let items = .direct.tryFind(space.name)
        {
            .writeTables(ref items.value, anchor, false)
        }

        .html.append("</section>\n")
    }

    mtd writeTitle(kind, anchor, name: string)
    {
        .html.append("<span id=\"")
        .html.append(anchor)
        .add("\" class=\"api-item-title\"><span class=\"api-item-title-kind\">", kind, "</span> <span class=\"api-item-title-strong\">")
        .add("", name, "</span> <a class=\"api-item-permalink\" href=\"#")
        .html.append(anchor)
        .html.append("\" aria-label=\"Permalink\">#</a></span>")
    }

    mtd writeItem(item: *const Item)
    {
        var anchor: String
        appendAnchor(ref anchor, item.name)
        .add("<section class=\"api-symbol\">\n<div class=\"api-item api-item-", kindClass(item.kind), "\">")
        .writeTitle(kindName(item.kind), anchor, .shownName(item))
        if item.kind != .Namespace
        {
            .writeSourceLink(ref item.declarations[0])
        }

        .html.append("</div>\n")

        let prefix = String.from(.prose.anchorPrefix)
        for ref declaration, i in item.declarations
        {
            .prose.anchorPrefix   = Format.toString("%_%", anchor.toString(), i)
            .prose.links.generics = declaration.generics.toSlice()
            if declaration.comment.count
            {
                .prose.write(declaration.comment.toSlice())
            }

            // A namespace has no text of its own.
            appendSignature(.html, declaration.signature, ref .prose.links, declaration.references.toSlice())
        }

        .prose.anchorPrefix   = prefix
        .prose.links.generics = item.declarations[0].generics.toSlice()
        .html.append("</section>\n")
    }

    mtd const shownName(item: *const Item)->string => item.kind == .Namespace ? item.name : ownerQualifiedName(item.name)

    mtd writeSourceLink(declaration: *const Declaration)
    {
        let address = .input.isRuntime ? RuntimeAddress : .input.address
        if address.count == 0
        {
            return
        }

        .html.append("<a class=\"api-item-title-src-ref\" href=\"")
        appendAttribute(.html, address)
        .html.append(address[address.count - 1] == '/' ? "" : "/")
        appendAttribute(.html, .shownPath(.input.sources[declaration.source].text.path))
        .html.append(Format.toString("#L%\">src</a>", declaration.line))
    }

    mtd writeMembers(item: *const Item)
    {
        if item.members.isEmpty()
        {
            return
        }

        let isEnum = item.kind == .Enum
        .html.append(isEnum ? "<h3>Cases" : "<h3>Fields")
        .html.append("</h3>\n<table class=\"table-enumeration api-summary\">\n<thead><tr><th>Name</th>")
        .html.append(isEnum ? "" : "<th>Type</th>")
        .html.append("<th>Description</th></tr></thead>\n<tbody>\n")

        var hasDetails = false
        for ref member in item.members
        {
            let isDetailed = isLong(member.comment.toSlice())
            hasDetails = hasDetails or isDetailed
            .addAnchor(isDetailed ? "<tr><td class=\"code-type\"><a href=\"#" : "<tr><td id=\"", member.name, isDetailed ? "\">" : "\" class=\"code-type\">")
            .add("", lastName(member.name), isDetailed ? "</a></td>" : "</td>")
            if not isEnum
            {
                .html.append("<td class=\"code-type\">")
                if member.isResolved
                {
                    .prose.links.appendTypeName(.html, member.typeName)
                }
                else
                {
                    appendEscaped(.html, member.typeName)
                }

                .html.append("</td>")
            }

            .html.append("<td>")
            .writeSummary(member.comment.toSlice())
            .html.append("</td></tr>\n")
        }

        .html.append("</tbody>\n</table>\n")
        if hasDetails
        {
            .writeDetails(item)
        }
    }

    // Writes the whole comment of the members that have more than a line.
    mtd writeDetails(item: *const Item)
    {
        .addAnchor("<h3 id=\"", item.name, item.kind == .Enum ? "_member-details\">Case details" : "_member-details\">Field details")
        .html.append("</h3>\n<div class=\"api-member-details\">\n")
        let prefix = String.from(.prose.anchorPrefix)
        for ref member in item.members where isLong(member.comment.toSlice())
        {
            .addAnchor("<section class=\"api-member-detail\"><h4 id=\"", member.name, "\"><span class=\"api-member-name\">")
            .add("", lastName(member.name), "</span>")
            .addAnchor("<a class=\"api-member-permalink\" href=\"#", member.name, "\" aria-label=\"Permalink\">#</a></h4>\n")
            .prose.anchorPrefix.clear()
            appendAnchor(ref .prose.anchorPrefix, member.name)
            .prose.write(member.comment.toSlice())
            .html.append("</section>\n")
        }

        .prose.anchorPrefix = prefix
        .html.append("</div>\n")
    }

    // Adds what the search box of the page can find.
    mtd const writeIndex(index: *SearchIndex)
    {
        const Letters: [?] string = ["s", "i", "e", "c", "a", "t", "f", "n"]

        for ref space in .namespaces
        {
            index.addSymbol("n", space.name, "", true)
        }

        for ref item in .model.items
        {
            if not .isNamespace(item.name)
            {
                index.addSymbol(Letters[cast(u64, item.kind)], item.name, firstLine(item.declarations[0].comment.toSlice()))
            }

            for ref member in item.members
            {
                index.addSymbol(item.kind == .Enum ? "k" : "v", member.name, firstLine(member.comment.toSlice()))
            }
        }

        for ref guide in .guides
        {
            index.addHeading(guide.title, guide.anchor)
        }

        if .comments.count
        {
            index.addHeading("File documentation", "file-documentation")
        }
    }

    mtd const isNamespace(name: string)->bool
    {
        for ref space in .namespaces
        {
            if space.name == name
            {
                return true
            }
        }

        return false
    }
}

private func groupOf(kind: ItemKind)->Group
{
    switch kind
    {
    case .Struct, .Interface, .Alias: return .Types
    case .Enum:                       return .Enumerations
    case .Constant:                   return .Constants
    case .Function, .Attribute:       return .Functions
    case .Namespace:                  return .Other
    }
}

private func kindClass(kind: ItemKind)->string
{
    const Names: [?] string = ["struct", "interface", "enum", "const", "alias", "attr", "func", "namespace"]
    return Names[cast(u64, kind)]
}

private func kindName(kind: ItemKind)->string => kind == .Alias ? "type alias" : kindClass(kind)

private func firstLine(lines: [..] const string)->string
{
    for line in lines where trim(line).count
    {
        return line
    }

    return ""
}

// Returns whether a comment has more than its first line.
private func isLong(lines: [..] const string)->bool
{
    var count = 0_u32
    for line in lines where trim(line).count
    {
        count += 1
    }

    return count > 1
}
