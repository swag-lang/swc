#global internal
#global namespace Doc

using Core

// Orders the declarations that share a short name: the first one takes the name, two equal ones lose it.
enum LinkRank: u8
{
    Qualified          // The complete name
    OwnerQualified     // The name behind the one of its owner
    TopLevel           // The name of a declaration of a namespace
    Owned              // The name of a declaration of a type
    Member             // The name of a field or of an enum value
}

// Says where a name leads.
struct LinkTarget
{
    page:        string = ""     // Page that holds the declaration, or nothing for the same one
    name:        string = ""     // Complete name, which gives the anchor
    isNamespace: bool            // The anchor is the one of the summary of a namespace
    isAmbiguous: bool            // Several declarations have the name, and none comes first
    rank:        LinkRank
}

// Finds the declaration that a name written in a documentation text stands for.
struct LinkTable
{
    targets: HashTable!{string, LinkTarget}
}

impl LinkTable
{
    // Gives `name` to a target, unless a better one has it.
    mtd add(name: string, target: LinkTarget)
        where .targets keeps name
    {
        if name.count == 0
        {
            return
        }

        let known = .targets.tryFind(name)
        if known == null or target.rank < known.value.rank
        {
            .targets.add(name, target)
        }
        else if target.rank == known.value.rank and not isSameTarget(known.value, target)
        {
            known.value.isAmbiguous = true
        }
    }

    // Gives a target its three names: the complete one, the one behind its owner, and its own.
    mtd addNames(target: LinkTarget, shortRank: LinkRank)
        where .targets keeps target
    {
        var entry = target
        entry.rank = .Qualified
        .add(entry.name, entry)
        entry.rank = .OwnerQualified
        .add(target.isNamespace ? entry.name : ownerQualifiedName(entry.name), entry)
        entry.rank = shortRank
        .add(lastName(entry.name), entry)
    }

    // Returns whether `name` has a target, or several.
    mtd const has(name: string)->bool => .targets.tryFind(name) != null

    // Returns the only target of `name`, if there is one.
    mtd const find(name: string)->maybe *const LinkTarget
    {
        let entry = .targets.tryFind(name)
        return entry and not entry.value.isAmbiguous ? ref entry.value : null
    }
}

private func isSameTarget(left, right: LinkTarget)->bool
{
    return left.isNamespace == right.isNamespace and
           left.page == right.page and
           sameAnchor(left.name, right.name)
}

// Returns the last part of a dotted name.
func lastName(name: string)->string
{
    let dot = findLast(name, '.')
    return dot == Swag.U64.Max ? name : cut(name, dot + 1)
}

// Returns the last two parts of a dotted name.
func ownerQualifiedName(name: string)->string
{
    let last = findLast(name, '.')
    if last == Swag.U64.Max or last == 0
    {
        return name
    }

    let previous = findLast(cut(name, 0, last), '.')
    return previous == Swag.U64.Max ? name : cut(name, previous + 1)
}

// Holds what a text can link to.
struct LinkScope
{
    local:      maybe *const LinkTable     // Declarations of the page
    external:   maybe *const LinkTable     // Declarations of the imported modules
    pages:      maybe *const HashTable!{string, String}     // Page of each imported module
    moduleName: string = ""     // Name that can precede the ones of the page
    generics:   [..] const string = []     // Generic parameters, which hide the declarations of the same name
}

impl LinkScope
{
    // Appends a link to the declaration called `name`, and returns whether there is one.
    mtd const appendLink(html: *String, name: string)->bool
    {
        if .hides(name)
        {
            return false
        }

        if let target = .find(name)
        {
            openLink(html, target)
        }
        else if hasAt(name, 0, "Swag.")
        {
            let target = LinkTarget{page: RuntimePage, name: name}
            openLink(html, ref target)
        }
        else if let page = .pageOf(name)
        {
            let target = LinkTarget{page: page.toString(), name: name}
            openLink(html, ref target)
        }
        else
        {
            return false
        }

        appendEscaped(html, name)
        html.append("</a>")
        return true
    }

    // Appends a link to the declaration called `name` that follows `owner.` in a sample, and returns whether there is one.
    //
    // The name behind its owner comes first, as several declarations can share the short one.
    mtd const appendOwnedLink(html: *String, owner, name: string)->bool
    {
        var path = String.from(owner)
        path.append(".")
        path.append(name)
        if let target = .hides(owner) ? null : .find(path.toString())
        {
            openLink(html, target)
            appendEscaped(html, name)
            html.append("</a>")
            return true
        }

        return .appendLink(html, name)
    }

    // Appends a link to the declaration of complete name `name`, with `label` as its text.
    mtd const appendNamedLink(html: *String, name, label: string)
    {
        var target = .local ? .local.find(name) : null
        if target == null and .external
        {
            target = .external.find(name)
        }

        if target
        {
            openLink(html, target)
        }

        appendEscaped(html, label)
        html.append(target ? "</a>" : "")
    }

    // Appends a type, where each name but those of its fields and of its parameters can be a link.
    mtd const appendTypeName(html: *String, type: string)
    {
        var at = 0_u64
        while at < type.count
        {
            var stop = at + 1
            if not isLetter(type[at])
            {
                appendEscaped(html, cut(type, at, stop))
                at = stop
                continue
            }

            while stop < type.count and (isIdentifierPart(type[stop]) or type[stop] == '.')
            {
                stop += 1
            }

            while type[stop - 1] == '.'
            {
                stop -= 1
            }

            var next = stop
            while next < type.count and isSpace(type[next])
            {
                next += 1
            }

            let name    = cut(type, at, stop)
            let isLabel = next < type.count and type[next] == ':'
            if isLabel or not .appendLink(html, name)
            {
                appendEscaped(html, name)
            }

            at = stop
        }
    }

    private mtd const hides(name: string)->bool
    {
        for generic in .generics where hasAt(name, 0, generic)
        {
            if name.count == generic.count or name[generic.count] == '.'
            {
                return true
            }
        }

        return false
    }

    // A name that several declarations of the page share leads nowhere: the one of another module would mislead.
    private mtd const find(name: string)->maybe *const LinkTarget
    {
        if .local
        {
            if .local.has(name)
            {
                return .local.find(name)
            }

            let prefix = .moduleName.count
            if prefix and name.count > prefix and name[prefix] == '.' and hasAt(name, 0, .moduleName)
            {
                if let target = .local.find(cut(name, prefix + 1))
                {
                    return target
                }
            }
        }

        return .external ? .external.find(name) : null
    }

    private mtd const pageOf(name: string)->maybe *const String
    {
        let dot = find(name, ".")
        if dot == Swag.U64.Max or .pages == null
        {
            return null
        }

        let entry = .pages.tryFind(cut(name, 0, dot))
        return entry ? ref entry.value : null
    }
}

// Page of the declarations of the runtime.
const RuntimePage = "swag.runtime.html"

private func openLink(html: *String, target: *const LinkTarget)
{
    html.append("<a href=\"")
    appendAttribute(html, target.page)
    html.append(target.isNamespace ? "#namespace_" : "#")
    appendAnchor(html, target.name)
    html.append("\">")
}
