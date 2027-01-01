#global public
#global namespace Serialization
#global #[Swag.StrictSafety]

impl Serializer
{
    #[Swag.NoDoc]
    mtd serializeNamed(name: string, type: typeinfo, data: *void) fail
        where ends any Value.payload
    {
        let fields = unwrap .named
        defer #fail .namedFailed = true
        if .isWrite
        {
            var key   = try Value.fromText(name)
            var value = try TagBin.encodeNamedValue(cast([*] const u8, data), type, 0, .namedEncode)
            #[Swag.Trusted("The key and encoded value own their bytes and cannot keep the serializer that receives them")]
            {
                try fields.addEntryMove(#move key, #move value)
            }
        }
        else if let value = try TagBin.findNamedValue(fields, name)
        {
            try TagBin.decodeNamedValue(cast([*] u8, data), type, value, .namedDecode)
        }
    }
}
