#global #[Swag.StrictSafety]
#global public
#global namespace Http

using Core

// The longest name and value pair that a jar keeps, in bytes.
private const MaxCookieBytes = 4096_u64

// The longest `Domain` or `Path` attribute that a jar reads, in bytes.
private const MaxCookieAttributeBytes = 1024_u64

// The cookies one domain can hold before its oldest ones are dropped.
private const MaxCookiesPerDomain = 50_u64

// The cookies a jar can hold before its oldest ones are dropped.
private const MaxCookies = 3000_u64

// The longest life a server can give a cookie, in seconds: 400 days.
private const MaxCookieAge = 400 * 24 * 60 * 60_u64

// Tells whether `domain` is a public suffix, under which unrelated owners register names.
alias PublicSuffixQuery = func(domain: string)->bool

private struct Cookie
{
    name:       String
    value:      String
    domain:     String     // Lowercase, without a leading dot.
    path:       String
    expires:    Time.Timestamp     // Meaningful for a persistent cookie only.
    persistent: bool     // Otherwise the cookie lives as long as the jar.
    secure:     bool
    hostOnly:   bool     // Sent to `domain` alone, not to the names under it.
}

// The cookies a client has received, and the rules of RFC 6265 that choose which to send back.
//
// A jar lives in memory: nothing is read from or written to disk. The caller gives the current
// UTC time to each operation. The operations can be used from several threads.
//
// Without `isPublicSuffix`, a `Domain` attribute is refused when it is a single label such as
// `com`, but two-label registries such as `co.uk` are not recognized. `SameSite` and `HttpOnly`
// are not applied: a jar has no notion of the page that causes a request, or of scripts.
#[Swag.NoCopy]
struct CookieJar
{
    public
    {
        isPublicSuffix: maybe PublicSuffixQuery     // Refuses cookies for the registries it names.
    }

    private
    {
        #[Swag.Level("CookieJar")]
        mutex: Swag.Mutex
        #[Swag.GuardedBy("mutex")]
        cookies: Array!{Cookie}     // Oldest first.
    }
}

impl CookieJar
{
    // Applies one `Set-Cookie` value received from `origin`, and returns whether it was accepted.
    //
    // A refused value is one that is malformed, too long, set for a foreign domain or a public
    // suffix, marked `Secure` by an insecure origin, or breaks the `__Secure-` or `__Host-`
    // prefix rules. An accepted value whose date is past removes the cookie it names.
    #[Swag.Discardable]
    mtd store(origin: Url.HttpTarget, setCookie: string, now: Time.Timestamp)->bool
    {
        var cookie: Cookie
        if not parseSetCookie(ref cookie, origin, setCookie, now)
        {
            return false
        }

        if not cookie.hostOnly and .isSuffix(cookie.domain)
        {
            // A host that is itself a suffix keeps the cookie for itself alone.
            if cookie.domain != origin.host
            {
                return false
            }

            cookie.hostOnly = true
        }

        Sync.scopedLock(ref .mutex)
        for ref old, index in .cookies where old.name == cookie.name and
                                             old.domain == cookie.domain and
                                             old.path == cookie.path
        {
            // An insecure origin cannot replace a cookie that only secure ones can set.
            if old.secure and not origin.secure
            {
                return false
            }

            .cookies.removeAtOrdered(index)
            break
        }

        if cookie.persistent and cookie.expires.ticks <= now.ticks
        {
            return true
        }

        .makeRoom(cookie.domain)
        .cookies.add(cookie)
        return true
    }

    // Returns the `Cookie` value to send with a request to `target`, or an empty string.
    //
    // Longer paths come first, then older cookies. Expired cookies are removed.
    mtd header(target: Url.HttpTarget, now: Time.Timestamp)->String
    {
        Sync.scopedLock(ref .mutex)
        .removeExpired(now)

        let question = Utf8.indexOf(target.path, '?')
        let path     = question == Swag.U64.Max ? target.path.toString() : target.path[until question]
        var chosen: Array!{u64}
        for ref cookie, index in .cookies where (not cookie.secure or target.secure) and
                                                (cookie.hostOnly ? cookie.domain == target.host :
                                                 isDomainMatch(target.host, cookie.domain)) and
                                                isPathMatch(path, cookie.path)
        {
            var at = chosen.count
            while at > 0 and .cookies[chosen[at - 1]].path.count < cookie.path.count
            {
                at -= 1
            }

            chosen.insertAt(at, index)
        }

        var result: #returntype
        for index in chosen
        {
            let cookie = ref .cookies[index]
            if not result.isEmpty()
            {
                result += "; "
            }

            if not cookie.name.isEmpty()
            {
                result += cookie.name
                result += "="
            }

            result += cookie.value
        }

        return result
    }

