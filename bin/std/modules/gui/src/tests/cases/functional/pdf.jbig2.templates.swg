#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// PDF.js bitmap-template1, bitmap-template2 and bitmap-template3 contain the same samples.
#test
{
    const Streams: [3] string =
        [
            "AAAAADAAAQAAABMAAAGPAAABkAAAAAAAAAAAAQAAAAAAAScAAQAAAO0AAAGPAAABkAAAAAAAAAAAAAID/6v2Wy93e5f5Hcezm61sSO1fpf+KbV46i/UjSyp9d4tNAyb49kLkcxATfxuiPCK/5iyyJLgVxeZXipBMC5egE8cVqcKikrAEyMKjTz9Yn+YBeLBUkzrGx1DEBu7Fn2uqg0Uv1vsT6Wu+D95sqjZqotJt84CnpW5GzSAtv15Zurild4K0vOqqfDrFMP8Eg0/0r+DlSoiORJADRDdstS8QrHvKje+7EG+vn6ih4ehNbmSGQcQDMsXCjbJvupvZnSpeswkSEnwHCoG4rzn4RfBn2Q+iM+ZWCDjB/6w=",
            "AAAAADAAAQAAABMAAAGPAAABkAAAAAAAAAAAAQAAAAAAAScAAQAAAPAAAAGPAAABkAAAAAAAAAAAAAQC/6v2Wy7nqwT+U4rB39x5Qcyj1gtujqzHGY4EyAJpNdTW0Sfy5fYrwloaMsHsvcbQyjW7CuXavNmmZPYE+qeRfYoNGaYpZMEI1C4QUvf/OYR2EObn1O1mMho+UZtnGMXi47FyKvr9tAJkqklyN3USaywJtIoD7ORpOQLU3hU4uFz5IgKoWnldbph7RI5OMd/3J+E7jooE7xVlqQhVzcBLRLt0xi06a2Xzi9xK36wCXQEm2xHXwGjiklgQ9qTDNsZxmxgJMDw4p2d0UWQzgkY4XEFiTEueLzZLqfZ//6w=",
            "AAAAADAAAQAAABMAAAGPAAABkAAAAAAAAAAAAQAAAAAAAScAAQAAAP8AAAGPAAABkAAAAAAAAAAAAAYC/6v2Wy+/05oE10p88+E8kp8owew+8w4yxCzhZlnq61T+tU1+NMxTVg8wijO4Vah7l+Vc3BUbJJbyJTybAo8rzSn9sNL4hXJpwoQVyySOErbSmaCZr1OnSvIvAfcKu9ZYZRtsNkc12nevOIvGIQlN3NgRVK3/BLFdbewiRldSEOKlpxwubvOc5udQEynr2+2BGDbsLG603gx5v/97APKEuf1P/QgNWQhhGSGDazRnIHjPnCk9cXGeHXIeyhymA7qQkfgIpOu/3eg/avB6GKilyJeCZJhnvY80TJ7JOoNPHfxkNqFR5Wix7GcP/6w="]
    const Dictionary = "/Type /XObject /Subtype /Image /ColorSpace /DeviceGray /Width 399 /Height 400 /BitsPerComponent 1 /Filter /JBIG2Decode"
    const Resources  = "/XObject << /Im 5 0 R >>"
    const Content    = "q 399 0 0 400 0 0 cm /Im Do Q"
    for encoded in Streams
    {
        let samples = expect Base64.decode(encoded)
        var extra: Array!{u8}
        addStreamObject(ref extra, 5, Dictionary, samples.toSlice())
        let bytes    = singlePagePdf(Resources, cast([..] const u8, Content), extra.toSlice(), "[0 0 399 400]")
        let document = expect Document.decode(bytes.toSlice())
        let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
        Swag.require(image.width == 399 and image.height == 400 and image.pixelFormat == .Gray8)
        Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == 0x5B71_4D6C)
    }
}
