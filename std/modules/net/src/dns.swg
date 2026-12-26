#global public
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Core

// Selects the Internet Protocol address families returned by a DNS lookup.
enum AddressFamilyFilter
{
    Any      // Return IPv4 and IPv6 results in resolver order.
    IPv4     // Return only IPv4 results.
    IPv6     // Return only IPv6 results.
}

// Controls which address families a DNS lookup returns.
struct ResolveOptions
{
    public family: AddressFamilyFilter = .Any     // Address families included in the result.
}

// Resolves host names using the operating system's configured resolver.
namespace Dns
{
    // Resolves a host synchronously, preserving the operating-system address order.
    //
    // Resolution blocks in the platform resolver. The port is copied into each result; resolution
    // itself does not open a socket. An empty host fails with [[Core.Errors.BadParameterError]],
    // while a host that cannot be resolved fails with [[Net.NetworkError]].
    func resolve(host: string, port: u16 = 0, options: ResolveOptions = {})->Array!{SocketEndpoint} fail
    {
        try checkName(host)
        let ownedHost = String.from(host)
        var endpoints = try resolveNative(ownedHost.toString(), null, options)
        for ref endpoint in endpoints
        {
            endpoint.port = port
        }

        return endpoints
    }

    // Resolves a host and a named or numeric service using the operating-system resolver.
    //
    // Service names are interpreted by the host resolver's service database. Resolution blocks
    // in the platform resolver and cannot be cancelled; use a worker when the caller must remain
    // responsive. An empty host or service fails with [[Core.Errors.BadParameterError]], while
    // an unknown host or service fails with [[Net.NetworkError]].
    func resolve(host, service: string, options: ResolveOptions = {})->Array!{SocketEndpoint} fail
    {
        try checkName(host)
        try checkName(service)
        let ownedHost    = String.from(host)
        let ownedService = String.from(service)
        return try resolveNative(ownedHost.toString(), ownedService.buffer, options)
    }

    // The resolver reads zero-terminated text, so a name holding a zero byte would be cut short.
    private func checkName(name: string) fail
    {
        if name.count == 0 or Utf8.contains(name, 0_u8)
        {
            fail Errors.BadParameterError{}
        }
    }

    private func resolveNative(host: string, service: maybe [*] const u8, options: ResolveOptions)->Array!{SocketEndpoint} fail
    {
        let addresses = try NativeSocket.resolveAddresses(host, service, options.family)
        defer if addresses
        {
            NativeSocket.freeAddresses(addresses)
        }

        var endpoints: Array!{SocketEndpoint}
        var current = addresses
        while current
        {
            let item = current
            if item.ai_addr
            {
                endpoints.add(try NativeSocket.fromAddress(item.ai_addr))
            }

            current = item.ai_next
        }

        if endpoints.isEmpty()
        {
            fail NetworkError{"host name resolution returned no IP addresses", code: 0}
        }

        return endpoints
    }
}
