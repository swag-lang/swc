#global #[Swag.StrictSafety]
#global private

using Swag, Core, Core.Errors

// Libjxl encoded these pictures from the patterns that the tests describe.

func load(encoded: string, width, height: s32, format: PixelFormat)->Image
{
    let bytes = expect Base64.decode(encoded)
    var image = expect Image.decode("picture.jxl", bytes.toSlice())
    Swag.require(image.width == width and image.height == height and image.pixelFormat == format)
    return #move image
}

const WideFloats  = "AAAADEpYTCANCocKAAAAFGZ0eXBqeGwgAAAAAGp4bCAAAAAJanhsbAoAAAW4anhsY/8KA8kBFC0CCAABAIkGSzhB9TJ1fBQOvl9BIkApTYIE4L9hDLYQiEGNbIyMwQ0Xgw0WL47BNMbgUAwGGIMFYzAEupERjpExeGWMMSoGs8QYG4O9ibWLmecTAKDhBwAA/P////////2P////ff///x8AALL1fE4bXNFY0fSpyz2haIRRpnXAdEUjga9odDQSFI051SIiaR/D81iZIX2fRhEa+AMlAUcobOERMNJBxqxoikYwH9jR1hZeagmsCQsSTXN8YU/7N1u08oQsSFirCzBN2NGeOKKV+UDCRvsKXQV6Y6+Nr5JD1gJZ7+GUjr/ywE5bjPy0iAbiFzFF2Y+tD1QbFpkM9IHGpYB9MB87KUBbFtkM1H7nrOF/VB8bGzvmTZsW2Qxk0zA2BINCH1ubSiLc3BbZDCScETLFfUxfe9wh1hbZDGTZ4IPEcEZfO9wGUyyyGcgz4/pMqpS+9txYZLtFM5BrheaRfe38wLgTET2lk0KxisQF75kOk31tbRGRtohIOzFORKQtIuIWEXFfSouIuEVE3CIibu52HXQvoAEAAOh3cmZmzMzyi2UnZ2bGzIzdM79YZmbMzNg984tlZsbMjN0zv1hmZszMyD3zi2Vmxsxs3DO/WGZmzMyKvfOLZWbGzAyYhhWNFY0VjRWNFY0VjRWNFY0VjRWNFc1tjRWNFY0VjRWNFY0VbR+EFY0VjRWNFY0VjRWNFY0VjRXt85IVjRWNFY0VjRWNFY0VzSKLFY0VjRWNFY0VjRWNFY0VjRXNaZwVjRWNFY0VjRWNFQ2MnxWNFY0VjRWNFY0VjRVtnJMVjRWNFY0VjRWNFY0VjRWNFQ07lhWNFY0VjRWNFY0VDUePFY0VjRWNFY0VjRWNFY0VjRWNFY2whxWNFY0VjRWNFY0VLSOMFY0VjRWNFY0VjRWNFY0VTXqMFY0VjRWNFY0VjRWNFY0VDQyBFY0VjRWNFY0VLe2MFY0VjRWNFY0VjRWNFY0VjRWNFQ1ggRWNFY0VjRWNFY0VjRVtfZsVjRWNFY0VjRWNFY0VjRWNFS1QkhWNFY0VjRWNFY0VDcOIFY0VjRWNFY0VjRWNFS0cnxWNFY0VjRWNFY0VjRWNFY0VbWacFY0VjRWNFY0VjRVNWZUVjRWNFY0VjRWNFY0VjRWNFY0V7X6DFY0VjRWNFY0VjRWNOZIVjRWNFY0VjRWNFY0VjRUNN5IVjRWNFY0VjRWNFY0VjRXN1YoVjRWNFY0VjRWNFc3jFQAAoB2mdpja47VP+g5TO0zt8donfYepHab2eO2TvsPUDlN/vPZJ32Fqh6nv3vuk7zD14a/D1H3Sd5i68dFh6j7pO0wdeOEwNSsaKxorGisaKxorGisaKxorWmwqKxorGisaKxorGisaK9pdDisaKxorGisaKxorGisaKxor2toUKxorGisaKxorGisabwIrGisaKxorGisaKxorGisaKxor2lAXKxorGisaKxorGitachgrGisaKxorGisaKxorGiuamzwrGisaKxorGisaKxorGivachUrGisaKxorGisakisrGisaKxorGisaKxorGisaKxorWuA5KxorGisaKxorGisaK9p/FisaKxorGisaKxorGisaKxorWrskKxorGisaKxorGiua3S4rGisaKxorGisaKxorWuYJKxorGisaKxorGisaKxorGitamjgrGisaKxorGisaKxqPMisaKxorGisaKxorGisaKxorGisaaTErGisaKxorGitaBykrGisaKxorGisaKxorGisaK9pWNCsaKxorGisaKxorGisaK1owJSsaKxorGisaK9oxPisaKxorGisaKxorGisaKxorGiuaPA4rGisaKxorGisaKxorWvA5KxorGisaKxorGisaKxorGivazygrGisaKxorGisaKxoYESsaKxorGisaKxorGisaKxo="
const FloatColors = "AAAADEpYTCANCocKAAAAFGZ0eXBqeGwgAAAAAGp4bCAAAAAJanhsbAoAAAJpanhsY/8KA8kBFC0CCAABAEwJy9EBMpU1XCZ/JpPNpVF8no1io1AoHBwUCoUiQAEIAA2jA/DnGMyiGKMRg6+zwjbGGElbjsFOEYaN0eEBMRiIwQqMwfTG4BGNwZXl0EpAA/z//wf+///9W4MAAFD1/z8R/P///WVmZgMJ8Jskfnq8dPvFlhQAABAAAAAAasB9+9AioUO0SOQ7BP////2oxvv6hRYxHgAAABAuRBW1d1UVq2FUuqAVX82f9mnsN/qUNRxaxPwLLWI8AAAAIL/sBaTT+TuADxqGuLpnmZkt3uqy9y7chFtJD31okdANICBaJPJmZmZVBD+SfTwTkf1/7aKWmZkN5mhlkJSzM6jnb5/semiR0AEAAP765dIv33f05Ho9iRdTSQEAAAEAAAAgPKuLV/K20SKxsrsWb+G4iEf5CQQyJ54QXAqy9hppgbua5UOj/jYje8ax02+bs4dz2VrN6qajG/9D3hDDSIVi2NJH1De3Rw5eK71LQMpll7kMk5T+0GIwP5jG9IjzBQ+3Y5czzHqEra9/AAAowu7y8LHAa/2Ko6Vla39foy8DTJm0T95GSiCp+IlE4Nup/6HPshDW1RPYPw8ON+EO9vzecT5RSHXrnPevb7aJkmPxulMLrR2abldntfzXx4iyRzihs0On1+9OdC0IvA9lFEfM/4g1dcZFz4kdY15L9KZz7Od8go6wIz/zrDCzETIZ1Px/0dvx4+nblh4rvmWMJjIznvawIjLqfGi6ucyyaUmcqXYdLLlKdm39peo0rwVxBxVjHm/haYXBrU8Q5KFFQodokciDIPTdBQ=="

