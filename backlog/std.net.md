# Network Backlog

This backlog covers `bin/std/modules/net`, measured against the networking libraries in the Go
standard library, .NET, Rust's standard library and de-facto crates, Python, and Zig.

Platform-specific operating-system bindings belong in [platform.portability.md](platform.portability.md).
Core cryptographic primitives remain in [std.core.md](std.core.md). [README.md](README.md) has the
whole layout.

## Entries

### std.net.003 — Add a cancellable DNS resolver

- Evidence: `Dns.resolve` blocks in the platform resolver and cannot be cancelled.
- Next: define a cancellable asynchronous contract and keep the synchronous API available.
- Done when: cancellation and completion have defined results and tests preserve resolver ordering,
  family filtering, named services, and failure handling on both hosts.

### std.net.004 — No non-blocking socket readiness API

- Next: add non-blocking sockets and readiness notification after the concurrency decision in
  language.parallelism.001. Keep the readiness mechanism separate from the blocking socket
  foundation.
- Done when: non-blocking sockets expose a documented readiness and cancellation contract that
  serves multiple connections without busy waiting, with tests for readable, writable, closed,
  and failed peers.
- Related: language.parallelism.001, std.core.028

### std.net.005 — Expose TLS for general TCP clients and servers

- Evidence: `Http.get` and `Http.post` already use verified HTTPS through WinHTTP and libcurl.
  Raw TCP and the WebSocket server have no equivalent secure stream contract.
- Next: provide client and server TLS over the socket contract. Decide explicitly whether each
  platform binds its native provider or the project owns a portable implementation.
- Done when: client and server TLS operate over the socket contract with certificate
  validation, handshake and shutdown failures, and stream ownership stated, with local-peer
  tests for accepted and rejected credentials.

### std.net.006 — Align HTTP cancellation and whole-transfer deadlines

- Evidence: the Linux and Windows HTTP clients still differ in active cancellation and
  end-to-end deadline semantics.
- Next: establish one deadline across the whole transfer and define cancellation during request
  upload and response streaming.
- Done when: local-server fixtures demonstrate equivalent cancellation and deadline behavior on
  both backends and keep the existing redirect, streaming, and header bounds covered.
- Related: std.net.005

### std.net.008 — Support secure WebSocket transport

- Next: add verified TLS transport to the WebSocket client and server after std.net.005.
- Done when: local `wss://` peers test credential validation, masked and fragmented frames,
  control frames, limits, and close handshakes over TLS.
- Related: std.net.005, std.net.006

### std.net.013 — Expose a reusable HTTP client and request model

- Evidence: `Http.get` and `Http.post` create individual native transfers. Callers cannot own a
  shared connection pool or express HEAD, PUT, PATCH and DELETE through the same bounded API.
  POST currently requires an exact body length. [Go HTTP transport](https://github.com/golang/go/blob/master/src/net/http/transport.go)
- Next: define request methods, body length/replay policy and an owned client session with
  explicit per-origin pooling, response protocol, proxy and shutdown behavior. Keep the current
  one-shot operations as conveniences.
- Done when: local peers exercise method semantics, streamed request and response bodies,
  connection reuse, idle eviction and pool shutdown on both hosts without leaking credentials
  across origins or changing the existing payload bounds.
- Related: std.net.006

### std.net.014 — Select and connect to a dual-stack host under one deadline

- Evidence: `Dns.resolve` returns candidate endpoints, and `TcpStream.connect` expects an
  already selected endpoint. The caller implements address fallback and timeout sharing.
  [Go dialer](https://github.com/golang/go/blob/master/src/net/dial.go)
- Next: add a host/service dial operation that orders or races IPv4 and IPv6 attempts under
  one deadline and retains actionable candidate errors.
- Done when: controlled DNS and peer fixtures cover family selection, an unavailable first
  address, deadline expiry, cancellation and closure of every losing connection.
- Related: std.net.003, std.net.004

### std.net.015 — Stream HTTP server bodies under a request deadline

- Evidence: `Http.ServerConnection` yields an owned body and sets a per-read idle timeout.
  The caller cannot consume a large upload incrementally or cap the entire request duration.
  [Go HTTP server timeouts](https://github.com/golang/go/blob/master/src/net/http/server.go)
- Next: provide a bounded request-body reader with explicit drain or close behavior and
  separate header, idle and whole-request deadlines.
- Done when: slow and interrupted local uploads release resources predictably, streamed
  Content-Length and chunked requests remain bounded, and connection reuse follows a documented
  rule after the handler reads only part of the body.
- Related: std.net.004, std.net.006

### std.net.016 — Parse and resolve URI references without losing their encoding

- Evidence: `Url.parseHttp` returns host, port and a request target, and the module provides
  single-component percent encoding and decoding. Callers lack a structured query, raw/decoded
  component access and relative-reference resolution. [Go URL API](https://github.com/golang/go/blob/master/src/net/url/url.go)
- Next: define an owning URI/reference type that can preserve exact encoded bytes and resolve a
  relative reference against a base. Keep HTTP request-target validation explicit in its caller.
- Done when: tests cover empty versus absent components, repeated query keys, encoded slash,
  IPv6 authorities, dot segments and the RFC 3986 resolution examples, with stable round trips.
- Related: std.net.013

### std.net.017 — Scope optional HTTP cookie state to a client session

- Evidence: HTTP response headers retain repeated `Set-Cookie` fields, but the public transfer
  options have no portable cookie store or explicit persistence and redirect policy.
  [Go cookie jar](https://github.com/golang/go/blob/master/src/net/http/cookiejar/jar.go)
- Next: add an opt-in session cookie store with injected time and public-suffix policy. Define
  selection rules for host, path, expiry and secure transport and how they apply through redirects.
- Done when: local peers demonstrate setting and expiring cookies, rejecting invalid domains,
  and withholding secure or out-of-scope cookies, with matching behavior on both host backends.
- Related: std.net.013
