#global public

using Core

// What a document wants a resource for.
enum HtmlResourceKind
{
    StyleSheet     // A linked or imported style sheet.
    Image          // A picture, shown inline or as a background.
    Font           // A face of an `@font-face` rule.
}

// Returns the absolute URL that `reference` names in the document or sheet at `base`, or an
// empty string to refuse it.
//
// [[Gui.HtmlView]] can call this from the worker that lays a large document out, so the function
// must not depend on the thread it runs on.
alias HtmlResourceResolver = func(base: string, reference: string)->String

// What a view accepts from one document: the number of resources, and their bytes.
internal const HtmlResourceCountLimit = 256_u64
internal const HtmlResourceSizeLimit  = 8 * 1024 * 1024_u64
internal const HtmlResourceTotalLimit = 64 * 1024 * 1024_u64

private const HtmlResourceUrlLimit = 8 * 1024_u64

// Returns the encoding a charset label names, among those `Core.Text` reads. The Latin-1 family
// is code page 1252, as the HTML standard has it.
internal func htmlEncodingOfLabel(label: string)->struct { encoding: Text.Encoding, matched: bool }
{
    var result: #returntype
    result.matched = true
    let name = String.from(Latin1.trim(label)).toLower()
    switch name.toString()
    {
    case "utf-8", "utf8":      result.encoding = .Utf8
    case "utf-16", "utf-16le": result.encoding = .Utf16Le
    case "utf-16be":           result.encoding = .Utf16Be

    case "windows-1252", "iso-8859-1", "iso8859-1",
         "latin1", "l1", "cp1252", "ascii", "us-ascii":
        result.encoding = .Windows1252

    default: result.matched = false
    }

    return result
}

// Returns the label of the `@charset` rule that a style sheet starts with, or nothing.
internal func htmlSheetCharset(bytes: [..] const u8)->string
    where result from bytes
{
    const Opening = "@charset \""
    let probe = cast(string, bytes[until Math.min(bytes.count, 64)])
    if not Utf8.startsWith(probe, Opening)
    {
        return ""
    }

    let rest  = probe[Opening.count to]
    let quote = Utf8.indexOf(rest, '"'_rune)
    return quote == Swag.U64.Max ? "" : rest[until quote]
}

// Decides how received bytes spell their characters: a byte-order mark, then the label of the
// transport, then the one the content declares, and otherwise the content itself.
internal func htmlResourceEncoding(bytes: [..] const u8, transport, declared: string)->struct { encoding: Text.Encoding, source: HtmlEncodingSource }
{
    var result: #returntype
    result.source   = .ByteOrderMark
    result.encoding = .Utf8
    if Text.hasBom(bytes, .Utf8)
    {
        return result
    }

    result.encoding = .Utf16Le
    if Text.hasBom(bytes, .Utf16Le)
    {
        return result
    }

    result.encoding = .Utf16Be
    if Text.hasBom(bytes, .Utf16Be)
    {
        return result
    }

    result.source = .Declaration
    let named = htmlEncodingOfLabel(transport)
    if named.matched
    {
        result.encoding = named.encoding
        return result
    }

    // A declaration was read as ASCII, so it cannot name a wider encoding.
    let written = htmlEncodingOfLabel(declared)
    if written.matched
    {
        result.encoding = written.encoding == .Windows1252 ? .Windows1252 : .Utf8
        return result
    }

    result.source   = .Content
    result.encoding = Utf8.isValid(bytes) ? .Utf8 : .Windows1252
    return result
}

// Converts received bytes to UTF-8, without their byte-order mark.
internal func htmlDecodeBytes(bytes: [..] const u8, encoding: Text.Encoding)->String
{
    let skip = Text.hasBom(bytes, encoding) ? Text.bomLength(encoding) : 0_u64
    return Text.decode(bytes[skip to], encoding)
}

internal enum HtmlResourceState
{
    Requested     // Wanted, and neither supplied nor refused yet.
    Ready         // `bytes` holds it.
    Refused       // It will not come.
}

// One resource of the document on screen. Its bytes never change once it is `Ready`.
internal struct HtmlResource
{
    url:       String
    location:  String     // Where it was found; differs from `url` after a redirect.
    charset:   String     // What the transport said its text is written in.
    kind:      HtmlResourceKind
    state:     HtmlResourceState
    bytes:     Array!{u8}
    announced: bool     // Whether the host was told it is wanted.
}

