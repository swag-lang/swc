#global #[Swag.StrictSafety]
#global private
using Core

// A field that owns the object of an interface. The method that releases this object says 'drops' of the interface.
interface ICodec
{
    mtd name()->string

    mtd count()->u64
        where result from nothing

    mtd release()
        where ends me
        where drops ICodec
}

struct Voice
{
    #[Swag.Owns]
    codec: maybe ICodec
}

impl Voice
{
    // Right
    mtd opDrop()
        where ends .codec
        where drops ICodec
    {
        if .codec
        {
            .codec.release()
        }
    }

    // Right
    mtd close()
        where ends .codec
        where drops ICodec
    {
        if .codec
        {
            .codec.release()
            .codec = null
        }
    }

    mtd leaves()
        where ends .codec
        where drops ICodec
    {
        if .codec
        {
            .codec.release()     // swc-expected-error {{strict_err_escaping_view}}
        }
    }

    mtd saysTooLittle()
        where ends .codec
    {
        if .codec
        {
            .codec.release()     // swc-expected-error {{strict_err_missing_clause}}
            .codec = null
        }
    }

    // Right
    mtd const name()->string
        where result from .codec
    {
        return .codec ? .codec.name() : ""
    }
}

func readsAfter(voice: *Voice)->u64
    where ends voice.codec
    where drops ICodec
{
    let name = voice.name()
    voice.close()
    return name.count     // swc-expected-error {{strict_err_ended_view}}
}

// Right
func readsBefore(voice: *Voice)->u64
    where ends voice.codec
    where drops ICodec
{
    let result = voice.name().count
    voice.close()
    return result
}

func givesToAnother(a, b: *Voice)
{
    b.codec = a.codec     // swc-expected-error {{strict_err_escaping_view}}
}

func keepsAView(voice: *Voice, codec: ICodec)
{
    voice.codec = codec     // swc-expected-error {{strict_err_escaping_view}}
}

func readsTheText(voice: *Voice)->u64
    where ends voice.codec
    where drops ICodec
{
    if not voice.codec
    {
        return 0
    }

    let name = voice.codec.name()
    voice.codec.release()
    voice.codec = null
    return name.count     // swc-expected-error {{strict_err_ended_view}}
}

func releasesTwice(voice: *Voice)
    where ends voice.codec
    where drops ICodec
{
    let codec = voice.codec
    voice.codec = null
    if codec
    {
        codec.release()
        codec.release()     // swc-expected-error {{strict_err_ended_view}}
    }
}

struct Plain
{
    label: String
}

impl ICodec for Plain
{
    mtd impl name()->string => .label.toString()

    mtd impl count()->u64 => .label.length

    mtd impl release()
        where ends me
        where drops ICodec
    {
        #[Swag.Trusted("'open' made the object")]
        {
            Memory.delete(me)
        }
    }
}

func open()->ICodec
    where result from nothing
{
    #[Swag.Trusted("the caller releases it")]
    {
        return Memory.new!{Plain}()
    }
}

// Right
func fills(voice: *Voice)
    where ends voice.codec
    where drops ICodec
{
    voice.close()
    voice.codec = open()
}

func fillsTwo(a, b: *Voice)
{
    let codec = open()
    a.codec = codec
    b.codec = codec     // swc-expected-error {{strict_err_escaping_view}}
}