// The first samples are an undefined value, both infinities, minus zero, the smallest subnormal and
// the largest negative value. The other samples use every bit of their mantissa.
#test
{
    const Special: [6] u32 = [0x7FC0_0000, 0x7F80_0000, 0xFF80_0000, 0x8000_0000, 1, 0xFF7F_FFFF]
    let image  = load(WideFloats, 24, 16, .RGBF32)
    let raster = pixelValues!{u32}(image.pixels.toSlice())
    for y in 16_u32
    {
        for x in 24_u32
        {
            for c in 3_u32
            {
                let sample = raster[((15 - y) * 24 + x) * 3 + c]
                let stored = 0x3E80_0000 + x * 0x12345 + y * 0x23456 + c * 0x54321 * (x % 3)
                Swag.require(sample == (not y and not c and x < Special.count ? Special[x] : stored))
            }
        }
    }
}

// A palette holds the bits of its colors.
#test
{
    const Colors: [7] u32 = [0xBF00_0000, 0x3F80_0000, 0x4228_0000, 1, 0x7F80_0000, 0x3DCC_CCCD, 0xC2F6_E979]
    let image  = load(FloatColors, 24, 16, .RGBF32)
    let raster = pixelValues!{u32}(image.pixels.toSlice())
    for y in 16_u32
    {
        for x in 24_u32
        {
            let index = (y * 3 + x) % 7
            let pixel = raster[((15 - y) * 24 + x) * 3 until raster.count]
            Swag.require(pixel[0] == Colors[index] and pixel[2] == Colors[index])
            Swag.require(pixel[1] == Colors[(index + 2) % 7])
        }
    }
}

