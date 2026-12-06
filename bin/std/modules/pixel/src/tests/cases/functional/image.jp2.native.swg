#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Errors

// Lossless fixtures generated from the color ramps used in the assertions.
const Jp2Rgb8   = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAAAtanAyaAAAABZpaGRyAAAAAwAAABMAAwcHAAAAAAAPY29scgEAAAAAABAAAAETanAyY/9P/1EALwAAAAAAEwAAAAMAAAAAAAAAAAAAABMAAAADAAAAAAAAAAAAAwcBAQcBAQcBAf9SAAwAAAABAAEEBAAB/1wAB0BASEhQ/2QAJQABQ3JlYXRlZCBieSBPcGVuSlBFRyB2ZXJzaW9uIDIuNS40/5AACgAAAAAAmAAB/5PfgKgH0o91SMZ8hdjnzutz07obpQM5C7TfgKgkOryx7Ib4PtRBamp+Y6EQuscBW7PfgLAi5TKtMVN7+V0mHh+6Svrk1gqMDJVXx9oHPwBYfaBALlmLHJR//38aa8faDT8AWPwBACPQthFUHxrgSzHwGMHcX8faCx9oJH4AgCFWtkIrFdNS8BaeM7//2Q=="
const Jp2Rgba8  = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAABPanAyaAAAABZpaGRyAAAAAwAAAAcABAcHAAAAAAAPY29scgEAAAAAABAAAAAiY2RlZgAEAAAAAAABAAEAAAACAAIAAAADAAMAAQAAAAAAv2pwMmP/T/9RADIAAAAAAAcAAAADAAAAAAAAAAAAAAAHAAAAAwAAAAAAAAAAAAQHAQEHAQEHAQEHAQH/UgAMAAAAAQABBAQAAf9cAAdAQEhIUP9kACUAAUNyZWF0ZWQgYnkgT3BlbkpQRUcgdmVyc2lvbiAyLjUuNP+QAAoAAAAAAEEAAf+T34BIB6r9ZefLQhOvz7QkB6t/EpKwzWg/z7QkF/8nSoYLYdDHz7QgE8V4RH8pOxiAgICA/9k="
const Jp2Gray16 = "/0//UQApAAAAAAAFAAAAAwAAAAAAAAAAAAAABQAAAAMAAAAAAAAAAAABDwEB/1IADAAAAAEAAQQEAAH/XAAHQICIiJD/ZAAlAAFDcmVhdGVkIGJ5IE9wZW5KUEVHIHZlcnNpb24gMi41LjT/kAAKAAAAAAAgAAH/k9/4kGgHzBmJi8vSNqpZ+s1tgP/Z"

#test
{
    Swag.require(Image.canLoad("photo.JP2") and Image.canLoad("raw.J2C"))
    var error: Swag.Error
    discard catch Image.decode("invalid.jp2", "invalid") into error
    Swag.require(error.value() is InvalidFormatError)
    let bytes = expect Base64.decode(Jp2Rgb8)
    discard catch Image.decode("limited.jp2", bytes.toSlice(), {maxInputBytes: 32}) into error
    Swag.require(error.value() is UnsupportedFormatError)
}

#test
{
    let bytes = expect Base64.decode(Jp2Rgb8)
    let probe = expect Image.decode("geometry.jp2", bytes.toSlice(), {decodePixels: false})
    Swag.require(probe.width == 19 and probe.height == 3 and probe.pixelFormat == .RGB8)
    Swag.require(probe.pixels.count == 0)
    let image = expect Image.decode("photo.jp2", bytes.toSlice())
    for y in 3
    {
        for x in 19
        {
            let value = x * 13 + y * 19
            let at    = (2 - y) * 57 + x * 3
            Swag.require(image.pixels[at] == cast(u8, value & 255))
            Swag.require(image.pixels[at + 1] == cast(u8, (value + 43) & 255))
            Swag.require(image.pixels[at + 2] == cast(u8, (value + 79) & 255))
        }
    }

    var error: Swag.Error
    discard catch Image.decode("limited.jp2", bytes.toSlice(), {maxPixels: 56}) into error
    Swag.require(error.value() is UnsupportedFormatError)
    discard catch Image.decode("truncated.jp2", bytes.toSlice()[until 40]) into error
    Swag.require(error.value() is InvalidFormatError)
}

