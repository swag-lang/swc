#global private

// Real-life example: discover internal admin API handlers with `#message` and
// generate a strongly typed registry from attributes. Adding one annotated
// function automatically creates request envelopes, invoke shims, route
// metadata, and lookup helpers without maintaining a manual registration table.

using Swag

#[AttrUsage(AttributeUsage.Function)]
attr AdminRoute(method: string, path: string, permission: string, auditCode: string, critical: bool = false)

public struct InvoiceDeliveryReceipt
{
    public
    {
        updated:        bool
        recipientCount: s32
    }
}

var RebuildCacheCalls = 0
var RebuildLastFull   = false
var RebuildLastIndex  = ""

#[AdminRoute("GET", "/tenants/:tenantId/users", "tenant.read", "tenant.users.list")]
public func listTenantUsers(tenantId: s64, includeSuspended: bool)->s32
{
    var count = cast(s32, (tenantId % 100))
    if includeSuspended
    {
        count += 5
    }
    return count
}

#[AdminRoute("POST", "/tenants/:tenantId/rotate-api-keys", "tenant.write", "tenant.keys.rotate", true)]
public func rotateTenantApiKeys(tenantId: s64, actorEmail: string, forceRevoke: bool)->bool
{
    if tenantId <= 0
    {
        return false
    }
    if actorEmail.count < 12
    {
        return false
    }
    return forceRevoke
}

#[AdminRoute("POST", "/billing/invoice-delivery", "billing.write", "billing.delivery.update")]
public func setInvoiceDelivery(tenantId: s64, billingEmail: string, sendCopyToOps: bool)->InvoiceDeliveryReceipt
{
    var recipientCount = 1
    if sendCopyToOps
    {
        recipientCount = 2
    }

    return {updated: tenantId > 0 and billingEmail.count >= 8, recipientCount: recipientCount}
}

#[AdminRoute("POST", "/internal/search/rebuild-cache", "ops.write", "search.cache.rebuild", true)]
public func rebuildSearchCache(indexName: string, full: bool)
{
    RebuildCacheCalls += 1
    RebuildLastFull   = full
    RebuildLastIndex  = indexName
}

struct AdminRouteRegistration
{
    type:        maybe typeinfo
    handlerName: string = ""
    method:      string = ""
    path:        string = ""
    permission:  string = ""
    auditCode:   string = ""
    critical:    bool
}

const MaxAdminRoutes = 16

#[Compiler]
var g_AdminRoutes: [MaxAdminRoutes] AdminRouteRegistration

#[Compiler]
var g_AdminRouteCount: s32

#[Compiler]
func countPathParams(path: string)->s32
{
    var count: s32
    for c in path
    {
        if c == ':'
        {
            count += 1
        }
    }

    return count
}

#[Compiler]
func appendAst(buffer: [*] u8, start: u64, text: string)->u64
{
    Swag.memcpy(buffer + start, text.buffer, text.count)
    return start + text.count
}

#[Compiler]
func appendS32Literal(buffer: [*] u8, start: u64, value: s32)->u64
{
    var len = start
    var v   = cast(s64, value)

    if v < 0
    {
        buffer[len] = '-'
        len         += 1
        v           = -v
    }

    if v == 0
    {
        buffer[len] = '0'
        return len + 1
    }

    var tmp:    [24] u8
    var tmpLen: u64
    while true
    {
        if v == 0
        {
            break
        }
        tmp[tmpLen] = cast(u8, (v % 10)) + '0'
        tmpLen      += 1
        v           /= 10
    }

    for i in (tmpLen).reversed()
    {
        buffer[len] = tmp[i]
        len         += 1
    }

    return len
}

#[Compiler]
func appendBoolLiteral(buffer: [*] u8, start: u64, value: bool)->u64
{
    if value
    {
        return appendAst(buffer, start, "true")
    }
    return appendAst(buffer, start, "false")
}