const Pq          = "/wpYMAEE5NEjDgcAAACACAABAFAFSxIJEhg4BMEkBQXywRgVFRUjGRlZRLWyS7ulkQ+VzUZFkjHGZC8yqahkdbEHYHMk/cWZJK1qeqvNXnrAEWQaZp1swTMNME3F6RcNI2SCxFUEx6xceERnVkJ72uR1ocmSKkqYXOXuPZg8SRfVu8eAouK7vqI3+RjC1GVk8MV3zJ1ezWmIu0bGzjZqnXczsIaQy17/mrEy86pXc0LirJIh1BBa5l6jnGJIsaQd4o4pAas5BRGZopBAMCdvbzkXcxI3ZGOr8AJ6ugqrcg+cLCoZlZ/oyZLj0IeU4Dbr89k8eHK0erHLkRF9zq6c/HkA7VJpTZ9hoGcxKaf/pVH99EbGx5OfXpHwk/S0Qho1SeWv3bwOFB80WLG3iazh56oHlUZ0ExIp06EpdOPRph2Ldp/2zeBM3VS/8EdpdiUTWfMG1WZubmj740uD+tebNwwUTPJsf9BE4Q=="
const Hlg         = "/wpYMAEE5BkI9BgAAAAAAggAAQBQBUsSCRIYOATBJAUF8sEYFRUVIxkZWUS1sku7pZEPlc1GRZIxxmQvMqmoZHWxB2BzJP3FmSStanqrzV56wBFkGmadbMEzDTBNxekXDSNkgsRVBMesXHhEZ1ZCe9rkdaHJkipKmFzl7j2YPEkX1bvHgKLiu76iN/kYwtRlZPDFd8ydXs1piLtGxs42ap13M7CGkMte/5qxMvOqV3NC4qySIdQQWuZeo5xiSLGkHeKOKQGrOQURmaKQQDAnb285F3MSN2Rjq/ACeroKq3IPnCwqGZWf6MmS49CHlOA26/PZPHhytHqxy5ERfc6unPx5AO1SaU2fYaBnMSmn/6VR/fRGxseTn16R8JP0tEIaNUnlr928DhQfNFixt4ms4eeqB5VGdBMSKdOhKXTj0aYdi3af9s3gTN1Uv/BHaXYlE1nzBtVmbm5o++NLg/rXmzcMFEzybH/QROE="
const PqLayers    = "AAAADEpYTCANCocKAAAAFGZ0eXBqeGwgAAAAAGp4bCAAAAAJanhsbAoAAAL6anhscAAAAAD/ClgwQRMAOSEHQh494nAAAAAACABIAAQFAEgLXeUSAAAVKqOMG7yc6/nyQ4fFtI3rDG21bWFJ4hiZt5IDXh28wMFMCoqadckAAEwA4N3dwbu7g3d3B+/uDt7dHby7O3h3d/Du7uDd3cG7u4N3dwfv7g7e3R28uzt4d3fw7u7g3d3Bu7uDd3cH7+4O3t0dvLs7eHd38O7u4N3dwbu7g3d3B+/uDt7dHby7O3h3d/Du7uDd3cG7u4N3dwfv7g7e3R28uzt4d3fw7u7g3d3Bu7uDd3cH7+4O3t0dvLs7eHd38O7u4N3dwbu7g3d3B+/uDt7dHby7O3h3d/Du7uDd3cG7u4N3dwfv7g7e3R28uzt4d3fw7u7g3d3Bu7uDd3cH7+4O3t0dvLs7eHd38O7u4N3dwbu7g3d3B+/uDt7dHby7O3h3d/Du7uDd3cG7u4N3dwfv7g7e3R28uzt4d3fw7u7g3d3Bu7uDd3cH7+4O3t0dvLs7eHd38O7u4N3dwbu7g3d3B+/uDt7dHby7O3h3d/Du7uDd3cG7u4N3dwfv7g7e3R28uzt4d3fw7u7g3d3Bu7uDd3cH7+4O3t0dvLs7eHd38O7u4N3dwbu7g3d3B+/uDt7dHby7O3h3d/Du7uDd3cG7u4N3dwfv7g7e3R28uzt4d3fw7u7g3d3Bu7uDd3cH7+4O3t0dvLs7eHd38O7u4N3dwbu7g3d3B+/uDt7dHby7O3h3d/Du7uDd3cG7u4N3dwfv7g7e3R28uzt4d3fw7u7g3d3Bu7uDd3cH7+4O3t0dvLs7eHd38O7u4N3dwbu7g3d3B+/uDt7dHby7O3h3d/Du7uDd3cG7u4N3dwfv7g7e3R28uzt4d3fw7u7g3d3Bu7uDd3cH7+4O3t0dvLs7eHd38O7uMDHeBgD471jwsOyc3OWjgruLSama2okO7pu6Qgqk2o5lGckYY4yKisFgjCQQxwf4QET08molvDIt51ky9AaX0TWFwUcNrcsLigQAAAEBanhscIAAAAEASEQBAxAwEImKAgCcA13lEgAAFSqjjBu8nOv58kOHxbSN6wxttW1hSeIYmbeSA14dvMBBkmgs0eR+ywJJynK8wZUHhJtiFLAFWwBuiqG9hIawBRuo4W9Ass7BlQeEm2IUsAVbAG6Kob2EhrAFG6jhb0CyzsGVB4SbYhSwBVsAboqhvYSGsAUbqOFvQLLOwZUHhJtiFLAFWwBuiqG9hIawBRuo4W9Ass7BlQeEm2IUsAVbAG6Kob2EhrAFG6jhb0CyzsGVB4SbYhSwBVsAboqhvYSGsAUbqOFvQLLOYV6+49DUKJ1KEskodt4XMQDY/eENYAOACg=="
const HlgLayers   = "AAAADEpYTCANCocKAAAAFGZ0eXBqeGwgAAAAAGp4bCAAAAAJanhsbAoAAALlanhscAAAAAD/ClgwQRMAOSEHQp6BQI8BAAAAIABIAAQFAPQKXeUSAAAVKqOMG7yc6/nyQ4fFtI3rDG21bWFJ4hiZt5IDXh28wMFMCoqadcEAAEwA4N3dwbu7g3d3B+/uDt7dHby7O3h3d/Du7uDd3cG7u4N3dwfv7g7e3R28uzt4d3fw7u7g3d3Bu7uDd3cH7+4O3t0dvLs7eHd38O7u4N3dwbu7g3d3B+/uDt7dHby7O3h3d/Du7uDd3cG7u4N3dwfv7g7e3R28uzt4d3fw7u7g3d3Bu7uDd3cH7+4O3t0dvLs7eHd38O7u4N3dwbu7g3d3B+/uDt7dHby7O3h3d/Du7uDd3cG7u4N3dwfv7g7e3R28uzt4d3fw7u7g3d3Bu7uDd3cH7+4O3t0dvLs7eHd38O7u4N3dwbu7g3d3B+/uDt7dHby7O3h3d/Du7uDd3cG7u4N3dwfv7g7e3R28uzt4d3fw7u7g3d3Bu7uDd3cH7+4O3t0dvLs7eHd38O7u4N3dwbu7g3d3B+/uDt7dHby7O3h3d/Du7uDd3cG7u4N3dwfv7g7e3R28uzt4d3fw7u7g3d3Bu7uDd3cH7+4O3t0dvLs7eHd38O7u4N3dwbu7g3d3B+/uDt7dHby7O3h3d/Du7uDd3cG7u4N3dwfv7g7e3R28uzt4d3fw7u7g3d3Bu7uDd3cH7+4O3t0dvLs7eHd38O7u4N3dwbu7g3d3B+/uDt7dHby7O3h3d/Du7uDd3cG7u4N3dwfv7g7e3R28uzt4d3fw7u7g3d3Bu7uDd3cH7+4O3t0dvLs7eHd38O7u4N3dwbu7g3d3B+/uDt7dHby7O3h3d/Du7uDd3cG7u4N3dwfv7g7e3R28uzt4d3fw7u7g3d3Bu7uDd3cH7+4O3t0dvLs7eHd38O7uMLG/AQBA755/TVVy7qBlSjDLZF4X9lRZpJUkUhF5u98sqAI6bzP/q2hwCwAMAAABAAASFQEAAAD6anhscIAAAAEASEQBAxAwEImKAgCAA13lEgAAFSqjjBu8nOv58kOHxbSN6wxttW1hSeIYmbeSA14dvMBBkmgs4eLG87o81x9ceUC4KUYBW7AF4KYY2ktoCFuwgRr+BiTrHFx5QLgpRgFbsAXgphjaS2gIW7CBGv4GJOscXHlAuClGAVuwBeCmGNpLaAhbsIEa/gYk6xxceUC4KUYBW7AF4KYY2ktoCFuwgRr+BiTrHFx5QLgpRgFbsAXgphjaS2gIW7CBGv4GJOscXHlAuClGAVuwBeCmGNpLaAhbsIEa/gYk6xzmpYvlZJCmkkQKxri2AXAfBhAA"
const DisplayP3   = "/wpYMBCQyY0IAAEAUAVLEgkSGDgEwSQFBfLBGBUVFSMZGVlEtbJLu6WRD5XNRkWSMcZkLzKpqGR1sQdgcyT9xZkkrWp6q81eesARZBpmnWzBMw0wTcXpFw0jZILEVQTHrFx4RGdWQnva5HWhyZIqSphc5e49mDxJF9W7x4Ci4ru+ojf5GMLUZWTwxXfMnV7NaYi7RsbONmqddzOwhpDLXv+asTLzqldzQuKskiHUEFrmXqOcYkixpB3ijikBqzkFEZmikEAwJ29vORdzEjdkY6vwAnq6CqtyD5wsKhmVn+jJkuPQh5TgNuvz2Tx4crR6scuREX3Orpz8eQDtUmlNn2GgZzEpp/+lUf30RsbHk59ekfCT9LRCGjVJ5a/dvA4UHzRYsbeJrOHnqgeVRnQTEinToSl049GmHYt2n/bN4EzdVL/wR2l2JRNZ8wbVZm5uaPvjS4P615s3DBRM8mx/0ETh"
const DigitalFilm = "/wpYMBCQyY8IAAEAUAVLEgkSGDgEwSQFBfLBGBUVFSMZGVlEtbJLu6WRD5XNRkWSMcZkLzKpqGR1sQdgcyT9xZkkrWp6q81eesARZBpmnWzBMw0wTcXpFw0jZILEVQTHrFx4RGdWQnva5HWhyZIqSphc5e49mDxJF9W7x4Ci4ru+ojf5GMLUZWTwxXfMnV7NaYi7RsbONmqddzOwhpDLXv+asTLzqldzQuKskiHUEFrmXqOcYkixpB3ijikBqzkFEZmikEAwJ29vORdzEjdkY6vwAnq6CqtyD5wsKhmVn+jJkuPQh5TgNuvz2Tx4crR6scuREX3Orpz8eQDtUmlNn2GgZzEpp/+lUf30RsbHk59ekfCT9LRCGjVJ5a/dvA4UHzRYsbeJrOHnqgeVRnQTEinToSl049GmHYt2n/bN4EzdVL/wR2l2JRNZ8wbVZm5uaPvjS4P615s3DBRM8mx/0ETh"
const Bt709       = "/wpYMBBQiggAAQBQBUsSCRIYOATBJAUF8sEYFRUVIxkZWUS1sku7pZEPlc1GRZIxxmQvMqmoZHWxB2BzJP3FmSStanqrzV56wBFkGmadbMEzDTBNxekXDSNkgsRVBMesXHhEZ1ZCe9rkdaHJkipKmFzl7j2YPEkX1bvHgKLiu76iN/kYwtRlZPDFd8ydXs1piLtGxs42ap13M7CGkMte/5qxMvOqV3NC4qySIdQQWuZeo5xiSLGkHeKOKQGrOQURmaKQQDAnb285F3MSN2Rjq/ACeroKq3IPnCwqGZWf6MmS49CHlOA26/PZPHhytHqxy5ERfc6unPx5AO1SaU2fYaBnMSmn/6VR/fRGxseTn16R8JP0tEIaNUnlr928DhQfNFixt4ms4eeqB5VGdBMSKdOhKXTj0aYdi3af9s3gTN1Uv/BHaXYlE1nzBtVmbm5o++NLg/rXmzcMFEzybH/QROE="