#test
{
    let rgbaBytes = expect Base64.decode(Jp2Rgba8)
    let rgba      = expect Image.decode("photo.jp2", rgbaBytes.toSlice())
    Swag.require(rgba.pixelFormat == .RGBA8 and rgba.width == 7 and rgba.height == 3)
    Swag.require(rgba.pixels[0] == 38 and
                 rgba.pixels[1] == 81 and
                 rgba.pixels[2] == 117 and
                 rgba.pixels[3] == 150)
    let grayBytes = expect Base64.decode(Jp2Gray16)
    let gray      = expect Image.decode("raw.j2k", grayBytes.toSlice())
    Swag.require(gray.pixelFormat == .Gray16 and gray.width == 5 and gray.height == 3)
    let samples = cast([*] const u16, gray.pixels.storage())
    Swag.require(samples[0] == 38 * 557 and samples[14] == 52 * 557)
}

// A two-layer, tiled 9/7 codestream with a nonzero canvas origin and an ICT.
#test
{
    const Encoded  = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAAAtanAyaAAAABZpaGRyAAAADQAAABEAAwcHAAAAAAAPY29scgEAAAAAABAAAAK9anAyY/9P/1EALwAAAAAAFAAAABIAAAADAAAABQAAAAkAAAAHAAAAAQAAAAMAAwcBAQcBAQcBAf9SAA4BAgACAQEAAAAAIjP/XAALQkgkV9NX01di/2QAJQABQ3JlYXRlZCBieSBPcGVuSlBFRyB2ZXJzaW9uIDIuNS40/5AACgAAAAAARAAB/5POCAgrgICAgICAgICAgIDOCAXpgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgID/kAAKAAEAAABEAAH/k4CAgICAgICAxwQI/oCAgICAgICAgMcEAgqAgICAgICAgICAgICAgICAgICAgICAgICAgICAgP+QAAoAAgAAAEAAAf+TwfSCAAQPoBwQBn/B9IIACF+AwfSCAAR/gMPpBARPoBwIAcH0ggAHI6AOBAGAwPmAgAL/kAAKAAMAAABCAAH/k4CAxhgKe12AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgID/kAAKAAQAAABUAAH/k4DMMBQYuoDODA4+J4CAyMABda6AgICAzDAM/oWAgICAgMwgDLyAgICAgM4IBDiAgICAgICAgICAgICAgICAgICAgICAgID/kAAKAAUAAAA/AAH/k8fAHBwQBHEuBEjwIBzD4A4IgAsDOwgzvhBAKoCAw+kEBz+AgMD5gQAAf4DA+YEACH//kAAKAAYAAAA/AAH/k8HBAAIagMHBAAjagMEQCCiAofYBAAVnwfSCAARzoPpAgAPB9IEAB6D6QIAAwHxgQAb/kAAKAAcAAAA/AAH/k8GECEv0EKqAwPmBgANyV8OCAAKcgMOCAAxN/SBgfMCADQa/wRALUoDDgoHzAQL0CYD/kAAKAAgAAAAhAAH/k8D5gIAIgMD5gQAEf4DA+YCAB4D/2Q=="
    const Expected = "capycqtxdbBterZqg7Rvir51kkJ4nUV6oEl6pk98qFR9rVl/vlt8x1x9TGR3T2WSaXeDgH6KgH6KgH6LgH6LgH+FgIB/gIB+cnyLkGeLwEmM9DKN/yaM/y+E9EV/rHWGd5iNTGZ2gIpNgIpNgItIgItKgIVmgH+DgH6JjKFMratK2K9H3pdD33VF/05k/y59qS5fVzVBUF1sgJQbgJQbgJYRgJUVgIpNgH+GgHyTrssUzvUO7f8Iw/8CoNoK5YNQ/yuHrABERQABVVJbgIF8gIF8gIF8gIF8gIB+gICAgICBuMZmwtldze9YxvZmwu585r+f/4q3yGuTlV5wUk5UgG3jgG3jgGvsgGzpgHaygIF6gIRutLO8rKq2qqi2y8jV6+nz6O3w3uvn5O7q6u/uUj67gHHNgHHNgHDUgHDRgHmmgIF8gINykY+em5irrKi/u7bLysbX1d7i3vPr6fjy7/f1ur6ogHmmgHmmgHiqgHiogHyTgIB+gIF5dHR0kZGRtLS0rq6uqKioxsbG5eXl5+fn4uLisbSiLy8vMzMzQUFBVVVVbm5ugoKCiIiIgICAgICAgICAfHx6fX18lpWdsq/AwL3OxsPTuKmSKysrLy8vPDw8UFBQa2trg4ODiYmJgICAgICAgICAfHx8fn59lJSWrayxubi+vr3CsqKDGBgYHBwcKSkpPT09YmJihISEjIyMgICAgICAgICAfn6Bf36BiY13lZxvm6N0naR5r5l1BgYGCgoKFRUVKioqWVlZhYWFj4+PgICAgICAgICAgH+HgH+Ff4ZZfo0tfY0qfYswrJFlAgICBgYGEBAQJSUlV1dXhYWFkJCQgICAgICAgICAgX+IgH+FfYVSeIoedogZdYYgpolc"
    let bytes  = expect Base64.decode(Encoded)
    let oracle = expect Base64.decode(Expected)
    let image  = expect Image.decode("tiled.jp2", bytes.toSlice())
    Swag.require(image.width == 17 and image.height == 13 and image.pixelFormat == .RGB8)
    Swag.require(image.pixels.count == oracle.count)
    for index in oracle.count
    {
        let difference = cast(s32, image.pixels[index]) - cast(s32, oracle[index])
        Swag.require(Math.abs(difference) <= 1)
    }
}