    // Returns the number of cookies held, including expired ones not yet removed.
    mtd count()->u64
    {
        Sync.scopedLock(ref .mutex)
        return .cookies.count
    }

    // Removes every cookie.
    mtd clear()
    {
        Sync.scopedLock(ref .mutex)
        .cookies.clear()
    }

    private mtd const isSuffix(domain: string)->bool
    {
        if Utf8.indexOf(domain, '.') == Swag.U64.Max
        {
            return true
        }

        return .isPublicSuffix and .isPublicSuffix(domain)
    }

    private mtd removeExpired(now: Time.Timestamp)
        where holds .mutex
    {
        var index = .cookies.count
        while index > 0
        {
            index -= 1
            if .cookies[index].persistent and .cookies[index].expires.ticks <= now.ticks
            {
                .cookies.removeAtOrdered(index)
            }
        }
    }

    // Drops the oldest cookies so that one more of `domain` fits.
    private mtd makeRoom(domain: string)
        where holds .mutex
    {
        var inDomain = 0_u64
        var oldest   = Swag.U64.Max
        for ref cookie, index in .cookies where cookie.domain == domain
        {
            inDomain += 1
            oldest   = Math.min(oldest, index)
        }

        if inDomain >= MaxCookiesPerDomain
        {
            .cookies.removeAtOrdered(oldest)
        }

        if .cookies.count >= MaxCookies
        {
            .cookies.removeAtOrdered(0)
        }
    }
}

private func parseSetCookie(cookie: *Cookie, origin: Url.HttpTarget, text: string, now: Time.Timestamp)->bool
{
    if hasControlByte(text, true)
    {
        return false
    }

    let semicolon = Utf8.indexOf(text, ';')
    let pair      = semicolon == Swag.U64.Max ? text : text[until semicolon]
    let equal     = Utf8.indexOf(pair, '=')
    let name      = equal == Swag.U64.Max ? "" : trimBlanks(pair[until equal])
    let value     = trimBlanks(equal == Swag.U64.Max ? pair : pair[equal + 1 to])
    if name.count + value.count == 0 or name.count + value.count > MaxCookieBytes
    {
        return false
    }

    cookie.name  = String.from(name)
    cookie.value = String.from(value)

    var domain = ""
    var path   = ""
    var expires:    Time.Timestamp
    var hasExpires: bool
    var maxAge:     u64
    var hasMaxAge:  bool
    var rest   = semicolon == Swag.U64.Max ? "" : text[semicolon + 1 to]
    while rest.count != 0
    {
        let next      = Utf8.indexOf(rest, ';')
        let attribute = next == Swag.U64.Max ? rest : rest[until next]
        rest = next == Swag.U64.Max ? "" : rest[next + 1 to]

        let cut  = Utf8.indexOf(attribute, '=')
        let key  = trimBlanks(cut == Swag.U64.Max ? attribute : attribute[until cut])
        let data = cut == Swag.U64.Max ? "" : trimBlanks(attribute[cut + 1 to])
        if isSameName(key, "secure")
        {
            cookie.secure = true
        }
        else if isSameName(key, "max-age")
        {
            if parseMaxAge(ref maxAge, data)
            {
                hasMaxAge = true
            }
        }
        else if isSameName(key, "expires")
        {
            if parseCookieDate(ref expires, data)
            {
                hasExpires = true
            }
        }
        else if data.count <= MaxCookieAttributeBytes
        {
            if isSameName(key, "domain") and data.count != 0
            {
                domain = data[0] == '.' ? data[1 to] : data
            }
            else if isSameName(key, "path")
            {
                path = data
            }
        }
    }

    // `Max-Age` wins over `Expires`, and neither can exceed the longest life.
    let latest = now.ticks + MaxCookieAge * Time.TicksPerSecond
    if hasMaxAge
    {
        cookie.persistent = true
        cookie.expires    = Time.Timestamp.fromTicks(maxAge == 0 ? 0 : now.ticks + maxAge * Time.TicksPerSecond)
    }
    else if hasExpires
    {
        cookie.persistent = true
        cookie.expires    = Time.Timestamp.fromTicks(Math.min(expires.ticks, latest))
    }

    if domain.count == 0
    {
        cookie.domain   = origin.host
        cookie.hostOnly = true
    }
    else
    {
        cookie.domain = String.toLower(domain)
        if not isDomainMatch(origin.host, cookie.domain)
        {
            return false
        }
    }

    cookie.path = String.from(path.count != 0 and path[0] == '/' ? path : defaultPath(origin.path))
    if cookie.secure and not origin.secure
    {
        return false
    }

    if Utf8.startsWith(name, "__Secure-") and not cookie.secure
    {
        return false
    }

    if Utf8.startsWith(name, "__Host-") and
       (not cookie.secure or not cookie.hostOnly or cookie.path != "/")
    {
        return false
    }

    return true
}