// Compares consecutive pixels with the colors that the standards define for the samples of libjxl.
func assertLight(image: *const Image, x, y: u64, expected: [..] const f32)
{
    let isHalf   = image.pixelFormat == .RGBF16
    let row      = image.pixels.toSlice()[(cast(u64, image.height) - 1 - y) * cast(u64, image.rowStride) until image.pixels.count]
    let channels = cast(u64, image.pixelFormat.channels())
    for value, index in expected
    {
        let position = (x + index / 3) * channels + index % 3
        let sample   = isHalf ? halfToFloat(Slice.loadAt!{u16}(row, position * 2)) : Slice.loadAt!{f32}(row, position * 4)
        Swag.require(Math.abs(sample - value) <= 0.002 * Math.max(Math.abs(value), 0.1))
    }
}

// High dynamic range becomes linear light, where one is a diffuse white of 203 candelas per square meter.
#test
{
    for encoded in [Pq, Hlg]
    {
        let image = load(encoded, 16, 12, .RGBF16)
        Swag.require(image.metadata.count == 1 and image.metadata[0].isTag("gAMA"))
        if encoded == Pq
        {
            assertLight(image, 0, 0, [-0.02428, 0.04034, 0.175, -0.03934, 0.07658, 0.3008, -0.06166, 0.1382, 0.505])
        }
        else
        {
            assertLight(image, 0, 0, [-0.01261, 0.06433, 0.1317, -0.005663, 0.09577, 0.1784, 0.006886, 0.1347, 0.2335])
        }
    }
}