#test
{
    let path = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("pixel-jpeg2000-preview-%.jp2", Guid128.random()))
    defer discard catch File.delete(path)
    let bytes = expect Base64.decode(Jp2Rgb8)
    discard expect File.writeAllBytes(path, bytes.toSlice())
    let preview = expect Jp2.loadPreview(path, 12, {maxPixels: 20})
    Swag.require(preview.width == 10 and preview.height == 2 and preview.pixelFormat == .RGB8)
    Swag.require(preview.pixels.count == 60)
    let probe = expect Jp2.loadPreview(path, 12, {decodePixels: false})
    Swag.require(probe.width == 10 and probe.height == 2 and probe.pixels.isEmpty())
    var error: Swag.Error
    discard catch Jp2.loadPreview(path, 19) into error
    Swag.require(error.value() is UnsupportedFormatError)
}

#test
{
    // Spatial packet orders use the absolute reference grid for unaligned tiles.
    const Pcrl = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAAAtanAyaAAAABZpaGRyAAAADQAAABEAAwcHAAAAAAAPY29scgEAAAAAABAAAAU/anAyY/9P/1EALwAAAAAAFAAAABIAAAADAAAABQAAAAkAAAAHAAAAAQAAAAMAAwcBAQcBAQcBAf9SAA4BAwABAQEAAAABIjP/XAAHQEBISFD/ZAAlAAFDcmVhdGVkIGJ5IE9wZW5KUEVHIHZlcnNpb24gMi41LjT/kAAKAAAAAADYAAH/k8+0DAgnz8D5AUHzhIARAAe/Bqw4fwHXwfICC8PAfCDA+QEAAwZ/wPhCCe/AfCDA+QEABwPvz7QIByPA+QDB84OAEIAEB1h/AcPnBAXfwHwgwPkBAAgGf8HyAgA/wHwgwPkBAAQFH8+0DAX9v8D5AUHzgoAQgAenAmQBx9QGA01vwHwgwPkBAAMB38PnCAgW/3/AfCDA+QGABwj9f8PnBAg/wPkBQfOCgBCABD8EPwPB8gEEwHwgwPkAgAgBwfIBBcB8IMD5AQAEBX//kAAKAAEAAAC9AAH/k8fUCAhLvr+g+cLACIAGtloMfwHXx9QICScBf6B8gIAGm8fUCA0A6X+gfIDAA/8TwfICCkmg+cJACEAGrDh/Ac+0DAlHP6B8gIAGf8fUBgIKf6B8gIAD78PnCA1lRz/AEMHzg4AQgAECoJsBw+cGDeivoHyAgAI3wfIDDMZ/oHyAwAk+P8fUBgIKp8AQwfOCgBCAAwJkA8fUBgjbv6B8gIAB38PnBgIKn6B8gMAI/X//kAAKAAIAAABJAAH/k8PqAoPqAwLfB1h/z8AKB84IBacGf8faBQPnBAAHBR/PwAoPqAgErwRfx9oFA+cCCWsBx9oDA+cEBAV//5AACgADAAAAxgAB/5PH1AwGs3TlO9fA+QJD6gWAEQAJXY/vC2pC7M8CLt+AOBQk7SQ+2PrAfCFPwAwCmwtqb8+0HAvocEAmKhfAfCEACV3H1AgLKPlPwPkBw+oDgBCAAqCfC4/vAd+AKA3Sss8PwHwhT8AICO8Ll8+0EA3/Nh/AfCEAAq/D5wQLB8D5AQAHp9+AGAkvt8B8IIADz7QMCHgfwHwggAfH1AQDP8D5AQAEP9+AEAa/wHwggAjPtAgFy8B8IIAE/5AACgAEAAABLwAB/5PPtCQX20nhPqnovlfD6gePtCYPqCQbJARuF647Gpt8FkcX1inODHoeUzIqIIt//xhgFN1d514q550KVvx/x9oPPwB4/AGAGhXwOyf/fxK1yyS9DwUMNqD0/3/PtCgONAzNlSr+/VKOx9oLPwBo/AFAGhoTs1cZ+eLODL8TQvjCpc+0HAF1+nlW0crB84OPtBofaCALookSnTEYuSUMFFbnx9QODBxz4mIJf8PqA5+ANH4AQAqrPww8/0R8hwuX34BADP4l4Kr9kRvPwBL8wSPwAw2ErH8RuLdYDOhHz7QQDgTs78PqBAX/i3/fgCgNZTqHF8faBgGEL/8YIAzomx/H2gYBhC/PtAwMLr/A+QCACcfUBgJJ34DfgBgC5D/H2gIH/5AACgAFAAAAQgAB/5PfmCx+AIAEcMO1fwPedw/fmCz8wMALANK43wg2r8PqBAAOESFzx9oECC/H2gQET8faBAXj/5AACgAGAAAATgAB/5PH2gcD5wYKw1cH1j/fmCQHyAgL3bq/BD/PwA4D5AIIRkgHw+oCj8AIAH8Ji8/ACn5gQAbfAIfH2gV+wEAHIwS3/5AACgAHAAAAQgAB/5PH2gkAIQhMQkMBz8AUAfrqlH/fmCAChmF6x9oHB9QCC/5fCc/ADAM6nd+YJPzAQALxJD8H/5AACgAIAAAAHQAB/5PH4AQGy8fgBAJ/x+AECXv/2Q=="
    const Cprl = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAAAtanAyaAAAABZpaGRyAAAADQAAABEAAwcHAAAAAAAPY29scgEAAAAAABAAAAU/anAyY/9P/1EALwAAAAAAFAAAABIAAAADAAAABQAAAAkAAAAHAAAAAQAAAAMAAwcBAQcBAQcBAf9SAA4BBAABAQEAAAABIjP/XAAHQEBISFD/ZAAlAAFDcmVhdGVkIGJ5IE9wZW5KUEVHIHZlcnNpb24gMi41LjT/kAAKAAAAAADYAAH/k8+0DAgnz8D5AUHzhIARAAe/Bqw4fwHXz7QIByPA+QDB84OAEIAEB1h/Ac+0DAX9v8D5AUHzgoAQgAenAmQBw+cECD/A+QFB84KAEIAEPwQ/A8HyAgvDwHwgwPkBAAMGf8PnBAXfwHwgwPkBAAgGf8fUBgNNb8B8IMD5AQADAd/B8gEEwHwgwPkAgAgBwPhCCe/AfCDA+QEABwPvwfICAD/AfCDA+QEABAUfw+cICBb/f8B8IMD5AYAHCP1/wfIBBcB8IMD5AQAEBX//kAAKAAEAAAC9AAH/k8fUCAhLvr+g+cLACIAGtloMfwHXwfICCkmg+cJACEAGrDh/AcPnCA1lRz/AEMHzg4AQgAECoJsBx9QGAgqnwBDB84KAEIADAmQDx9QICScBf6B8gIAGm8+0DAlHP6B8gIAGf8PnBg3or6B8gIACN8fUBgjbv6B8gIAB38fUCA0A6X+gfIDAA/8Tx9QGAgp/oHyAgAPvwfIDDMZ/oHyAwAk+P8PnBgIKn6B8gMAI/X//kAAKAAIAAABJAAH/k8PqAoPqAwLfB1h/z8AKD6gIBK8EX8/ACgfOCAWnBn/H2gUD5wIJawHH2gUD5wQABwUfx9oDA+cEBAV//5AACgADAAAAxgAB/5PH1AwGs3TlO9fA+QJD6gWAEQAJXY/vC2pC7M8CLsfUCAso+U/A+QHD6gOAEIACoJ8Lj+8Bw+cECwfA+QEAB6fH1AQDP8D5AQAEP9+AOBQk7SQ+2PrAfCFPwAwCmwtqb9+AKA3Sss8PwHwhT8AICO8Ll9+AGAkvt8B8IIAD34AQBr/AfCCACM+0HAvocEAmKhfAfCEACV3PtBAN/zYfwHwhAAKvz7QMCHgfwHwggAfPtAgFy8B8IIAE/5AACgAEAAABLwAB/5PPtCQX20nhPqnovlfD6gePtCYPqCQbJARuF647Gpt8FkcX1inODHoeUzIqIIt/z7QcAXX6eVbRysHzg4+0Gh9oIAuiiRKdMRi5JQwUVufPtBAOBOzvw+oEBf+Lf8+0DAwuv8D5AIAJ/xhgFN1d514q550KVvx/x9oPPwB4/AGAGhXwOyf/fxK1yyS9DwUMNqD0/3/H1A4MHHPiYgl/w+oDn4A0fgBACqs/DDz/RHyHC5ffgCgNZTqHF8faBgGEL8fUBgJJ34DPtCgONAzNlSr+/VKOx9oLPwBo/AFAGhoTs1cZ+eLODL8TQvjCpd+AQAz+JeCq/ZEbz8AS/MEj8AMNhKx/Ebi3WAzoR/8YIAzomx/H2gYBhC/fgBgC5D/H2gIH/5AACgAFAAAAQgAB/5PfmCx+AIAEcMO1fwPedw/H2gQIL9+YLPzAwAsA0rjfCDavx9oEBE/D6gQADhEhc8faBAXj/5AACgAGAAAATgAB/5PH2gcD5wYKw1cH1j/D6gKPwAgAfwmL35gkB8gIC926vwQ/z8AKfmBABt8Ah8/ADgPkAghGSAfH2gV+wEAHIwS3/5AACgAHAAAAQgAB/5PH2gkAIQhMQkMBx9oHB9QCC/5fCc/AFAH66pR/z8AMAzqd35ggAoZhet+YJPzAQALxJD8H/5AACgAIAAAAHQAB/5PH4AQGy8fgBAJ/x+AECXv/2Q=="
    for encoded in [Pcrl, Cprl]
    {
        let bytes = expect Base64.decode(encoded)
        let image = expect Image.decode("spatial.jp2", bytes.toSlice())
        Swag.require(image.width == 17 and image.height == 13 and image.pixelFormat == .RGB8)
        for y in 13
        {
            for x in 17
            {
                let at = (12 - y) * 51 + x * 3
                Swag.require(image.pixels[at] == cast(u8, (x * 13 + y * 7) & 255))
                Swag.require(image.pixels[at + 1] == cast(u8, (x * 9 + y * 17) & 255))
                Swag.require(image.pixels[at + 2] == cast(u8, (x * 3 + y * 29) & 255))
            }
        }
    }
}