// Returns the folder of the request path, which a cookie without `Path` belongs to.
private func defaultPath(path: string)->string
    where result from path
{
    let question = Utf8.indexOf(path, '?')
    let plain    = question == Swag.U64.Max ? path : path[until question]
    let slash    = Utf8.lastIndexOf(plain, '/')
    return slash == Swag.U64.Max or slash == 0 ? "/" : plain[until slash]
}

// Returns whether `host` is `domain` or a name under it. An IP address only matches itself.
private func isDomainMatch(host, domain: string)->bool
{
    if host == domain
    {
        return true
    }

    if isIpLiteral(host) or host.count <= domain.count or not Utf8.endsWith(host, domain)
    {
        return false
    }

    return host[host.count - domain.count - 1] == '.'
}

private func isIpLiteral(host: string)->bool
{
    if Utf8.contains(host, ':'_u8)
    {
        return true
    }

    for byte in host where not Latin1.isDigit(byte) and byte != '.'
    {
        return false
    }

    return true
}

private func isPathMatch(path, cookiePath: string)->bool
{
    if path == cookiePath
    {
        return true
    }

    return Utf8.startsWith(path, cookiePath) and
           (cookiePath[cookiePath.count - 1] == '/' or path[cookiePath.count] == '/')
}

// Reads a `Max-Age` value; zero and negative ones ask for immediate removal.
private func parseMaxAge(result: *u64, text: string)->bool
{
    let negative = text.count != 0 and text[0] == '-'
    let digits   = negative ? text[1 to] : text
    if digits.count == 0
    {
        return false
    }

    var value = 0_u64
    for byte in digits
    {
        if not Latin1.isDigit(byte)
        {
            return false
        }

        value = Math.min(value * 10 + (byte - '0'), MaxCookieAge)
    }

    deref result = negative ? 0 : value
    return true
}

// Reads the free-form date of an `Expires` attribute, as section 5.1.1 of RFC 6265 does.
private func parseCookieDate(result: *Time.Timestamp, text: string)->bool
{
    const Months: [?] string = ["jan", "feb", "mar", "apr", "may", "jun",
                                "jul", "aug", "sep", "oct", "nov", "dec"]
    var day, month, year:     u32
    var hour, minute, second: u32
    var hasTime: bool

    var index = 0_u64
    while index < text.count
    {
        while index < text.count and isDateDelimiter(text[index])
        {
            index += 1
        }

        let start = index
        while index < text.count and not isDateDelimiter(text[index])
        {
            index += 1
        }

        let token = text[start until index]
        if token.count == 0
        {
            break
        }

        var at = 0_u64
        if not hasTime and Utf8.contains(token, ':'_u8)
        {
            hour    = readDigits(token, ref at, 2)
            at      += 1
            minute  = readDigits(token, ref at, 2)
            at      += 1
            second  = readDigits(token, ref at, 2)
            hasTime = true
            continue
        }

        let number = readDigits(token, ref at, 4)
        if at != 0
        {
            if day == 0 and at <= 2
            {
                day = number
            }
            else if year == 0 and at >= 2
            {
                year = number
            }

            continue
        }

        if month == 0 and token.count >= 3
        {
            for name, i in Months where isSameName(token[until 3], name)
            {
                month = cast(u32, i) + 1
            }
        }
    }

    if year >= 70 and year <= 99
    {
        year += 1900
    }
    else if year < 70
    {
        year += 2000
    }

    if not hasTime or
       month == 0 or
       year < 1601 or
       year > 9999 or
       hour > 23 or
       minute > 59 or
       second > 59
    {
        return false
    }

    var date: Time.DateTime
    date.year   = cast(u16, year)
    date.month  = cast(u16, month)
    date.day    = cast(u16, day)
    date.hour   = cast(u16, hour)
    date.minute = cast(u16, minute)
    date.second = cast(u16, second)
    if not date.isValid()
    {
        return false
    }

    deref result = Time.Timestamp.fromDateTime(date)
    return true
}

private func isDateDelimiter(byte: u8)->bool => not Latin1.isAsciiLetterOrDigit(byte) and byte != ':'

private func readDigits(token: string, at: *u64, max: u64)->u32
{
    var result: u32
    var count:  u64
    while deref at < token.count and count < max and Latin1.isDigit(token[deref at])
    {
        result   = result * 10 + (token[deref at] - '0')
        deref at += 1
        count    += 1
    }

    return result
}
