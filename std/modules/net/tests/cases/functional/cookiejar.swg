#global private
#global #[Swag.StrictSafety]

using Core

func cookieTarget(url: string)->Url.HttpTarget => expect Url.parseHttp(url)

func cookieTime(year, month, day: u16)->Time.Timestamp
{
    var date: Time.DateTime
    date.year  = year
    date.month = month
    date.day   = day
    return Time.Timestamp.fromDateTime(date)
}

#test
{
    var jar: Http.CookieJar
    let now    = cookieTime(2030, 1, 1)
    let origin = cookieTarget("http://www.example.com/a/b/page")
    Swag.require(jar.store(origin, "first=1", now))
    Swag.require(jar.store(origin, "wide=2; Domain=.Example.COM; Path=/", now))
    Swag.require(jar.count() == 2)

    // The longer path comes first; a host-only cookie does not reach a sibling name.
    Swag.require(jar.header(cookieTarget("http://www.example.com/a/b/other?x=/y"), now) == "first=1; wide=2")
    Swag.require(jar.header(cookieTarget("http://www.example.com/a/bc"), now) == "wide=2")
    Swag.require(jar.header(cookieTarget("http://api.example.com/a/b/"), now) == "wide=2")
    Swag.require(jar.header(cookieTarget("http://badexample.com/"), now).isEmpty())

    Swag.require(jar.store(origin, "first=3", now))
    Swag.require(jar.header(origin, now) == "first=3; wide=2")
    Swag.require(jar.store(origin, "first=; Max-Age=0", now))
    Swag.require(jar.header(origin, now) == "wide=2")
    jar.clear()
    Swag.require(jar.count() == 0)
}

#test
{
    var jar: Http.CookieJar
    let now    = cookieTime(2030, 1, 1)
    let origin = cookieTarget("https://example.com/")
    Swag.require(jar.store(origin, "old=1; Expires=Wed, 09 Jun 2021 10:18:14 GMT", now))
    Swag.require(jar.count() == 0)
    Swag.require(jar.store(origin, "dated=1; expires=Sunday, 06-Jan-30 08:49:37 GMT", now))
    Swag.require(jar.store(origin, "aged=1; Max-Age=60; Expires=Thu, 01 Jan 1970 00:00:00 GMT", now))
    Swag.require(jar.store(origin, "long=1; Max-Age=999999999999", now))
    Swag.require(jar.header(origin, now) == "dated=1; aged=1; long=1")
    Swag.require(jar.header(origin, cookieTime(2030, 1, 2)) == "dated=1; long=1")
    Swag.require(jar.header(origin, cookieTime(2030, 2, 1)) == "long=1")

    // No server can make a cookie live more than 400 days.
    Swag.require(jar.header(origin, cookieTime(2031, 3, 1)).isEmpty())
}

#test
{
    var jar: Http.CookieJar
    let now      = cookieTime(2030, 1, 1)
    let secure   = cookieTarget("https://www.example.com/")
    let insecure = cookieTarget("http://www.example.com/")
    for refused in ["", "=", "a=1; Domain=other.com", "a=1; Domain=com", "a=1; Domain=a.www.example.com",
                    "__Secure-a=1", "__Host-a=1; Secure; Path=/; Domain=example.com", "a=1\n"]
    {
        Swag.require(not jar.store(secure, refused, now))
    }

    Swag.require(not jar.store(insecure, "a=1; Secure", now))
    Swag.require(jar.store(secure, "id=safe; Secure; Path=/", now))
    Swag.require(not jar.store(insecure, "id=forged; Path=/", now))
    Swag.require(jar.header(insecure, now).isEmpty())
    Swag.require(jar.header(secure, now) == "id=safe")
    Swag.require(jar.store(secure, "__Host-b=2; Secure; Path=/", now))

    jar.isPublicSuffix = func(domain) => domain == "co.uk"
    Swag.require(not jar.store(cookieTarget("http://shop.co.uk/"), "a=1; Domain=co.uk", now))

    let address = cookieTarget("http://127.0.0.1/")
    Swag.require(not jar.store(address, "a=1; Domain=0.0.1", now))
    Swag.require(jar.store(address, "a=1; Domain=127.0.0.1", now))
}

// A nameless cookie cannot pass its value off as a prefixed name, and prefixes ignore case.
#test
{
    var jar: Http.CookieJar
    let now    = cookieTime(2030, 1, 1)
    let secure = cookieTarget("https://www.example.com/")
    for refused in ["=__Host-a=1", "__Secure-a", "=__host-a=1; Secure; Path=/", "__secure-a=1", "__HOST-a=1; Secure; Path=/x"]
    {
        Swag.require(not jar.store(secure, refused, now), refused)
    }

    Swag.require(jar.count() == 0)
}

// The final dot of an absolute host name does not turn a top-level domain into a registrable one.
#test
{
    var jar: Http.CookieJar
    let now    = cookieTime(2030, 1, 1)
    let origin = cookieTarget("http://www.example.co.uk./")
    Swag.require(not jar.store(origin, "a=1; Domain=uk.", now))
    jar.isPublicSuffix = func(domain) => domain == "co.uk"
    Swag.require(not jar.store(origin, "a=1; Domain=co.uk.", now))
    Swag.require(jar.store(origin, "a=1; Domain=example.co.uk.", now))
}

// An incomplete or malformed date is ignored, which leaves a cookie for the session.
#test
{
    let now    = cookieTime(2030, 1, 1)
    let origin = cookieTarget("https://example.com/")
    for expires in ["09 Jun 10:18:14 GMT", "Jun 2021 10:18:14", "09 Jun 2021", "09 Jun 2021 :::",
                    "09 Jun 2021 10-18-14", "09 Jun 2021 123:18:14", "00 Jun 2021 10:18:14", "09 Jun 20210 10:18:14"]
    {
        var jar: Http.CookieJar
        Swag.require(jar.store(origin, Format.toString("a=1; Expires=%", expires), now))
        Swag.require(jar.count() == 1, expires)
    }

    for expires in ["09 Jun 2021 1:8:4", "Jun 9 10:18:14 2021", "9 June 21 10:18:14z", "01 Jan 00 00:00:00"]
    {
        var jar: Http.CookieJar
        Swag.require(jar.store(origin, Format.toString("a=1; Expires=%", expires), now))
        Swag.require(jar.count() == 0, expires)
    }
}
