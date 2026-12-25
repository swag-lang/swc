# Network Backlog

This backlog covers `std/modules/net`, measured against the networking libraries in the Go
standard library, .NET, Rust's standard library and de-facto crates, Python, and Zig.

Platform-specific operating-system bindings belong in [platform.portability.md](platform.portability.md).
Core cryptographic primitives remain in [std.core.md](std.core.md). [README.md](README.md) has the
whole layout.

## Entries

### std.net.003 — Add a cancellable DNS resolver

- Tags: #feature #robustness #concurrency #api #net
- Evidence: `Dns.resolve` blocks in the platform resolver and cannot be cancelled.
- Next: define a cancellable asynchronous contract and keep the synchronous API available.
- Done when: cancellation and completion have defined results and tests preserve resolver ordering,
  family filtering, named services, and failure handling on both hosts.

### std.net.004 — No non-blocking socket readiness API

- Tags: #feature #design #concurrency #api #net
- Next: add non-blocking sockets and readiness notification after the concurrency decision in
  language.parallelism.001. Keep the readiness mechanism separate from the blocking socket
  foundation.
- Done when: non-blocking sockets expose a documented readiness and cancellation contract that
  serves multiple connections without busy waiting, with tests for readable, writable, closed,
  and failed peers.
- Related: language.parallelism.001, std.core.028

### std.net.005 — Expose TLS for general TCP clients and servers

- Tags: #feature #design #security #api #net
- Evidence: `Http.get` and `Http.post` already use verified HTTPS through WinHTTP and libcurl.
  Raw TCP and the WebSocket server have no equivalent secure stream contract.
- Next: provide client and server TLS over the socket contract. Decide explicitly whether each
  platform binds its native provider or the project owns a portable implementation.
- Done when: client and server TLS operate over the socket contract with certificate
  validation, handshake and shutdown failures, and stream ownership stated, with local-peer
  tests for accepted and rejected credentials.

### std.net.006 — Align HTTP cancellation and whole-transfer deadlines

- Tags: #bug #robustness #api #linux #windows #net
- Evidence: `Http.Cancellation` interrupts a transfer on Linux, but Windows reads it between
  native calls only, so a blocked WinHTTP call ends at its phase timeout. `timeoutMs` bounds the
  whole transfer on Linux and each phase on Windows, and each redirect followed by
  `Http.Client` starts a new one.
- Next: close the WinHTTP request handle from the cancelling thread, and establish one deadline
  across the whole transfer and its redirects.
- Done when: local-server fixtures demonstrate equivalent cancellation and deadline behavior on
  both backends, including during a request upload and a silent response.
- Related: std.net.005

### std.net.008 — Support secure WebSocket transport

- Tags: #feature #security #api #net
- Next: add verified TLS transport to the WebSocket client and server after std.net.005.
- Done when: local `wss://` peers test credential validation, masked and fragmented frames,
  control frames, limits, and close handshakes over TLS.
- Related: std.net.005, std.net.006

### std.net.013 — Verify and bound the HTTP client session

- Tags: #feature #design #validate #robustness #windows #net
- Evidence: `Http.Client` and `Http.FetchQueue` are built and type-checked for Windows, but their
  cases ran on Linux only.
  It keeps up to eight idle libcurl handles without an idle lifetime, gives no per-origin
  connection limit, speaks HTTP/1.1 only, and has no explicit proxy or shutdown contract.
  [Go HTTP transport](https://github.com/golang/go/blob/master/src/net/http/transport.go)
- Next: run the module tests and the example `web1` on Windows, then decide which pool limits and protocol a page with
  many resources needs, from measurements.
- Done when: local peers exercise method semantics and connection reuse on both hosts, and idle
  eviction and pool shutdown have a documented contract.
- Related: std.net.006

### std.net.014 — Select and connect to a dual-stack host under one deadline

- Tags: #feature #robustness #concurrency #api #net
- Evidence: `Dns.resolve` returns candidate endpoints, and `TcpStream.connect` expects an
  already selected endpoint. The caller implements address fallback and timeout sharing.
  [Go dialer](https://github.com/golang/go/blob/master/src/net/dial.go)
- Next: add a host/service dial operation that orders or races IPv4 and IPv6 attempts under
  one deadline and retains actionable candidate errors.
- Done when: controlled DNS and peer fixtures cover family selection, an unavailable first
  address, deadline expiry, cancellation and closure of every losing connection.
- Related: std.net.003, std.net.004

### std.net.015 — Stream HTTP server bodies under a request deadline

- Tags: #feature #security #robustness #memory #api #net
- Evidence: `Http.ServerConnection` yields an owned body and sets a per-read idle timeout.
  The caller cannot consume a large upload incrementally or cap the entire request duration.
  [Go HTTP server timeouts](https://github.com/golang/go/blob/master/src/net/http/server.go)
- Next: provide a bounded request-body reader with explicit drain or close behavior and
  separate header, idle and whole-request deadlines.
- Done when: slow and interrupted local uploads release resources predictably, streamed
  Content-Length and chunked requests remain bounded, and connection reuse follows a documented
  rule after the handler reads only part of the body.
- Related: std.net.004, std.net.006

### std.net.017 — Know public suffixes and keep cookies across runs

- Tags: #feature #conformance #security #api #net
- Evidence: without its `isPublicSuffix` callback, `Http.CookieJar` refuses single-label domains
  only, so a site under `co.uk` can set a cookie for all of them. The jar lives in memory, and
  applies neither `SameSite` nor `HttpOnly`.
  [Go cookie jar](https://github.com/golang/go/blob/master/src/net/http/cookiejar/jar.go)
- Next: ship a public-suffix table, then define the persisted form of a jar.
- Done when: a two-label registry is refused by default, and a saved jar loads with its expired
  and session cookies left out.
- Related: std.net.013

### std.net.018 — Convert internationalized host names

- Tags: #bug #feature #conformance #i18n #net
- Evidence: `Url.escape` encodes non-ASCII text, and `Url.parseHttp` then rejects the host, so an
  address such as `http://münchen.de/` cannot be requested.
- Next: apply the UTS 46 mapping and Punycode to the host before a request.
- Done when: the published UTS 46 vectors pass and a mixed-script label keeps its ASCII form in
  the parsed target.

### std.net.019 — Cache HTTP responses

- Tags: #feature #optim #conformance #api #net
- Evidence: `Http.Client` fetches a resource again at every request and reads neither
  `Cache-Control`, `ETag` nor `Last-Modified`.
- Next: add an opt-in bounded memory cache to the client, with conditional requests.
- Done when: local peers show fresh hits, revalidation with 304, `no-store`, `Vary` and eviction
  under the size limit.
- Related: std.net.013

### std.net.020 — Order and stream the requests of a fetch queue

- Tags: #feature #optim #memory #api #net
- Evidence: `Http.FetchQueue` starts requests in the order they were added, limits them as a whole
  and not by host, keeps every body in memory and reports no progress.
- Next: let a caller put a request ahead of others, then deliver a large body to a file with its
  byte count as it arrives.
- Done when: a local server shows that a style sheet added late starts before waiting pictures, and
  that a download larger than the memory limit is written, reported and cancelled.
- Related: std.net.013