#message(CompilerMsgMask.SemFunctions)
{
    let msg = Swag.compiler().getMessage()
    if msg == null or msg.type == null
    {
        return
    }

    let typeFunc = assume cast(*const TypeInfoFunc, msg.type)

    for attribute in typeFunc.attributes
    {
        if attribute.type != #typeof(AdminRoute)
        {
            continue
        }

        Swag.assert(g_AdminRouteCount < MaxAdminRoutes)
        let params = unwrap attribute.params
        g_AdminRoutes[g_AdminRouteCount] = {
            type: msg.type,
            handlerName: unwrap msg.name,
            method: assume cast(string, unwrap params[0].value),
            path: assume cast(string, unwrap params[1].value),
            permission: assume cast (string, unwrap params[2].value),
            auditCode: assume cast (string, unwrap params[3].value),
            critical: assume cast (bool, params[4].value)
            }
        g_AdminRouteCount += 1
    }
}

#message(CompilerMsgMask.PassAfterSemantic)
{
    let itf = Swag.compiler()
    var buffer: [65536] u8
    var len = 0_u64

    for var routeIndex = 0; routeIndex < g_AdminRouteCount; routeIndex += 1
    {
        let route    = g_AdminRoutes[routeIndex]
        let typeFunc = assume cast (*const TypeInfoFunc, route.type)

        len = appendAst(ref buffer[0], len, "struct AdminRouteRequest_")
        len = appendAst(ref buffer[0], len, route.handlerName)
        len = appendAst(ref buffer[0], len, "\n{\n")
        for parameter in typeFunc.parameters
        {
            len = appendAst(ref buffer[0], len, "    ")
            len = appendAst(ref buffer[0], len, unwrap parameter.name)
            len = appendAst(ref buffer[0], len, ": ")
            len = appendAst(ref buffer[0], len, unwrap parameter.pointedType!.name)
            len = appendAst(ref buffer[0], len, "\n")
        }
        len = appendAst(ref buffer[0], len, "}\n\n")

        len = appendAst(ref buffer[0], len, "func invokeAdminRoute_")
        len = appendAst(ref buffer[0], len, route.handlerName)
        len = appendAst(ref buffer[0], len, "(request: *const AdminRouteRequest_")
        len = appendAst(ref buffer[0], len, route.handlerName)
        len = appendAst(ref buffer[0], len, ")")
        if typeFunc.returnType != null and typeFunc.returnType != void
        {
            len = appendAst(ref buffer[0], len, "->")
            len = appendAst(ref buffer[0], len, unwrap typeFunc.returnType.name)
        }

        len = appendAst(ref buffer[0], len, "\n{\n    ")
        if typeFunc.returnType != null and typeFunc.returnType != void
        {
            len = appendAst(ref buffer[0], len, "return ")
        }

        len = appendAst(ref buffer[0], len, route.handlerName)
        len = appendAst(ref buffer[0], len, "(")
        for parameter, index in typeFunc.parameters
        {
            if index != 0
            {
                len = appendAst(ref buffer[0], len, ", ")
            }
            len = appendAst(ref buffer[0], len, "request.")
            len = appendAst(ref buffer[0], len, unwrap parameter.name)
        }
        len = appendAst(ref buffer[0], len, ")\n}\n\n")
    }

    len = appendAst(ref buffer[0], len, "const GeneratedAdminRouteCount = ")
    len = appendS32Literal(ref buffer[0], len, g_AdminRouteCount)
    len = appendAst(ref buffer[0], len, "\n\n")

    len = appendAst(ref buffer[0], len, "struct GeneratedAdminRouteDescriptor\n{\n")
    len = appendAst(ref buffer[0], len, "    handler:        string\n")
    len = appendAst(ref buffer[0], len, "    method:         string\n")
    len = appendAst(ref buffer[0], len, "    path:           string\n")
    len = appendAst(ref buffer[0], len, "    permission:     string\n")
    len = appendAst(ref buffer[0], len, "    auditCode:      string\n")
    len = appendAst(ref buffer[0], len, "    pathParamCount: s32\n")
    len = appendAst(ref buffer[0], len, "    paramCount:     s32\n")
    len = appendAst(ref buffer[0], len, "    critical:       bool\n")
    len = appendAst(ref buffer[0], len, "    returnsValue:   bool\n")
    len = appendAst(ref buffer[0], len, "}\n\n")

    len = appendAst(ref buffer[0], len, "func getGeneratedAdminRoute(index: s32)->GeneratedAdminRouteDescriptor\n{\n")
    len = appendAst(ref buffer[0], len, "    switch index\n    {\n")
    for var routeIndex = 0; routeIndex < g_AdminRouteCount; routeIndex += 1
    {
        let route        = g_AdminRoutes[routeIndex]
        let typeFunc     = assume cast (*const TypeInfoFunc, route.type)
        let returnsValue = typeFunc.returnType != null and typeFunc.returnType != void
        len = appendAst(ref buffer[0], len, "        case ")
        len = appendS32Literal(ref buffer[0], len, routeIndex)
        len = appendAst(ref buffer[0], len, ": return {\n")
        len = appendAst(ref buffer[0], len, "            handler: \"")
        len = appendAst(ref buffer[0], len, route.handlerName)
        len = appendAst(ref buffer[0], len, "\",\n")
        len = appendAst(ref buffer[0], len, "            method: \"")
        len = appendAst(ref buffer[0], len, route.method)
        len = appendAst(ref buffer[0], len, "\",\n")
        len = appendAst(ref buffer[0], len, "            path: \"")
        len = appendAst(ref buffer[0], len, route.path)
        len = appendAst(ref buffer[0], len, "\",\n")
        len = appendAst(ref buffer[0], len, "            permission: \"")
        len = appendAst(ref buffer[0], len, route.permission)
        len = appendAst(ref buffer[0], len, "\",\n")
        len = appendAst(ref buffer[0], len, "            auditCode: \"")
        len = appendAst(ref buffer[0], len, route.auditCode)
        len = appendAst(ref buffer[0], len, "\",\n")
        len = appendAst(ref buffer[0], len, "            pathParamCount: ")
        len = appendS32Literal(ref buffer[0], len, countPathParams(route.path))
        len = appendAst(ref buffer[0], len, ",\n")
        len = appendAst(ref buffer[0], len, "            paramCount: ")
        len = appendS32Literal(ref buffer[0], len, cast(s32, typeFunc.parameters.count))
        len = appendAst(ref buffer[0], len, ",\n")
        len = appendAst(ref buffer[0], len, "            critical: ")
        len = appendBoolLiteral(ref buffer[0], len, route.critical)
        len = appendAst(ref buffer[0], len, ",\n")
        len = appendAst(ref buffer[0], len, "            returnsValue: ")
        len = appendBoolLiteral(ref buffer[0], len, returnsValue)
        len = appendAst(ref buffer[0], len, ",\n")
        len = appendAst(ref buffer[0], len, "        }\n")
    }
    len = appendAst(ref buffer[0], len, "    }\n\n")
    len = appendAst(ref buffer[0], len, "    return {\n")
    len = appendAst(ref buffer[0], len, "        handler: \"\",\n")
    len = appendAst(ref buffer[0], len, "        method: \"\",\n")
    len = appendAst(ref buffer[0], len, "        path: \"\",\n")
    len = appendAst(ref buffer[0], len, "        permission: \"\",\n")
    len = appendAst(ref buffer[0], len, "        auditCode: \"\",\n")
    len = appendAst(ref buffer[0], len, "        pathParamCount: 0,\n")
    len = appendAst(ref buffer[0], len, "        paramCount: 0,\n")
    len = appendAst(ref buffer[0], len, "        critical: false,\n")
    len = appendAst(ref buffer[0], len, "        returnsValue: false,\n")
    len = appendAst(ref buffer[0], len, "    }\n")
    len = appendAst(ref buffer[0], len, "}\n\n")

    len = appendAst(ref buffer[0], len, "func getGeneratedAdminRouteHandler(index: s32)->string\n{\n")
    len = appendAst(ref buffer[0], len, "    switch index\n    {\n")
    for var routeIndex = 0; routeIndex < g_AdminRouteCount; routeIndex += 1
    {
        let route = g_AdminRoutes[routeIndex]
        len = appendAst(ref buffer[0], len, "        case ")
        len = appendS32Literal(ref buffer[0], len, routeIndex)
        len = appendAst(ref buffer[0], len, ": return \"")
        len = appendAst(ref buffer[0], len, route.handlerName)
        len = appendAst(ref buffer[0], len, "\"\n")
    }
    len = appendAst(ref buffer[0], len, "    }\n\n")
    len = appendAst(ref buffer[0], len, "    return \"\"\n")
    len = appendAst(ref buffer[0], len, "}\n\n")

    len = appendAst(ref buffer[0], len, "func getGeneratedAdminRouteAuditCode(index: s32)->string\n{\n")
    len = appendAst(ref buffer[0], len, "    switch index\n    {\n")
    for var routeIndex = 0; routeIndex < g_AdminRouteCount; routeIndex += 1
    {
        let route = g_AdminRoutes[routeIndex]
        len = appendAst(ref buffer[0], len, "        case ")
        len = appendS32Literal(ref buffer[0], len, routeIndex)
        len = appendAst(ref buffer[0], len, ": return \"")
        len = appendAst(ref buffer[0], len, route.auditCode)
        len = appendAst(ref buffer[0], len, "\"\n")
    }
    len = appendAst(ref buffer[0], len, "    }\n\n")
    len = appendAst(ref buffer[0], len, "    return \"\"\n")
    len = appendAst(ref buffer[0], len, "}\n\n")

    len = appendAst(ref buffer[0], len, "func getGeneratedAdminRoutePathParamCount(index: s32)->s32\n{\n")
    len = appendAst(ref buffer[0], len, "    switch index\n    {\n")
    for var routeIndex = 0; routeIndex < g_AdminRouteCount; routeIndex += 1
    {
        let route = g_AdminRoutes[routeIndex]
        len = appendAst(ref buffer[0], len, "        case ")
        len = appendS32Literal(ref buffer[0], len, routeIndex)
        len = appendAst(ref buffer[0], len, ": return ")
        len = appendS32Literal(ref buffer[0], len, countPathParams(route.path))
        len = appendAst(ref buffer[0], len, "\n")
    }
    len = appendAst(ref buffer[0], len, "    }\n\n")
    len = appendAst(ref buffer[0], len, "    return 0\n")
    len = appendAst(ref buffer[0], len, "}\n\n")

    len = appendAst(ref buffer[0], len, "func getGeneratedAdminRouteParamCount(index: s32)->s32\n{\n")
    len = appendAst(ref buffer[0], len, "    switch index\n    {\n")
    for var routeIndex = 0; routeIndex < g_AdminRouteCount; routeIndex += 1
    {
        let route    = g_AdminRoutes[routeIndex]
        let typeFunc = assume cast (*const TypeInfoFunc, route.type)
        len = appendAst(ref buffer[0], len, "        case ")
        len = appendS32Literal(ref buffer[0], len, routeIndex)
        len = appendAst(ref buffer[0], len, ": return ")
        len = appendS32Literal(ref buffer[0], len, cast(s32, typeFunc.parameters.count))
        len = appendAst(ref buffer[0], len, "\n")
    }
    len = appendAst(ref buffer[0], len, "    }\n\n")
    len = appendAst(ref buffer[0], len, "    return 0\n")
    len = appendAst(ref buffer[0], len, "}\n\n")

    len = appendAst(ref buffer[0], len, "func isGeneratedAdminRouteCritical(index: s32)->bool\n{\n")
    len = appendAst(ref buffer[0], len, "    switch index\n    {\n")
    for var routeIndex = 0; routeIndex < g_AdminRouteCount; routeIndex += 1
    {
        let route = g_AdminRoutes[routeIndex]
        len = appendAst(ref buffer[0], len, "        case ")
        len = appendS32Literal(ref buffer[0], len, routeIndex)
        len = appendAst(ref buffer[0], len, ": return ")
        len = appendBoolLiteral(ref buffer[0], len, route.critical)
        len = appendAst(ref buffer[0], len, "\n")
    }
    len = appendAst(ref buffer[0], len, "    }\n\n")
    len = appendAst(ref buffer[0], len, "    return false\n")
    len = appendAst(ref buffer[0], len, "}\n\n")

    len = appendAst(ref buffer[0], len, "func generatedAdminRouteReturnsValue(index: s32)->bool\n{\n")
    len = appendAst(ref buffer[0], len, "    switch index\n    {\n")
    for var routeIndex = 0; routeIndex < g_AdminRouteCount; routeIndex += 1
    {
        let route        = g_AdminRoutes[routeIndex]
        let typeFunc     = assume cast (*const TypeInfoFunc, route.type)
        let returnsValue = typeFunc.returnType != null and typeFunc.returnType != void
        len = appendAst(ref buffer[0], len, "        case ")
        len = appendS32Literal(ref buffer[0], len, routeIndex)
        len = appendAst(ref buffer[0], len, ": return ")
        len = appendBoolLiteral(ref buffer[0], len, returnsValue)
        len = appendAst(ref buffer[0], len, "\n")
    }
    len = appendAst(ref buffer[0], len, "    }\n\n")
    len = appendAst(ref buffer[0], len, "    return false\n")
    len = appendAst(ref buffer[0], len, "}\n\n")

    len = appendAst(ref buffer[0], len, "func findGeneratedAdminRoute(method: string, path: string)->s32\n{\n")
    for var routeIndex = 0; routeIndex < g_AdminRouteCount; routeIndex += 1
    {
        let route = g_AdminRoutes[routeIndex]
        len = appendAst(ref buffer[0], len, "    if method == \"")
        len = appendAst(ref buffer[0], len, route.method)
        len = appendAst(ref buffer[0], len, "\" and path == \"")
        len = appendAst(ref buffer[0], len, route.path)
        len = appendAst(ref buffer[0], len, "\" {\n        return ")
        len = appendS32Literal(ref buffer[0], len, routeIndex)
        len = appendAst(ref buffer[0], len, "\n    }\n")
    }
    len = appendAst(ref buffer[0], len, "    return -1\n")
    len = appendAst(ref buffer[0], len, "}\n\n")

    len = appendAst(ref buffer[0], len, "func countCriticalAdminRoutes()->s32\n{\n")
    len = appendAst(ref buffer[0], len, "    var count: s32\n")
    for var routeIndex = 0; routeIndex < g_AdminRouteCount; routeIndex += 1
    {
        let route = g_AdminRoutes[routeIndex]
        if route.critical
        {
            len = appendAst(ref buffer[0], len, "    count += 1\n")
        }
    }
    len = appendAst(ref buffer[0], len, "    return count\n")
    len = appendAst(ref buffer[0], len, "}\n")

    let source = cast(string, Swag.makeSlice(ref buffer[0], len))
    itf.compileString(source)
}

