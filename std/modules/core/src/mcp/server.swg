#global namespace Mcp

// Describes a tool published by the local MCP server.
public struct Tool
{
    public
    {
        name:        string     // Stable name used in tool calls.
        description: string     // Purpose and observable side effects.
        inputSchema: string     // JSON Schema object describing the arguments, on one line.
        call:        func(string)->String fail     // Receives a borrowed JSON object and returns one compact JSON object. A failure becomes a tool error.
    }
}

// Encodes a record as a compact JSON object for a tool result.
public func encode(value: const any)->String fail
    where ends any ConcatBuffer.firstBucket
{
    var encoder: Serialization.Encoder!{Serialization.Write.Json}
    var buffer:  ConcatBuffer
    try encoder.writeAll(ref buffer, value)
    return buffer.moveToString()
}

// Decodes a tool argument object as a record. Missing optional fields retain their defaults.
//
// Fields named in `required` must be present. The caller owns the returned allocation and releases
// it with [[Core.Memory.delete]].
public func decode!{T}(input: string, required: [..] const string = [])->*T fail
    where result from nothing
    where ends any Array!{Serialization.UnknownField}
    where drops T
{
    if required.count
    {
        var reader: Serialization.Read.Json
        try reader.startRead(input)
        discard try reader.beginStruct(null, null)
        for key in required
        {
            if (try reader.objectPropertySource(key)) == null
            {
                fail Errors.BadParameterError{Errors.mkString(Format.toString("Tool arguments need %", key))}
            }
        }
    }

    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    return try decoder.readAll!{T}(input)
}

// Serves MCP messages over redirected standard input and output until input closes.
//
// Tool handlers run serially on the calling thread. When supplied, `pump` runs between input
// polls. It returns true while its event loop needs more turns and false to wait for input.
// The server accepts one UTF-8 JSON object per line, up to 1 MiB, and reserves standard output
// for protocol messages. Transport failures are reported to the caller.
public func serve(name: string, tools: [..] const Tool, pump: maybe func()->bool = null) fail
{
    Console.silent(true)
    defer Console.silent(false)

    var server = Server{name: name, tools: tools}
    var buffer:  [4096] u8
    var line:    String
    var tooLong: bool
    for
    {
        let polling = pump != null and pump()
        let count   = try readInput(buffer, polling)
        if count < 0
        {
            return
        }

        for byte in buffer[until cast(u64, count)]
        {
            if byte == '\n'
            {
                let response = tooLong ? rpcError("null", -32700, "MCP message exceeds 1 MiB") : server.receive(line)
                if not response.isEmpty()
                {
                    try writeOutput(response)
                    try writeOutput("\n")
                }

                line.clear()
                tooLong = false
            }
            else if not tooLong
            {
                if line.count == 1024 * 1024
                {
                    tooLong = true
                }
                else
                {
                    line.append(byte)
                }
            }
        }
    }
}

struct Server
{
    name:       string
    tools:      [..] const Tool
    negotiated: bool
    ready:      bool
}

