#global #[Swag.StrictSafety]
#global private
using Core

// A trusted block does not hide what its function has to say.

struct Bytes
{
    text: String
}

impl Bytes
{
    public mtd reset()
    {
        #[Swag.Trusted("The text is empty after this")]
        {
            .text.clear()     // swc-expected-error {{strict_err_missing_clause}}
        }
    }

    // Right.
    public mtd resetSaid()
        where ends .text
    {
        #[Swag.Trusted("The text is empty after this")]
        {
            .text.clear()
        }
    }
}