#test
{
    Swag.require(GeneratedAdminRouteCount == 4)
    Swag.require(countCriticalAdminRoutes() == 2)

    let usersIndex = findGeneratedAdminRoute("GET", "/tenants/:tenantId/users")
    Swag.require(usersIndex != -1)
    let users = getGeneratedAdminRoute(usersIndex)
    Swag.require(users.handler == "listTenantUsers")
    Swag.require(users.method == "GET")
    Swag.require(users.path == "/tenants/:tenantId/users")
    Swag.require(users.permission == "tenant.read")
    Swag.require(users.auditCode == "tenant.users.list")
    Swag.require(users.pathParamCount == 1)
    Swag.require(users.paramCount == 2)
    Swag.require(not users.critical)
    Swag.require(users.returnsValue)

    let rotateIndex = findGeneratedAdminRoute("POST", "/tenants/:tenantId/rotate-api-keys")
    Swag.require(rotateIndex != -1)
    let rotate = getGeneratedAdminRoute(rotateIndex)
    Swag.require(rotate.handler == "rotateTenantApiKeys")
    Swag.require(rotate.method == "POST")
    Swag.require(rotate.path == "/tenants/:tenantId/rotate-api-keys")
    Swag.require(rotate.permission == "tenant.write")
    Swag.require(rotate.auditCode == "tenant.keys.rotate")
    Swag.require(rotate.pathParamCount == 1)
    Swag.require(rotate.paramCount == 3)
    Swag.require(rotate.critical)
    Swag.require(rotate.returnsValue)

    let deliveryIndex = findGeneratedAdminRoute("POST", "/billing/invoice-delivery")
    Swag.require(deliveryIndex != -1)
    let delivery = getGeneratedAdminRoute(deliveryIndex)
    Swag.require(delivery.handler == "setInvoiceDelivery")
    Swag.require(delivery.pathParamCount == 0)
    Swag.require(delivery.paramCount == 3)
    Swag.require(not delivery.critical)
    Swag.require(delivery.returnsValue)

    let rebuildIndex = findGeneratedAdminRoute("POST", "/internal/search/rebuild-cache")
    Swag.require(rebuildIndex != -1)
    let rebuild = getGeneratedAdminRoute(rebuildIndex)
    Swag.require(rebuild.handler == "rebuildSearchCache")
    Swag.require(rebuild.permission == "ops.write")
    Swag.require(rebuild.auditCode == "search.cache.rebuild")
    Swag.require(rebuild.pathParamCount == 0)
    Swag.require(rebuild.paramCount == 2)
    Swag.require(rebuild.critical)
    Swag.require(not rebuild.returnsValue)

    let missing = getGeneratedAdminRoute(99)
    Swag.require(missing.handler == "")
    Swag.require(findGeneratedAdminRoute("DELETE", "/missing") == -1)
}