// Lossy layers are blended in the coded transfer and primaries.
#test
{
    let first = load(PqLayers, 16, 12, .RGBAF32)
    assertLight(first, 7, 5, [0.05868, 0.2526, 0.4142, 0.0351, 0.321, 0.5987, -0.005968, 0.3771, 0.8114])
    let second = load(HlgLayers, 16, 12, .RGBAF32)
    assertLight(second, 7, 5, [0.12, 0.1862, 0.2313, 0.117, 0.2078, 0.2705, 0.1092, 0.2276, 0.3149])
}

func assertBytes(encoded: string, expected: [..] const u8)
{
    let image = load(encoded, 16, 12, .RGB8)
    let row   = image.pixels.toSlice()[11 * cast(u64, image.rowStride) until image.pixels.count]
    for value, index in expected
    {
        Swag.require(Math.abs(cast(s32, row[index]) - cast(s32, value)) <= 1)
    }
}

// Other primaries and transfers are converted to sRGB.
#test
{
    assertBytes(DisplayP3, [28, 72, 105, 43, 85, 118, 56, 98, 131])
    assertBytes(DigitalFilm, [6, 54, 88, 22, 68, 102, 37, 81, 116])
    assertBytes(Bt709, [56, 86, 115, 69, 98, 128, 81, 111, 140])
}

