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

### std.net.005 — No TLS transport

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
