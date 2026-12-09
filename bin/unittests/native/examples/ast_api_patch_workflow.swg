#global private

// Real-life example: generate API PATCH payloads from settings structs. The
// compile-time code emits per-field change flags, payload storage, merge
// helpers, and stable change masks from one source schema.

enum PlanTier
{
    Starter
    Growth
    Enterprise
}

struct TenantSettings
{
    seatLimit:          s32
    storageGb:          s32
    auditRetentionDays: s32
    ssoEnabled:         bool
    billingEmail:       string
    tier:               PlanTier
}

struct NotificationPolicy
{
    dailyDigest:       bool
    weeklyReport:      bool
    escalationMinutes: s32
    smsEnabled:        bool
}

#[Swag.Compiler]
func appendAst(buffer: [*] u8, start: u64, text: string)->u64
{
    Swag.memcpy(buffer + start, text.buffer, text.count)
    return start + text.count
}

#[Swag.Compiler]
func appendPatchFields(buffer: [*] u8, start: u64, type: typeinfo)->u64
{
    let typeStruct = assume cast(*const Swag.TypeInfoStruct, type)
    var len        = start

    for field in typeStruct.fields
    {
        let name      = unwrap field.name()
        let fieldType = unwrap field.pointedType()

        len = appendAst(buffer, len, "has_")
        len = appendAst(buffer, len, name)
        len = appendAst(buffer, len, ": bool\n")
        len = appendAst(buffer, len, name)
        len = appendAst(buffer, len, ": ")
        if fieldType == string
        {
            len = appendAst(buffer, len, "maybe ")
        }
        len = appendAst(buffer, len, unwrap fieldType.name)
        len = appendAst(buffer, len, "\n")
    }

    return len
}

