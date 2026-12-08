#global #[Swag.Proven(.BoundCheck | .Overflow)]
#global public
#global namespace Serialization

impl Serializer
{
    #[Swag.NoDoc]
    mtd serializeNamed(name: string, type: typeinfo, data: *void) fail
    {
        let fields = unwrap .named
        defer #fail .namedFailed = true
        if .isWrite
        {
            var value = try TagBin.encodeNamedValue(cast([*] const u8, data), type, 0, .namedEncode)
            try fields.addEntryMove(try Value.fromText(name), #move value)
        }
        else if let value = try TagBin.findNamedValue(fields, name)
        {
            try TagBin.decodeNamedValue(cast([*] u8, data), type, value, .namedDecode)
        }
    }
}
