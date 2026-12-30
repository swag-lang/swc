#global #[Swag.StrictSafety]

using Core, Pixel

func addJpgCard(card: *DecoderCard, source: Image, quality: u8) fail
    where waits
{
    var options: Jpg.EncodeOptions
    options.quality = quality
    let title    = Format.toString("Quality %", quality)
    let encoding = Format.toString("baseline JPEG, quality %", quality)
    try encodeCard(card, "variant.jpg", title, encoding, sourceVariant(source, .RGB8), options)
}

#[Swag.Propagate]
func buildJpgPage() fail
    where waits
{
    let source = loadSource("fox.jpg")
    addJpgCard(ref g_Cards[PageJpg][0], source, 100)
    addJpgCard(ref g_Cards[PageJpg][1], source, 85)
    addJpgCard(ref g_Cards[PageJpg][2], source, 60)
    addJpgCard(ref g_Cards[PageJpg][3], source, 30)
}