#test
{
    // Each tile has two resolution parts and the part headers include packet lengths.
    const Encoded         = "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"
    const FinalPartOffset = 2595
    var bytes = expect Base64.decode(Encoded)
    let image = expect Image.decode("multipart.j2k", bytes.toSlice())
    Swag.require(image.width == 17 and image.height == 13 and image.pixelFormat == .RGB8)
    for y in 13
    {
        for x in 17
        {
            let at = (12 - y) * 51 + x * 3
            Swag.require(image.pixels[at] == cast(u8, (x * 13 + y * 7) & 255))
            Swag.require(image.pixels[at + 1] == cast(u8, (x * 9 + y * 17) & 255))
            Swag.require(image.pixels[at + 2] == cast(u8, (x * 3 + y * 29) & 255))
        }
    }

    // Psot zero is legal only for the last part.
    for offset in 4
    {
        bytes[FinalPartOffset + 6 + offset] = 0
    }

    let finalOpen = expect Image.decode("multipart.j2k", bytes.toSlice())
    Swag.require(Slice.equals(image.pixels.toSlice(), finalOpen.pixels.toSlice()))
    bytes[FinalPartOffset + 10] = 0
    var error: Swag.Error
    discard catch Image.decode("duplicate-part.j2k", bytes.toSlice()) into error
    Swag.require(error.value() is InvalidFormatError)
}

