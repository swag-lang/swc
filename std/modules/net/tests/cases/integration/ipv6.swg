#global private
#global #[Swag.StrictSafety]

using Core

struct Ipv6HttpFixture
{
    #[Swag.View]
    server: *Http.Server
}

#[Swag.Trusted("The test starts this thread with the address of its fixture, and waits for it before the fixture ends")]
private func ipv6Fixture(thread: *const Threading.Thread)->*Ipv6HttpFixture
{
    return cast(*Ipv6HttpFixture, unwrap thread.userParam)
}

func serveIpv6Http(thread: *const Threading.Thread)
{
    let fixture    = ipv6Fixture(thread)
    var connection = expect fixture.server.accept()
    let request    = expect connection.readRequest()
    Swag.require(request.target == "/")
    expect connection.respond(200, cast([..] const u8, "ipv6"))
}

#[Swag.TestTag("integration.network")]
#test
{
    let loopback = IpAddress.ipv6([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1])
    var listener = expect TcpListener.listen({address: loopback, port: 0})
    let endpoint = expect listener.localAddress()
    Swag.require(endpoint.address.isIPv6() and endpoint.address.bytes[15] == 1)

    var client = expect TcpStream.connect(endpoint)
    var server = expect listener.accept()
    Swag.require(expect client.write(cast([..] const u8, "v6")) == 2)
    var bytes: [2] u8
    Swag.require(expect server.read(bytes) == 2 and cast(string, bytes[0 to ]) == "v6")

    var receiver = expect DatagramSocket.bind({address: loopback, port: 0})
    let target   = expect receiver.localAddress()
    var sender   = expect DatagramSocket.bind({address: loopback, port: 0})
    Swag.require(expect sender.sendTo(target, cast([..] const u8, "udp6")) == 4)
    var payload: [8] u8
    let datagram = expect receiver.receiveFrom(payload)
    Swag.require(datagram.endpoint.address.isIPv6() and not datagram.truncated)
    Swag.require(cast(string, payload[0 until datagram.count]) == "udp6")

    var httpServer = expect Http.Server.listen({address: loopback, port: 0})
    var fixture    = Ipv6HttpFixture{server: ref httpServer}
    var thread: Threading.Thread
    expect thread.init(ref serveIpv6Http, ref fixture)
    expect thread.start()
    let httpEndpoint = expect httpServer.localAddress()
    let httpTarget   = expect Url.parseHttp(Format.toString("http://[::1]:%/", httpEndpoint.port))
    let response     = expect Http.get(httpTarget.host, httpTarget.port, httpTarget.path, httpTarget.secure)
    thread.wait()
    Swag.require(response.status == 200 and cast(string, response.body.toSlice()) == "ipv6")
}
