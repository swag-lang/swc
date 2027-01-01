#global private
#global #[Swag.StrictSafety]

/**
# Data at a C ABI Boundary

'cstring' represents a zero-terminated byte string. Swag's ordinary 'string'
stores an explicit byte count and may contain embedded zeroes, so crossing the
ABI boundary should be an intentional conversion. String-literal storage has a
trailing zero; take its data pointer before casting that pointer to 'cstring'.
*/

#test
{
    let literal = "Swag"
    #[Swag.Trusted("The string literal has a trailing zero and four readable bytes")]
    {
        let text = cast(const cstring, literal.buffer)
        Swag.require(text.count == 4)
        Swag.require(text[0] == 'S'_u8)
        Swag.require(text[3] == 'g'_u8)
    }
}

/**
For other data:

- Prefer 's8' through 's64' and '_u8' through '_u64' over platform-dependent C
  spellings.
- Represent optional C pointers with `maybe *T` or `maybe *const T`.
- Match aggregate packing and alignment with '#[Swag.Pack]' and
  '#[Swag.Align]' only when the external ABI requires it.
- State who owns returned memory and which function releases it.
- Treat a returned pointer as borrowed unless the external API explicitly
  transfers ownership.
*/