#test
{
    // One component uses a four-plane maximum shift.
    const Encoded = "/0//UQAvAAAAAAAUAAAAEgAAAAMAAAAFAAAACQAAAAcAAAABAAAAAwADBwEBBwEBBwEB/1IADAABAAEBAQAAAAH/XAAHQEBISFD/XgAFAAAE/2QAJQABQ3JlYXRlZCBieSBPcGVuSlBFRyB2ZXJzaW9uIDIuNS4z/5AACgAAAAAAugAB/5Pn7QP9oF+0DnzggAgnzwcjBf2/CD/ifICvnBfqA58gEAvDBd8DTW8E4T4Qr5AX5wl8gEAJ7wA/CBb/fwXgfkBfkA/kBfkBYPzhPzg/zgvzgsAMWHDhB78EB6cEPwasOH8HWH8CZAQ/AdcBAQPgPwg/hB/CD+EHA/IC/IC/IC/IBAMIAwgGfwZ/Ad8B4D8IP4Qfwg/hBwPyAvyAvyA/yAgHBAcEA+8FHwj9fwV//5AACgABAAAApwAB/5Pj9QJPkBXzhP1AYAhLvr8KSQ1lRz8CCqfl9QJ+0Dnzg76gMAknAX8JRz8N6K8I27/j9QJ+oDnyA75wYA0A6X8CCn8Mxn8CCp/IAw4cH5wv5wn5wf5wWAGLDhwgAQMGtloMfwasOH8CoJsCZAHXAQEDsD8gL8gL8gL8gIAGmwZ/AjcB37A/ID/IC/ID/IDAA/8TA+8JPj8I/X//kAAKAAIAAABHAAH/k+T6gL+AFg/UB/qAgALfBK8HWH8EX+fwAr7QLA/OC/OBBacJawZ/AeP2gX7QHA/OC/OCAAcEBR8Ff/+QAAoAAwAAALEAAf+T4/UDfqBL5wX6gIAGs3TlO9cLKPlPCwcDP+/gD/wBf4Af8AIUJO0kPtj6DdKyzw8JL7cGv+ftB/2gn7QP9oEAC+hwQCYqFw3/Nh8IeB8Fy+B+QJ+QH+QF+QFh+oF/UB4AYsIJXY/vAqCfB6cEPwtqQuzPC4/vAi4B4D8IX4Qvwg/hBz+AH/ACAAKbCO8DCAtqbwuX4D8IX4Qvwg/hBAldAq8HBP+QAAoABAAAASUAAf+T5+0J/aD/Wgn7QMAX20nhPqnovlcBdfp5VtHKDgTs7wwuv/9mGR9QPfgCx9QGFN1d514q550KVvx/DBxz4mIJfw1lOocXAknf8+0KvwCP5gl+AGAONAzNlSr+/VKODP4l4Kr9kRsM6JsfAuQ/4fqB75wf6gSfIBx+0J/aDYX1BP7QQBskBG4XrjsLookF/4t/CRqbfBZHF9YpzhKdMRi5JQx6HlMyKiCLfwwUVufj9oPfUB/tA2fwB/4A2P4A38AIGhXwOyf/fwqrPwGELxK1yyS9DwUMPP9EfIcMNqD0/38Ll+X2gv8AJfaB32gOvwBv5gmP4Av8AMAaGhOzVw2ErH8BhC8HGfnizgy/Ebi3WBNC+MKlDOhH/5AACgAFAAAAQQAB/5Pv5gs+0Cj8AQAEcMO1fwgvA953D+/mCz7QKfmBgAsA0rjfBE8INq/i+oE/aBAOESFzBeP/kAAKAAYAAABOAAH/k+P2gd9QFiPnB/wAgArDVwB/B9Y/CYvv5gl+AFkHyAv5gQAL3bq/Bt8EPwCH5/ADvtAtA+QD/YCACEZIByMHBLf/kAAKAAcAAABCAAH/k+P2gn7QPBBD+oBACExCQwv+XwEJ5/AF/gBgAfrqlH8DOp3v5gn8wSn8wEAChmF6AvEkPwf/kAAKAAgAAAAdAAH/k8fgBAbLx+AEAn/H4AQJe//Z"
    let bytes = expect Base64.decode(Encoded)
    let image = expect Image.decode("roi.j2k", bytes.toSlice())
    Swag.require(image.width == 17 and image.height == 13 and image.pixelFormat == .RGB8)
    for y in 13
    {
        for x in 17
        {
            let at = (12 - y) * 51 + x * 3
            Swag.require(image.pixels[at] == cast(u8, (x * 13 + y * 7) & 255))
            Swag.require(image.pixels[at + 1] == cast(u8, (x * 9 + y * 17) & 255))
            Swag.require(image.pixels[at + 2] == cast(u8, (x * 3 + y * 29) & 255))
        }
    }
}
