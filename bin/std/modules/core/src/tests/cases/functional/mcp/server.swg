#global if #command == Swag.CompilerCommand.Test
#global private

struct Echo
{
    text: String
}

func echo(input: string)->String fail
{
    let payload = try Mcp.decode!{Echo}(input, ["text"])
    defer Memory.delete(payload)
    return try Mcp.encode(deref payload)
}

func reject(_: string)->String fail
{
    fail Errors.BadParameterError{"tool refused"}
}

#test
{
    const Schema = #raw """{"type":"object"}"""
    let tools: [2] Mcp.Tool = [{"echo", "Echo text", Schema, ref echo}, {"reject", "Reject the call", Schema, ref reject}]
    var server = Mcp.Server{name: "test-server", tools: tools}

    let badJson = server.receive("{")
    Swag.require(Utf8.contains(badJson, "\"code\":-32700"))
    let badRequest = server.receive("[]")
    Swag.require(Utf8.contains(badRequest, "\"code\":-32600"))

    let init = server.receive(#raw """{"jsonrpc":"2.0","id":"start","method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}""")
    Swag.require(Utf8.contains(init, "\"id\":\"start\""))
    Swag.require(Utf8.contains(init, "\"protocolVersion\":\"2025-11-25\""))
    const List = #raw """{"jsonrpc":"2.0","id":2,"method":"tools/list"}"""
    Swag.require(Utf8.contains(server.receive(List), "\"code\":-32601"))
    Swag.require(server.receive(#raw """{"jsonrpc":"2.0","method":"notifications/initialized"}""").isEmpty())
    let listed = server.receive(List)
    Swag.require(Utf8.contains(listed, "\"name\":\"echo\",\"description\":\"Echo text\",\"inputSchema\":{\"type\":\"object\"}"))

    let called = server.receive(#raw """{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"echo","arguments":{"text":"one\ntwo"}}}""")
    Swag.require(Utf8.contains(called, "\"structuredContent\":{\"text\":\"one\\ntwo\"}"))
    Swag.require(not Utf8.contains(called, "\n"))

    let missing = server.receive(#raw """{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"echo"}}""")
    Swag.require(Utf8.contains(missing, "\"isError\":true"))
    Swag.require(Utf8.contains(missing, "Tool arguments need text"))

    let refused = server.receive(#raw """{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"reject"}}""")
    Swag.require(Utf8.contains(refused, "\"isError\":true"))
    Swag.require(Utf8.contains(refused, "tool refused"))

    let unknown = server.receive(#raw """{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"missing"}}""")
    Swag.require(Utf8.contains(unknown, "\"code\":-32602"))
}
