#global private

struct LegacyConfig
{
    width:  s32
    height: s32
    depth:  s32
    flags:  u32
}

enum LegacyLogLevel: u8
{
    Trace
    Debug
    Info
    Warn
    Error
}

// Compute a simple checksum over s32 fields of LegacyConfig by reading field
// offsets from typeinfo and accessing memory through a raw pointer.
func checksumConfig(cfg: LegacyConfig)->s32
{
    let info     = cast(*const Swag.TypeInfoStruct, #typeof(LegacyConfig))
    let base     = cast([*] const u8, ref cfg)
    var sum: s32 = 0
    for i in info.fields.count
    {
        let field = ref info.fields[i]
        if field.pointedType() == s32
        {
            let ptr = cast(*const s32, (base + field.offset))
            sum += deref ptr
        }
    }
    return sum
}

#test
{
    let cfg: LegacyConfig = LegacyConfig{width: 10, height: 20, depth: 30, flags: 0xFF}
    Swag.require(checksumConfig(cfg) == 60)
}

#test
{
    let cfg: LegacyConfig = LegacyConfig{width: -5, height: 100, depth: 0, flags: 42}
    Swag.require(checksumConfig(cfg) == 95)
}

func levelName(level: LegacyLogLevel)->string
{
    let info = cast(*const Swag.TypeInfoEnum, #typeof(LegacyLogLevel))
    for i in info.values.count
    {
        let stored = cast(*const LegacyLogLevel, unwrap info.values[i].value)
        if deref stored == level
        {
            return unwrap info.values[i].name
        }
    }
    return "unknown"
}

#test
{
    Swag.require(levelName(.Trace) == "Trace")
    Swag.require(levelName(.Info) == "Info")
    Swag.require(levelName(.Error) == "Error")
}
