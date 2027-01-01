#global private
#global #[Swag.StrictSafety]

using Core

// The reference resolution examples of section 5.4 of RFC 3986.
#test
{
    let cases: [?] [2] string = [
        ["g:h", "g:h"], ["g", "http://a/b/c/g"], ["./g", "http://a/b/c/g"], ["g/", "http://a/b/c/g/"],
        ["/g", "http://a/g"], ["//g", "http://g"], ["?y", "http://a/b/c/d;p?y"], ["g?y", "http://a/b/c/g?y"],
        ["#s", "http://a/b/c/d;p?q#s"], ["g#s", "http://a/b/c/g#s"], ["g?y#s", "http://a/b/c/g?y#s"],
        [";x", "http://a/b/c/;x"], ["g;x", "http://a/b/c/g;x"], ["", "http://a/b/c/d;p?q"],
        [".", "http://a/b/c/"], ["./", "http://a/b/c/"], ["..", "http://a/b/"], ["../", "http://a/b/"],
        ["../g", "http://a/b/g"], ["../..", "http://a/"], ["../../", "http://a/"], ["../../g", "http://a/g"],
        ["../../../g", "http://a/g"], ["/./g", "http://a/g"], ["/../g", "http://a/g"],
        ["g.", "http://a/b/c/g."], [".g", "http://a/b/c/.g"], ["g..", "http://a/b/c/g.."],
        ["./g/.", "http://a/b/c/g/"], ["g/./h", "http://a/b/c/g/h"], ["g/../h", "http://a/b/c/h"],
        ["g?y/./x", "http://a/b/c/g?y/./x"], ["g#s/../x", "http://a/b/c/g#s/../x"]]
    for one in cases
    {
        let result = expect Url.resolve("http://a/b/c/d;p?q", one[0])
        Swag.require(result == one[1])
    }
}

#test
{
    // Empty components stay apart from absent ones, and encoded delimiters stay encoded.
    for text in ["http://a?", "http://a#", "http://a/%2F?x=1&x=2", "http://[::1]:8/p", "mailto:a@b", "a/b"]
    {
        let reference = expect Url.parseReference(text)
        Swag.require(reference.toString() == text)
    }

    let parts = expect Url.parseReference("HTTP://u@h:1/p?q#f")
    Swag.require(parts.scheme == "HTTP" and parts.authority == "u@h:1" and parts.path == "/p")
    Swag.require(parts.query == "q" and parts.fragment == "f")
    requireError(try Url.resolve("relative", "g"), Errors.InvalidFormatError)

    // A path that starts with two slashes must not read back as an authority.
    let rooted = expect Url.resolve("file:/a/b", "/..//host/c")
    Swag.require(rooted == "file:/.//host/c")
    Swag.require(not (expect Url.parseReference(rooted)).hasAuthority)

    // Removing the first relative segment keeps the slash before the following segment.
    Swag.require((expect Url.resolve("x:a/b", "../g")) == "x:/g")
    Swag.require((expect Url.resolve("x:a/b", "..")) == "x:/")
    Swag.require((expect Url.resolve("x:a/b/c", "../g")) == "x:a/g")
    Swag.require((expect Url.resolve("x:a/b", "../../g")) == "x:/g")

    for invalid in ["a b", "a#b#c", "%zz", "1:b", "/a[1]"]
    {
        requireError(try Url.parseReference(invalid), Errors.InvalidFormatError)
    }
}

#test
{
    Swag.require(Url.escape("http://h/a b/é?q=[1]#x#y") == "http://h/a%20b/%C3%A9?q=%5B1%5D#x%23y")
    Swag.require(Url.escape("http://[::1]/100%/%41") == "http://[::1]/100%25/%41")
    Swag.require(Url.escape("a//b[1]") == "a//b%5B1%5D")
    let once = Url.escape("a b%")
    Swag.require(Url.escape(once) == once)
}
