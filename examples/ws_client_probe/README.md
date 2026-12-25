# WebSocket client opening helpers and owned session

This native loopback example owns one TCP connection. It verifies the opening
with `exchange_client_opening`, sends one masked UTF-8 text frame using
`encode_client_text`, and checks the exact reply with `decode_client_text`.
The checker runs two exchanges: a Ping/Pong followed by a client-initiated
Close (1000), and a server-initiated Close (1000) with reason `catalog complete`.
In the second exchange the client checks the exact Close payload, echoes it
with a fresh mask, and releases TCP. The independent Python peer verifies the
received text, close code, and reason. Both programs have short deadlines.

Reproduce with MoonBit, OpenSSL CLI, and an already-installed Python 3.11+ and
`websockets` (verified with 16.0). The Python library is only the independent
verification peer, not a framework or example build dependency.

```sh
moon build examples/ws_client_probe --target native --frozen --deny-warn -j 1
python3 examples/ws_client_probe/check.py _build/native/debug/build/examples/ws_client_probe/ws_client_probe.exe
```

The checker also runs an owned `ws.ClientSession` in each normal close
direction. On exactly one connection per run, it receives an immediate
greeting, exchanges two text messages and a binary message, and reassembles
the second UTF-8 text response split across frames while answering the peer's
Ping before the remaining fragment is sent. The peer checks the text and
binary values, then receives an outgoing UTF-8 document split across two
frames and a binary attachment of exactly two 64 KiB frames, verifies the
reassembled bytes and sends receipts. It checks the final close code and reason. The client releases the
connection after the normal handshake.

The same owned exchanges also run over verified WSS using a temporary CA
and localhost DNS SAN. The peer records the original SNI and no negotiated
ALPN; the client completes the WebSocket and TLS shutdown, with no plaintext
fallback.

The peer binds to an ephemeral 127.0.0.1 port and passes that port to the
example. The original two fixed helper exchanges remain unchanged; the new
owned session is a direct plaintext or verified WSS single-owner API, with optional stateless compression, not keepalive or reconnect support.

The checker also runs explicit stateless permessage-deflate sessions on WS
and WSS. A Python extension wrapper counts actual encoded/decoded RSV1
frames and verifies both no-context flags, not merely the presence of an
extension name. The same ordinary messages, compressed outgoing document and
attachment, fragmented incoming text with Pong and normal close are checked.

The owned Ping case queues two peer messages before Pong and preserves a
partial third message until its continuation arrives after Pong.

The owned subprotocol case requires `catalog.v2` and verifies the selected
protocol, application reply, and normal close with the Python peer over
both direct WS and custom-CA verified WSS (including original DNS SNI).

The subprotocol case also runs with required stateless compression on both
WS and WSS, checking the two reset flags and actual compressed text frames.

The independent TLS peer also verifies a rolling upgrade: the client offers
`catalog.v2, catalog.v1`, the peer selects `catalog.v1`, and one verified
connection carries the v1 catalog exchange and normal close.


Use `--authenticated-multi-only` to check the protected rolling-upgrade
variant. One verified WSS opening sends exactly one synthetic bearer field
and the ordered `catalog.v2, catalog.v1` offers. The independent Python peer
selects v1, verifies the catalog exchange and normal Close, and sees no
compression offer. The same check also exercises the unauthenticated
multi-offer opening.

The owned session also reads the validated Close code and reason through
`peer_close()`. Use `--peer-close-only` after the executable path in the
checker above to verify code 1000 and the exact UTF-8 reason
`catalog complete: 書架` over both WS and verified WSS.


Run the checker with `--authenticated-only` after the executable path
to verify a single direct WSS connection with a synthetic bearer token.
An independent Python peer checks the authorization field before Upgrade,
then confirms the exact catalog reply and normal Close on the same verified
socket. The fixture does not take a real credential.


Use `--authenticated-protocol-only` to verify a gateway-style opening
that requires a synthetic bearer token and `catalog.v2` together with
stateless compression. The independent WSS peer checks authorization before
Upgrade, both no-context flags and compressed frames in each direction,
then an exact catalog exchange and normal close. The focused check also
runs the corresponding unauthenticated WS and compressed WSS cases.

### Verify a text-only subscriber's Close

With the native executable above, run:

```sh
python3 -B examples/ws_client_probe/check.py _build/native/debug/build/examples/ws_client_probe/ws_client_probe.exe --text-feed-only
```

The same subscriber processes one book preview per connection. An independent
localhost peer sends four valid messages in separate sessions and checks the
client's Close; the subscriber verifies the peer's echoed code and UTF-8 reason:

| Delivery | Expected client result |
| --- | --- |
| Book preview at the 24-byte application limit | Acknowledges `shown`, then Close 1000 |
| Binary notice (even when its bytes are valid UTF-8) | Close 1003, unsupported type |
| Text for a different topic | Close 1008, application policy |
| Book preview one UTF-8 byte over the limit | Close 1009, too big for this subscriber |

The 24-byte limit belongs to this preview application, not the WebSocket
transport. No automatic Close policy or reconnect is added.

### Verify client-initiated application Close over WSS

After the native example build above, run:

```sh
python3 -B examples/ws_client_probe/check.py _build/native/debug/build/examples/ws_client_probe/ws_client_probe.exe --application-close-only
```

After a catalog request and receipt on one verified localhost WSS connection,
the independent Python peer sees client Close code 4001, the exact UTF-8
reason `catalog complete: 書架`, and completes the handshake. The example
reads back the peer's exact echo. The original `--authenticated-only` mode
still checks default code 1000 with no reason.


## Direct trusted IPv6 loopback

For a trusted plaintext WebSocket endpoint, use
`ClientSession::connect("[::1]", port=8080)`. The port is a separate
argument, and the Host field retains the IPv6 brackets. The client makes
one numeric connection attempt; it does not resolve DNS or fall back to IPv4.
Verify it against an independent IPv6-only Python standard-library peer:

```sh
moon build examples/ws_client_probe --target native --frozen --deny-warn
python3 -B examples/ws_client_probe/ipv6_smoke.py _build/native/debug/build/examples/ws_client_probe/ws_client_probe.exe
```

The three small sessions check basic direct WS, a required catalog subprotocol,
and explicit stateless compression. Each observes one opening to `::1`, the
exact bracketed Host and path/query, greeting and text receipt, masked Close
1000 with reason `done`, its peer echo and TCP EOF without redial. Verified
WSS remains DNS-only, and bearer credentials are not sent in plaintext.

## Direct trusted DNS loopback

`ClientSession::connect("localhost", port=8080)` can connect to an IPv4-only
service even when the OS prefers IPv6 for the DNS name. The independent
standard-library peer binds the matching IPv6 port without listening and
serves only on IPv4. It checks one Upgrade with the exact `localhost` Host,
the catalog greeting and receipt, and normal Close 1000 without redialing
the successful application connection. No external DNS or endpoint is used.

```sh
moon build examples/ws_client_probe --target native --frozen --deny-warn
python3 -B examples/ws_client_probe/ipv6_smoke.py _build/native/debug/build/examples/ws_client_probe/ws_client_probe.exe --localhost
```

Only a failed initial TCP connect can select one opposite-family DNS result.
A numeric connection remains a single attempt; no Upgrade or application
message is repeated, and the verified WSS policy is unchanged.