// The resources of a document that was given as text with the URL it came from.
//
// The interface thread and a layout worker both read it. Each entry keeps its address until the
// document is replaced, which happens only once no worker is left.
internal struct HtmlResourceStore
{
    resolver:    maybe HtmlResourceResolver
    mutex:       Swag.Mutex
    entries:     Array!{*HtmlResource}
    index:       HashTable!{String, u32}
    bytes:       u64
    unannounced: u64
    arrived:     bool     // Bytes came in that the layout has not used yet.
    stylesStale: bool     // Among them a sheet or a font, so the rules must be read again.
}

internal impl HtmlResourceStore
{
    mtd opDrop()
    {
        .clear()
    }

    // Forgets every resource. No worker may be running.
    mtd clear()
    {
        for entry in .entries
        {
            Memory.delete(entry)
        }

        .entries.clear()
        .index.clear()
        .resolver    = null
        .bytes       = 0
        .unannounced = 0
        .arrived     = false
        .stylesStale = false
    }

    mtd const isActive()->bool => .resolver != null

    // Returns the absolute URL of a reference, or an empty string when the host refuses it.
    mtd const resolve(base, reference: string)->String
    {
        if not .resolver or not reference.count
        {
            return {}
        }

        let url = .resolver(base, reference)
        return url.count > HtmlResourceUrlLimit ? String{} : url
    }

    // Returns the resource that `reference` names, asking for it the first time, or null when it
    // is refused before being asked for.
    mtd want(base, reference: string, kind: HtmlResourceKind)->maybe *HtmlResource
    {
        let url = .resolve(base, reference)
        if url.isEmpty()
        {
            return null
        }

        .mutex.lock()
        defer .mutex.unlock()
        let found = .index.tryFind(url)
        if found
        {
            return .entries[found.value]
        }

        if .entries.count >= HtmlResourceCountLimit
        {
            return null
        }

        let entry = Memory.new!{HtmlResource}()
        entry.url  = url
        entry.kind = kind
        .index.add(url, cast(u32, .entries.count))
        .entries.add(entry)
        .unannounced += 1
        return entry
    }

    // Returns the state of an entry as another thread may have left it.
    mtd stateOf(entry: *const HtmlResource)->HtmlResourceState
    {
        .mutex.lock()
        defer .mutex.unlock()
        return entry.state
    }

    // Takes the bytes of a requested resource. One past the budgets is refused.
    mtd supply(url: string, bytes: [..] const u8, location, charset: string)
    {
        .mutex.lock()
        defer .mutex.unlock()
        let found = .index.tryFind(String.from(url))
        if not found
        {
            return
        }

        let entry = .entries[found.value]
        if entry.state != .Requested
        {
            return
        }

        if bytes.count == 0 or
           bytes.count > HtmlResourceSizeLimit or
           bytes.count > HtmlResourceTotalLimit - .bytes
        {
            entry.state = .Refused
            return
        }

        entry.bytes.add(bytes)
        entry.location = Utf8.contains(location, "://") and location.count <= HtmlResourceUrlLimit ? location : url
        entry.charset  = charset
        entry.state    = .Ready
        .bytes         += bytes.count
        .arrived       = true
        .stylesStale   = .stylesStale or entry.kind != .Image
    }

    mtd refuse(url: string)
    {
        .mutex.lock()
        defer .mutex.unlock()
        let found = .index.tryFind(String.from(url))
        if found and .entries[found.value].state == .Requested
        {
            .entries[found.value].state = .Refused
        }
    }

    // Returns the entries the host has not been told about yet, which it now is.
    mtd takeRequests()->Array!{*HtmlResource}
    {
        .mutex.lock()
        defer .mutex.unlock()
        var result: #returntype
        for entry in .entries where not entry.announced
        {
            entry.announced = true
            result.add(entry)
        }

        .unannounced = 0
        return result
    }

    mtd pendingCount()->u64
    {
        .mutex.lock()
        defer .mutex.unlock()
        var result: u64
        for entry in .entries where entry.state == .Requested
        {
            result += 1
        }

        return result
    }

    // Returns whether the view has requests to announce or bytes to lay out.
    mtd hasWork()->bool
    {
        .mutex.lock()
        defer .mutex.unlock()
        return .unannounced != 0 or .arrived
    }
}
