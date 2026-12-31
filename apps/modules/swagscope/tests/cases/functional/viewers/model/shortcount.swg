#global #[Swag.StrictSafety]
#global private

using Core

// The identity line shows large counts with three digits and a unit, cut rather than rounded.
#test
{
    let cases: [10] struct {count: u64, text: string} = [{0, "0"}, {9_999, "9999"},
                                                         {10_000, "10.0 K"}, {123_456, "123 K"},
                                                         {999_999, "999 K"}, {1_000_000, "1.00 M"},
                                                         {1_056_000, "1.05 M"}, {42_780_000, "42.7 M"},
                                                         {882_275_696_454, "882 G"}, {5_000_000_000_000_000, "5000 T"}]
    for entry in cases
    {
        Swag.require(Viewers.Model.shortCount(entry.count) == entry.text)
    }
}