struct ApiPatch!{T}
{
    #ast
    {
        var buffer: [4096] u8
        var len = appendPatchFields(ref buffer[0], 0, #typeof(T))
        if len == 0
        {
            return ""
        }
        return cast(string, Swag.makeSlice(ref buffer[0], len))
    }
}

func clearPatch!{T}(patch: *ApiPatch!{T})
{
    #ast
    {
        var buffer: [4096] u8
        var len        = 0_u64
        let typeStruct = cast(*const Swag.TypeInfoStruct, #typeof(T))
        for field in typeStruct.fields
        {
            len = appendAst(ref buffer[0], len, "patch.has_")
            len = appendAst(ref buffer[0], len, unwrap field.name())
            len = appendAst(ref buffer[0], len, " = false\n")
        }
        if len == 0
        {
            return ""
        }
        return cast(string, Swag.makeSlice(ref buffer[0], len))
    }
}

func capturePatch!{T}(patch: *ApiPatch!{T}, value: T)
{
    #ast
    {
        var buffer: [4096] u8
        var len        = 0_u64
        let typeStruct = cast(*const Swag.TypeInfoStruct, #typeof(T))
        for field in typeStruct.fields
        {
            let name = unwrap field.name()
            len = appendAst(ref buffer[0], len, "patch.has_")
            len = appendAst(ref buffer[0], len, name)
            len = appendAst(ref buffer[0], len, " = true\n")
            len = appendAst(ref buffer[0], len, "patch.")
            len = appendAst(ref buffer[0], len, name)
            len = appendAst(ref buffer[0], len, " = value.")
            len = appendAst(ref buffer[0], len, name)
            len = appendAst(ref buffer[0], len, "\n")
        }
        if len == 0
        {
            return ""
        }
        return cast(string, Swag.makeSlice(ref buffer[0], len))
    }
}

func patchChangedCount!{T}(patch: ApiPatch!{T})->s32
{
    var count: s32
    #ast
    {
        var buffer: [4096] u8
        var len        = 0_u64
        let typeStruct = cast(*const Swag.TypeInfoStruct, #typeof(T))
        for field in typeStruct.fields
        {
            len = appendAst(ref buffer[0], len, "if patch.has_")
            len = appendAst(ref buffer[0], len, unwrap field.name())
            len = appendAst(ref buffer[0], len, " {\n")
            len = appendAst(ref buffer[0], len, "    count += 1\n    }\n")
        }
        if len == 0
        {
            return ""
        }
        return cast(string, Swag.makeSlice(ref buffer[0], len))
    }
    return count
}

func patchChangedMask!{T}(patch: ApiPatch!{T})->u64
{
    var mask = 0_u64
    var bit  = 1_u64
    #ast
    {
        var buffer: [4096] u8
        var len        = 0_u64
        let typeStruct = cast(*const Swag.TypeInfoStruct, #typeof(T))
        for field in typeStruct.fields
        {
            len = appendAst(ref buffer[0], len, "if patch.has_")
            len = appendAst(ref buffer[0], len, unwrap field.name())
            len = appendAst(ref buffer[0], len, " {\n")
            len = appendAst(ref buffer[0], len, "    mask |= bit\n    }\n")
            len = appendAst(ref buffer[0], len, "bit <<= 1\n")
        }
        if len == 0
        {
            return ""
        }
        return cast(string, Swag.makeSlice(ref buffer[0], len))
    }
    return mask
}

func applyPatch!{T}(patch: ApiPatch!{T}, base: T)->T
{
    var result = base
    #ast
    {
        var buffer: [4096] u8
        var len        = 0_u64
        let typeStruct = cast(*const Swag.TypeInfoStruct, #typeof(T))
        for field in typeStruct.fields
        {
            let name = unwrap field.name()
            len = appendAst(ref buffer[0], len, "if patch.has_")
            len = appendAst(ref buffer[0], len, name)
            len = appendAst(ref buffer[0], len, " {\n")
            len = appendAst(ref buffer[0], len, "    result.")
            len = appendAst(ref buffer[0], len, name)
            len = appendAst(ref buffer[0], len, " = ")
            // A 'maybe string' field needs the assertion on the generated read.
            if field.pointedType() == string
            {
                len = appendAst(ref buffer[0], len, "unwrap ")
            }
            len = appendAst(ref buffer[0], len, "patch.")
            len = appendAst(ref buffer[0], len, name)
            len = appendAst(ref buffer[0], len, "\n    }\n")
        }
        if len == 0
        {
            return ""
        }
        return cast(string, Swag.makeSlice(ref buffer[0], len))
    }
    return result
}

#test
{
    let base: TenantSettings =
        TenantSettings{
        seatLimit: 25,
        storageGb: 250,
        auditRetentionDays: 30,
        ssoEnabled: false,
        billingEmail: "billing@acme.test",
        tier: .Growth
        }

    var patch: ApiPatch!{TenantSettings}
    patch.has_storageGb    = true
    patch.storageGb        = 750
    patch.has_ssoEnabled   = true
    patch.ssoEnabled       = true
    patch.has_billingEmail = true
    patch.billingEmail     = "ops@acme.test"

    let updated = applyPatch!{TenantSettings}(patch, base)

    Swag.require(patchChangedCount!{TenantSettings}(patch) == 3)
    Swag.require(patchChangedMask!{TenantSettings}(patch) == 26_u64)
    Swag.require(updated.seatLimit == 25)
    Swag.require(updated.storageGb == 750)
    Swag.require(updated.auditRetentionDays == 30)
    Swag.require(updated.ssoEnabled)
    Swag.require(updated.billingEmail == "ops@acme.test")
    Swag.require(updated.tier == .Growth)
    Swag.require(base.storageGb == 250)
    Swag.require(not base.ssoEnabled)
    Swag.require(base.billingEmail == "billing@acme.test")
}

#test
{
    let source: TenantSettings =
        TenantSettings{
        seatLimit: 120,
        storageGb: 2000,
        auditRetentionDays: 365,
        ssoEnabled: true,
        billingEmail: "finance@northwind.test",
        tier: .Enterprise
        }

    var patch: ApiPatch!{TenantSettings}
    capturePatch!{TenantSettings}(ref patch, source)

    let blank: TenantSettings =
        TenantSettings{
        seatLimit: 0,
        storageGb: 0,
        auditRetentionDays: 0,
        ssoEnabled: false,
        billingEmail: "",
        tier: .Starter
        }

    let rebuilt = applyPatch!{TenantSettings}(patch, blank)

    Swag.require(patchChangedCount!{TenantSettings}(patch) == 6)
    Swag.require(patchChangedMask!{TenantSettings}(patch) == 63_u64)
    Swag.require(rebuilt.seatLimit == 120)
    Swag.require(rebuilt.storageGb == 2000)
    Swag.require(rebuilt.auditRetentionDays == 365)
    Swag.require(rebuilt.ssoEnabled)
    Swag.require(rebuilt.billingEmail == "finance@northwind.test")
    Swag.require(rebuilt.tier == .Enterprise)

    clearPatch!{TenantSettings}(ref patch)
    Swag.require(patchChangedCount!{TenantSettings}(patch) == 0)
    Swag.require(patchChangedMask!{TenantSettings}(patch) == 0_u64)
}

#test
{
    let base: NotificationPolicy =
        NotificationPolicy{
        dailyDigest: true,
        weeklyReport: false,
        escalationMinutes: 45,
        smsEnabled: false
        }

    var patch: ApiPatch!{NotificationPolicy}
    patch.has_weeklyReport      = true
    patch.weeklyReport          = true
    patch.has_escalationMinutes = true
    patch.escalationMinutes     = 15

    let updated = applyPatch!{NotificationPolicy}(patch, base)

    Swag.require(patchChangedCount!{NotificationPolicy}(patch) == 2)
    Swag.require(patchChangedMask!{NotificationPolicy}(patch) == 6_u64)
    Swag.require(updated.dailyDigest)
    Swag.require(updated.weeklyReport)
    Swag.require(updated.escalationMinutes == 15)
    Swag.require(not updated.smsEnabled)
}