const Cmyk         = "AAAADEpYTCANCocKAAAAFGZ0eXBqeGwgAAAAAGp4bCAAAAAJanhsbAoAAAEoanhsY/8KWDAwCkACCAgQAEgESxiTTuPg4GAUBQXyHWPwhhhjRMwYM8YYjQWIMZhxMVjgACLAXSEAypBRVVWtVWokoqpaSy2tpKpal2lIVarWMj5SVam94LVUVZXaULVUVVUv8EqqqqqInrVUVVVr5T5JVVW9oWqpVNVtgFqqbydStVavrKoqtVYMl6qq6iP/QA9UOPNAD4Qf9kAPpJz4QM8yF/RAzxwB9EAPoT30QGY9CUFhvg/0ILRAD/Q05kMP9KA7Qw8EBb080AO8Dj3Q4xEG2VVVldNZWamq6oqislNVVWUObSdVVXUB2Kls21RVdqpWr0pVNqxaqqpUtrpnqqqKHQSeqqqK4slKVVVVdtF8qqoqe7kuqapqBdxOlaoKC9xOVQ=="
const CmykAlpha    = "AAAADEpYTCANCocKAAAAFGZ0eXBqeGwgAAAAAGp4bCAAAAAJanhsbAoAAAGNanhsY/8KWDBQSAFICCAAAQDYBUsoMd2MvUuF9XMyfiooKCgoOWJkZGSkCxtj8BwGYgxqjBmDtzbdihiDd8RglmIQwkrEGMy7GO9iDMbF4LgI7AtjDOYFYgweewDxUbMAQHMzgKcJUFiiI+jrAF1mTgToGvmCoHuBCAgVvy4Azg91Aac9UIXQCoAugXcA9D9MBQAko4tAXICu7X0IuuUtABEu1AVQZqNBjgIHmbgepL9rEACYQcbWNBkEGX0QFaVBgEEHgbobZOCGkJEgRCRrRUiJ1SDjCZwMIiI1yAiaIYMMOA1CdEQHGWAAZBDc4mEMbYLypQ4cNSJ0oTQBpK+gCoBOsF0ASLGqAujvQRfgXAZdQqQG9E1tIcCT3QUEf6wugFCpdwFkP6gCSC+AQLM3oIuDUocTLQB84FUoBAHQeu4CChlAf3tXqmQA3QpcVK8EiIF3gciCcCCh54YJcJ4GHRBCANYPdrkPgQItUOFmBRBhCF0c1QDwAXSuVwWuqNFJCIUAFIQOXCAA"
const Concatenated = "AAAADEpYTCANCocKAAAAFGZ0eXBqeGwgAAAAAGp4bCAAAAFoanhsY/8KWDAQCQgAAQBQBUsSCRIYOATBJAUF8sEYFRUVIxkZWUS1sku7pZEPlc1GRZIxxmQvMqmoZHWxB2BzJP3FmSStanqrzV56wBFkGmadbMEzDTBNxekXDSNkgsRVBMesXHhEZ1ZCe9rkdaHJkipKmFzl7j2YPEkX1bvHgKLiu76iN/kYwtRlZPDFd8ydXs1piLtGxs42ap13M7CGkMte/5qxMvOqV3NC4qySIdQQWuZeo5xiSLGkHeKOKQGrOQURmaKQQDAnb285F3MSN2Rjq/ACeroKq3IPnCwqGZWf6MmS49CHlOA26/PZPHhytHqxy5ERfc6unPx5AO1SaU2fYaBnMSmn/6VR/fRGxseTn16R8JP0tEIaNUnlr928DhQfNFixt4ms4eeqB5VGdBMSKdOhKXTj0aYdi3af9s3gTN1Uv/BHaXYlE1nzBtVmbm5o++NLg/rXmzcMFEzybH/QROEAAAAMSlhMIA0KhwoAAAAUZnR5cGp4bCAAAAAAanhsIAAAAWhqeGxj/wpYMBAJCAABAFAFSxIJEhg4BMEkBQXywRgVFRUjGRlZRLWyS7ulkQ+VzUZFkjHGZC8yqahkdbEHYHMk/cWZJK1qeqvNXnrAEWQaZp1swTMNME3F6RcNI2SCxFUEx6xceERnVkJ72uR1ocmSKkqYXOXuPZg8SRfVu8eAouK7vqI3+RjC1GVk8MV3zJ1ezWmIu0bGzjZqnXczsIaQy17/mrEy86pXc0LirJIh1BBa5l6jnGJIsaQd4o4pAas5BRGZopBAMCdvbzkXcxI3ZGOr8AJ6ugqrcg+cLCoZlZ/oyZLj0IeU4Dbr89k8eHK0erHLkRF9zq6c/HkA7VJpTZ9hoGcxKaf/pVH99EbGx5OfXpHwk/S0Qho1SeWv3bwOFB80WLG3iazh56oHlUZ0ExIp06EpdOPRph2Ldp/2zeBM3VS/8EdpdiUTWfMG1WZubmj740uD+tebNwwUTPJsf9BE4Q=="