#test
{
    let listReq: AdminRouteRequest_listTenantUsers =
        {
        tenantId: 42,
        includeSuspended: true
        }

    let rotateReq: AdminRouteRequest_rotateTenantApiKeys =
        {
        tenantId: 12,
        actorEmail: "ops@tenant.test",
        forceRevoke: true
        }

    let deliveryReq: AdminRouteRequest_setInvoiceDelivery =
        {
        tenantId: 7,
        billingEmail: "billing@tenant.test",
        sendCopyToOps: true
        }

    Swag.require(invokeAdminRoute_listTenantUsers(listReq) == 47)
    Swag.require(invokeAdminRoute_rotateTenantApiKeys(rotateReq))

    let receipt = invokeAdminRoute_setInvoiceDelivery(deliveryReq)
    Swag.require(receipt.updated)
    Swag.require(receipt.recipientCount == 2)
}

#test
{
    RebuildCacheCalls = 0
    RebuildLastFull   = false
    RebuildLastIndex  = ""

    let rebuildReq: AdminRouteRequest_rebuildSearchCache =
        {
        indexName: "catalog-search",
        full: true
        }

    invokeAdminRoute_rebuildSearchCache(rebuildReq)

    Swag.require(RebuildCacheCalls == 1)
    Swag.require(RebuildLastFull)
    Swag.require(RebuildLastIndex == "catalog-search")
}
