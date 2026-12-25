#global #[Swag.StrictSafety]
#global public
using Core

// A trusted block does not hide what its function has to say.

struct Bytes
{
    public text: String
}

impl Bytes
{
    mtd reset()
    {
        #[Swag.Trusted("The text is empty after this")]
        {
            .text.clear()     // swc-expected-error {{strict_err_missing_clause}}
        }
    }

    // Right.
    mtd resetSaid()
        where ends .text
    {
        #[Swag.Trusted("The text is empty after this")]
        {
            .text.clear()
        }
    }
}

struct HiddenBytes
{
    text: String
}

impl HiddenBytes
{
    // Right: nothing shows the text.
    mtd reset()
    {
        #[Swag.Trusted("The text is empty after this")]
        {
            .text.clear()
        }
    }

    mtd resetWhileHeld()
    {
        let text = .text.toString()
        .reset()
        discard text.count     // swc-expected-error {{strict_err_ended_view}}
    }
}