// Zero is full ink, so the black channel scales the others.
#test
{
    func pattern(x, y, c: u32)->u32 => (x * 13 + y * 29 + c * 37) % 200 + 30
    for encoded, index in [Cmyk, CmykAlpha]
    {
        let image    = load(encoded, 16, 12, index ? .RGBA8 : .RGB8)
        let channels = index ? 4_u32 : 3_u32
        for y in 12_u32
        {
            for x in 16_u32
            {
                let pixel = image.pixels.toSlice()[((11 - y) * 16 + x) * channels until image.pixels.count]
                let black = 255 - pattern(x, y, 5)
                for c in 3_u32
                {
                    let color = cast(s32, (pattern(x, y, c) * black * 2 + 255) / 510)
                    Swag.require(Math.abs(cast(s32, pixel[c]) - color) <= 1)
                }

                Swag.require(not index or pixel[3] == pattern(x, y, 3))
            }
        }
    }
}

// Two files follow each other.
#test
{
    let image = load(Concatenated, 16, 12, .RGB8)
    for y in 12_u32
    {
        for x in 16_u32
        {
            for c in 3_u32
            {
                Swag.require(image.pixels[((11 - y) * 16 + x) * 3 + c] == (x * 13 + y * 7 + c * 31) % 180 + 40)
            }
        }
    }
}