impl Server
{
    mtd receive(line: string)->String
    {
        var request: Serialization.Read.Json
        let nodes = catch request.indexValues(line, 65536) { return rpcError("null", -32700, "Parse error") }
        if nodes[0].kind != .Object
        {
            return rpcError("null", -32600, "Invalid Request")
        }

        catch request.startRead(line) { return rpcError("null", -32700, "Parse error") }
        discard catch request.beginStruct(null, null) { return rpcError("null", -32600, "Invalid Request") }
        let version = jsonString(property(ref request, "jsonrpc") orelse "")
        let method  = jsonString(property(ref request, "method") orelse "")
        let id      = property(ref request, "id")
        let params  = property(ref request, "params") orelse "{}"
        if version != "2.0" or method.isEmpty()
        {
            return rpcError("null", -32600, "Invalid Request")
        }

        if not id
        {
            if .negotiated and method == "notifications/initialized"
            {
                .ready = true
            }

            return {}
        }

        let replyId = id orelse ""
        if not validId(replyId)
        {
            return rpcError("null", -32600, "Invalid Request")
        }

        switch method.toString()
        {
        case "initialize" where not .negotiated:
            var arguments: Serialization.Read.Json
            catch arguments.startRead(params) { return rpcError(replyId, -32602, "Invalid params") }
            discard catch arguments.beginStruct(null, null) { return rpcError(replyId, -32602, "Invalid params") }
            let protocol = jsonString(property(ref arguments, "protocolVersion") orelse "")
            if protocol.isEmpty()
            {
                return rpcError(replyId, -32602, "Initialize needs a protocol version")
            }

            const LatestVersion = "2025-11-25"
            let selected = protocol == "2025-06-18" ? protocol.toString() : LatestVersion

            .negotiated = true
            return rpcResult(replyId, Format.toString(#raw """{"protocolVersion":"%","capabilities":{"tools":{}},"serverInfo":{"name":%,"version":"1.0.0"}}""", selected, quote(.name)))

        case "ping":
            return rpcResult(replyId, "{}")

        case "tools/list" where .ready:
            var result = String.from(#raw """{"tools":[""")
            for tool, index in .tools
            {
                if index
                {
                    result.append(','_u8)
                }

                result.appendFormat(#raw """{"name":%,"description":%,"inputSchema":%}""", quote(tool.name), quote(tool.description), Latin1.trim(tool.inputSchema))
            }

            result.append("]}")
            return rpcResult(replyId, result)

        case "tools/call" where .ready:
            return .callTool(replyId, params)

        default:
            return rpcError(replyId, -32601, "Method not found")
        }
    }

    private mtd callTool(id, params: string)->String
    {
        var reader: Serialization.Read.Json
        catch reader.startRead(params) { return rpcError(id, -32602, "Invalid params") }
        discard catch reader.beginStruct(null, null) { return rpcError(id, -32602, "Invalid params") }
        let name = jsonString(property(ref reader, "name") orelse "")
        let args = property(ref reader, "arguments") orelse "{}"
        if name.isEmpty() or args.count == 0 or args[0] != '{'
        {
            return rpcError(id, -32602, "Tool calls need a name and an arguments object")
        }

        for tool in .tools where tool.name == name
        {
            let result = catch tool.call(args) as error
            {
                return rpcResult(id, Format.toString(#raw """{"isError":true,"content":[{"type":"text","text":%}]}""", quote(Errors.message(error))))
            }

            return rpcResult(id, Format.toString(#raw """{"content":[{"type":"text","text":%}],"structuredContent":%}""", quote(result), result))
        }

        return rpcError(id, -32602, "Unknown tool")
    }
}

private func validId(value: string)->bool
{
    if value.count == 0
    {
        return false
    }

    if value[0] == '"'
    {
        return true
    }

    let number = catch StrConv.parseS64(value) { return false }
    return not number.ovf and number.eat == value.count
}

private func property(reader: *Serialization.Read.Json, name: string)->maybe string
    => catch reader.objectPropertySource(name) { return null }

private func jsonString(value: string)->String
{
    if value.count == 0 or value[0] != '"'
    {
        return {}
    }

    var reader: Serialization.Read.Json
    catch reader.startRead(value) { return {} }
    var result: String
    catch reader.readString(ref result) { return {} }
    return result
}

private func quote(value: string)->String
{
    var buffer: ConcatBuffer
    var writer = Serialization.Write.Json{output: ref buffer}
    writer.writeString(value)
    return writer.invalidUtf8 ? String.from("\"Invalid UTF-8\"") : buffer.moveToString()
}

private func rpcResult(id, result: string)->String
    => Format.toString(#raw """{"jsonrpc":"2.0","id":%,"result":%}""", id, result)

private func rpcError(id: string, code: s32, message: string)->String
    => Format.toString(#raw """{"jsonrpc":"2.0","id":%,"error":{"code":%,"message":%}}""", id, code, quote(message))
