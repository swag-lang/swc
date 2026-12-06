#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Errors

// Three overlapping POC volumes; the first spans two tile-parts, and the next
// two have their own POC markers. The packets were independently reordered from
// an OpenJPEG lossless LRCP encoding.
const Encoded = "/0//UQAvAAAAAAARAAAAEwAAAAMAAAAFAAAAEwAAABQAAAAAAAAAAAADBwEBBwEBBwEB/1IADwEAAAMAAgAAAAEzMzP/XAAKQEBISFBISFD/ZAAlAAFDcmVhdGVkIGJ5IE9wZW5KUEVHIHZlcnNpb24gMi41LjP/kAAKAAAAAAAeAAP/XwAJAAAAAQICBP+TgICAgID/kAAKAAAAAABSAQP/XwAJAQEAAgMDA/+TgKRgAn+PgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICA/5AACgAAAAAEFAID/18ACQAAAAMh/wD/k4CAgICAgICAgICAgICAgICAgICAgICAgICA4fnDXyAvzg58IIAN311z/38ENwWYKwPj9QP+oDvnB3zggBQIlk284X8L8HsK9lsBz+P1A984L9QJDoIN1xeLlarnAYML9shNA8PqBp+AZD7QoAt1lMxhbQk+nl+e2F8Ry0Anrwk9RBw1RgqHnrPPwBAIVsD+wfODn4A0PtBABIzVBWBvev9/ByLLLcfaBAFvw+oG+8Ih9oYAEaihbUjIV1keT4g1ALMC17sJlbT70v8b6L/PwBQLFMcfP8PqBJ+ALD7QQA4fUTUCwODM5wv3Tn/PwAgIj8faDz8AqPwCwAw0BdyI638JN570v+mJNq1JGBmu2ljXoRnnQ9/H2ggFdznxwfOEn4AsfgCACmPKfwcjEce/B58mac/ACAQbwfOEh9QJB9QOBXSAfwZonCQT6jYXfCZ/x9oNfmFQ+0JADjBvbq5/FizkarTiVg5RdwtFig9iH82+LcB8IQAKx8faGz8AqH2hgBxRg6QP/3j6nr4pOacYxUrhoWkikYnnGtfJHWQe3AEZ26mfx9ojPwFI/ARAGxff01CajfyDwqj5rXv0O38Dm2o/fqW5/TrJe4BLnazpv4lAzxXYyW7kAFfrNesieSA1cB1/z8AYCkFTnR2vx9oRH2gcH1AgEppOpCIzzZ8ITQ8NUx/fw+oJgfIEgPkBgA2cZjK/g0njfw8F2B8QOf7A+QEACD/H2gsfaCx+AQAOPJSPvxACFPfPC4vo3AvTJXfB84WfgFR+ASAL8EBRJwOgWIkbPbAsnn8Ogngpw1VSmw/PwAwLRGbH2hk/AKj8A4AfoqjZa36WvWDQ9z8V/U+xgyHPW1A/DtI9xVkBGhv0LnHhFDHH2iM/ATj8BIAMnqGbSClo0qfj11wgyltsHwmqby7vcYtMDv8l+KkiNAA2ttcXZe0rz3IiMSm5b0EOZJanDl/PwBQPx581L8PqBoHyAoD5AYAE5CpduKQK3w4RmcfaEz8AaPwBgAxSv2eTP8dIcwrvYFlJNw5yrRETf8/ACAclwfOEn4AsfgDgCGCSfwTriJ9GDnkKYl4aT8faCz8AmPwCgBB9O+EPFME2Pjd82WwvEIsQJEroqa05l9+YGARxF8faGz8AqPwDgB1GRJZxyAkBzxsstoMXMYwgE9qqEdg/FzI/b/992kYt0aPHj7/H2iE/ATj8BIAJ8EUEK7XiXM6pR7NHKq0AGvl0MugZ8xcTrj9vBUAr5BlSTxX4QH7lBn0JbjiVzcDLEZmBP8faDBQ0y7HJ38faDz8AOPwBQBFedI5d48MLr8EMH0ZEn8Hzh4PnCQHyAxHVg/TN3M8HdnpfEDn+wPkBAAg//9k="

#test
{
    let input = expect Base64.decode(Encoded)
    let image = expect Image.decode("progression.j2k", input.toSlice())
    Swag.require(image.width == 14 and image.height == 14 and image.pixelFormat == .RGB8)
    Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == 1564644160_u32)
}

#test
{
    var input = expect Base64.decode(Encoded)
    const FirstPocOrder = 141
    Swag.require(input[FirstPocOrder] == 4)
    input[FirstPocOrder] = 5
    var outcome: Swag.Error
    discard catch Image.decode("invalid-progression.j2k", input.toSlice()) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
}
