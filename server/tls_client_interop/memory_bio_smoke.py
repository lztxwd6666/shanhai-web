#!/usr/bin/env python3
"""Explicit loopback-only feasibility smoke for a verified h2 TLS client."""
import argparse
import ctypes
import ctypes.util
from pathlib import Path
import os
import select
import socket
import ssl
import subprocess
import tempfile
import time


NODE_LISTEN = """
function fixtureListen(server, expectedExchanges) {
  const assert = require("node:assert/strict");
  server.listen(0, process.argv[5], () => {
    if (process.argv[4] !== "proxy") {
      console.log(server.address().port);
      return;
    }
    const http = require("node:http");
    const net = require("node:net");
    const proxy = http.createServer();
    let connects = 0;
    proxy.on("connect", (req, downstream, head) => {
      assert.ok(++connects <= expectedExchanges);
      assert.equal(req.url, "localhost:443");
      assert.equal(req.headers.host, "localhost:443");
      assert.deepEqual(Object.keys(req.headers), ["host"]);
      assert.equal(head.length, 0);
      const upstream = net.connect(server.address().port, "127.0.0.1", () => {
        downstream.write("HTTP/1.1 200 Connection Established\\r\\n\\r\\n");
        upstream.pipe(downstream);
        downstream.pipe(upstream);
      });
      downstream.once("close", () => upstream.destroy());
      upstream.once("close", () => downstream.end());
    });
    server.once("close", () => proxy.close());
    proxy.listen(0, "127.0.0.1", () => console.log(proxy.address().port));
  });
}
"""

NODE_PEER = """
const tls = require("node:tls");
const fs = require("node:fs");
const protocol = process.argv[3];
const server = tls.createServer({
  key: fs.readFileSync(process.argv[1]),
  cert: fs.readFileSync(process.argv[2]),
  minVersion: process.argv[11] === "tls12" ? "TLSv1.2" : "TLSv1.3",
  maxVersion: process.argv[11] === "tls12" ? "TLSv1.2" : "TLSv1.3",
  ALPNProtocols: protocol === "none" ? [] : [protocol],
});
server.once("secureConnection", socket => {
  if (socket.alpnProtocol !== (protocol === "none" ? false : protocol) || socket.servername !== "localhost") {
    throw new Error("unexpected ALPN or SNI");
  }
  if (protocol === "h2" && process.argv[9] === "cn-only") {
    socket.on("data", () => { throw new Error("unexpected application data"); });
    socket.once("close", () => {
      console.log("verified-peer-flight h2 localhost");
      server.close();
    });
    return;
  }
  if (protocol === "http/1.1" || protocol === "none") {
    if (process.argv[8] === "default-client" && process.argv[14] === "post") {
      const large = process.argv[7] === "large";
      const expected = large ? Buffer.alloc(20480, "x") : Buffer.from('{"book":7}');
      if (large) {
        expected.write("catalog:");
        expected.write("done", 20476);
      }
      let received = Buffer.alloc(0);
      socket.on("data", data => {
        received = Buffer.concat([received, data]);
        const split = received.indexOf("\\r\\n\\r\\n");
        if (split < 0 || received.length - split - 4 < expected.length) return;
        const lines = received.subarray(0, split).toString("ascii").split("\\r\\n");
        const assert = require("node:assert/strict");
        assert.equal(lines.shift(), "POST /catalog HTTP/1.1");
        const fields = Object.fromEntries(lines.map(line => {
          const colon = line.indexOf(":");
          return [line.slice(0, colon).toLowerCase(), line.slice(colon + 1).trim()];
        }));
        assert.equal(fields.host, process.argv[4] === "proxy" ? "localhost" : "localhost:" + server.address().port);
        assert.equal(fields["content-type"], large ? "application/octet-stream" : "application/json");
        assert.equal(fields["content-length"], String(expected.length));
        assert.equal(fields.accept, "application/json, text/plain;q=0.5");
        assert.equal(fields["transfer-encoding"], undefined);
        assert.deepEqual(received.subarray(split + 4), expected);
        if (process.argv[13] === "close-post") {
          socket.end();
        } else socket.write("HTTP/1.1 201 Created\\r\\nContent-Length: 5\\r\\n\\r\\nsaved");
        socket.once("close", () => {
          console.log("verified-peer-flight " + protocol + " localhost");
          server.close();
        });
      });
      return;
    }

    let request = "";
    let count = 0;
    socket.on("data", data => {
      request += data.toString("ascii");
      if (!request.endsWith("\\r\\n\\r\\n")) return;
      const cookie = count === 1 ? "Cookie: theme=light\\r\\n" : "";
      const authority = process.argv[4] === "proxy" ? "localhost" : "localhost:" + server.address().port;
      if (request !== "GET /catalog HTTP/1.1\\r\\nHost: " + authority + "\\r\\nAccept-Encoding: identity\\r\\n" + cookie + "\\r\\n") {
        throw new Error("unexpected adopted request");
      }
      if (process.argv[12] === "raw-eof") {
        socket.write("HTTP/1.1 200 OK\\r\\nConnection: close\\r\\n\\r\\nbooks", () => socket.destroy());
        socket.once("close", () => {
          console.log("verified-peer-flight " + protocol + " localhost");
          server.close();
        });
        return;
      }
      if (process.argv[10] === "delay") {
        const timer = setTimeout(() => socket.write("HTTP/1.1 200 OK\\r\\nContent-Length: 5\\r\\n\\r\\nbooks"), 2000);
        socket.once("close", () => {
          clearTimeout(timer);
          console.log("verified-peer-flight " + protocol + " localhost");
          server.close();
        });
        return;
      }
      socket.write("HTTP/1.1 200 OK\\r\\nTransfer-Encoding: chunked\\r\\n" + (count === 0 ? "Set-Cookie: theme=light\\r\\n" : "") + "\\r\\n5\\r\\nbooks\\r\\n0\\r\\n\\r\\n");
      request = "";
      if (++count === (process.argv[4] === "proxy" ? 1 : 2)) {
        console.log("verified-peer-flight " + protocol + " localhost");
        socket.once("close", () => server.close());
      }
    });
    return;
  }
  console.log("verified-peer-flight " + protocol + " localhost");
  socket.end();
  server.close();
});
fixtureListen(server, 1);
"""


NODE_H2_PEER = """
const assert = require("node:assert/strict");
const h2 = require("node:http2");
const fs = require("node:fs");
const server = h2.createSecureServer({
  key: fs.readFileSync(process.argv[1]),
  cert: fs.readFileSync(process.argv[2]),
  minVersion: process.argv[11] === "tls12" ? "TLSv1.2" : "TLSv1.3",
  maxVersion: process.argv[11] === "tls12" ? "TLSv1.2" : "TLSv1.3",
  allowHTTP1: false,
});
const mode = process.argv[3];
const redirect = mode.startsWith("redirect-");
const resolveOrigin = process.argv[4] === "origin";
const expectedExchanges = redirect ? 2 : 1;
const defaultClient = process.argv[8] === "default-client";
let exchanges = 0;
let closedSessions = 0;
let firstSession;
server.on("stream", (stream, fields) => {
  const exchange = ++exchanges;
  assert.ok(exchange <= expectedExchanges);
  if (exchange === 1) firstSession = stream.session;
  else assert.notEqual(firstSession, stream.session);
  assert.equal(stream.session.socket.alpnProtocol, "h2");
  assert.equal(stream.session.socket.servername, "localhost");
  const asset = mode.startsWith("asset-");
  const method = asset || (defaultClient && redirect && exchange === 2 && mode === "redirect-head")
    ? "GET" : mode.replace(/^redirect-/, "").toUpperCase();
  const head = method === "HEAD";
  const post = method === "POST";
  assert.equal(fields[":method"], method);
  assert.equal(fields.accept, process.argv[6] === "accept"
    ? "application/json, text/plain;q=0.5" : undefined);
  assert.equal(fields[":scheme"], "https");
  const expectedAuthority = resolveOrigin
    ? "localhost:" + server.address().port : "localhost";
  assert.equal(fields[":authority"], expectedAuthority);
  const expectedPath = redirect
    ? (exchange === 1 ? "/library/old" : "/catalog?sort=title")
    : (asset ? "/assets/catalog.txt" : "/catalog");
  assert.equal(fields[":path"], expectedPath);
  if (defaultClient && redirect && exchange === 2) assert.equal(fields.cookie, "theme=light");
  let responseSubmitted = false;
  stream.session.once("close", () => {
    assert.ok(responseSubmitted, "client closed before the fixture submitted a response");
    if (++closedSessions === expectedExchanges) {
      console.log("shanhai h2 peer submitted a response and observed close");
      server.close();
    }
  });
  const parts = [];
  stream.on("data", chunk => parts.push(chunk));
  stream.on("end", () => {
    if (post && process.argv[7] === "large") {
      assert.equal(fields["content-type"], "application/octet-stream");
      assert.equal(fields["content-length"], "20480");
      const expected = Buffer.alloc(20480, "x");
      expected.write("catalog:");
      expected.write("done", 20476);
      assert.deepEqual(Buffer.concat(parts), expected);
    } else if (post) {
      assert.equal(fields["content-type"], "application/json");
      assert.equal(fields["content-length"], "10");
      assert.equal(Buffer.concat(parts).toString(), '{"book":7}');
    } else {
      assert.equal(Buffer.concat(parts).length, 0);
    }
    if (redirect && exchange === 1) {
      stream.respond({
        ":status": head ? 303 : 308,
        "location": "../catalog?sort=title",
        "content-length": "0",
        ...(defaultClient ? {"set-cookie": "theme=light; Secure"} : {}),
      }, {endStream: true});
      responseSubmitted = true;
      return;
    }
    if (asset) {
      const body = Buffer.alloc(mode === "asset-credit" ? 2_200_000 : 70_000, "x");
      body.write("catalog:");
      body.write("end\\n", body.length - 4);
      stream.respond({":status": 200, "content-length": String(body.length)});
      stream.end(body);
      responseSubmitted = true;
      return;
    }
    stream.respond({
      ":status": post ? 201 : 200,
      "content-length": head ? "42" : "5",
    }, {endStream: head});
    if (!head) stream.end(post ? "saved" : "books");
    responseSubmitted = true;
  });
});
fixtureListen(server, expectedExchanges);
"""


def verify_provider_symbols():
    provider = ctypes.util.find_library("ssl")
    if provider is None:
        raise RuntimeError("OpenSSL shared provider unavailable")
    lib = ctypes.CDLL(provider)
    for symbol in (
        "TLS_client_method",
        "SSL_set_connect_state",
        "SSL_CTX_set_default_verify_paths",
        "SSL_CTX_load_verify_locations",
        "SSL_CTX_set_verify",
        "SSL_set1_host",
        "SSL_ctrl",  # SNI through SSL_set_tlsext_host_name
        "SSL_set_alpn_protos",
        "SSL_get0_alpn_selected",
        "SSL_get_verify_result",
        "SSL_do_handshake",
        "BIO_read",
        "BIO_write",
    ):
        getattr(lib, symbol)


def verify_handshake(port, cert):
    ctx = ssl.create_default_context(cafile=str(cert))
    ctx.minimum_version = ssl.TLSVersion.TLSv1_3
    ctx.set_alpn_protocols(["h2"])
    assert ctx.verify_mode == ssl.CERT_REQUIRED and ctx.check_hostname
    incoming = ssl.MemoryBIO()
    outgoing = ssl.MemoryBIO()
    channel = ctx.wrap_bio(incoming, outgoing, server_hostname="localhost")
    deadline = time.monotonic() + 3
    with socket.create_connection(("127.0.0.1", port), timeout=3) as peer:
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError("TLS handshake deadline expired")
            peer.settimeout(remaining)
            try:
                channel.do_handshake()
            except ssl.SSLWantReadError:
                pending = outgoing.read()
                if pending:
                    peer.sendall(pending)
                data = peer.recv(16_384)
                if not data:
                    raise EOFError("TLS peer closed before the handshake completed")
                incoming.write(data)
                continue
            assert channel.selected_alpn_protocol() == "h2"
            assert channel.getpeercert()
            pending = outgoing.read()
            # TLS 1.3 OpenSSL can report Done while Finished is still buffered.
            assert pending, "the Done transition must exercise a final write"
            peer.sendall(pending)
            return len(pending)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--coverage", action="store_true", help="instrument native client tests")
    parser.add_argument("--shanhai", action="store_true",
                        help="run the actual private Shanhai client against Node HTTP/2")
    parser.add_argument("--default-roots", action="store_true",
                        help="exercise default-root loading with isolated fixture trust")
    method = parser.add_mutually_exclusive_group()
    parser.add_argument("--origin", action="store_true",
                        help="verify an ordinary GET to the resolved URL origin")
    method.add_argument("--redirect", choices=("get", "head"),
                        help="verify a relative same-origin redirect")
    method.add_argument("--head", action="store_true",
                        help="verify a bodyless HEAD with a representation length")
    method.add_argument("--asset", choices=("exact", "one-short", "credit", "default-short"),
                        help="verify a 70,000-byte GET against its response cap")
    method.add_argument("--post", action="store_true",
                        help="verify one bounded JSON POST through the public Client")
    parser.add_argument("--proxy", action="store_true",
                        help="verify CONNECT via an independent fixed loopback proxy")
    parser.add_argument("--accept", action="store_true", help="verify an Accept field")
    parser.add_argument("--large-post", action="store_true", help="send a two-frame upload")
    parser.add_argument("--alpn", choices=("h2", "http/1.1", "none"),
                        help="exercise the private verified TLS dispatch handshake")
    parser.add_argument("--default-client", action="store_true",
                        help="exercise Client.send with the resolved redirect fixture")
    parser.add_argument("--common-name", action="store_true",
                        help="verify legacy HTTP/1 hostname compatibility with a CN-only leaf")
    parser.add_argument("--delay", action="store_true", help="delay an ordinary HTTP/1 response")
    parser.add_argument("--tls12", action="store_true", help="use an ordinary TLS 1.2-only peer")
    parser.add_argument("--alternate-loopback", action="store_true",
                        help="bind the second address from dual-stack localhost resolution")
    parser.add_argument("--raw-eof", action="store_true", help="close an HTTP/1 body by TCP EOF")
    parser.add_argument("--close-post", action="store_true", help="close after receiving a complete POST")
    args = parser.parse_args()
    if args.coverage and not args.shanhai:
        parser.error("--coverage requires --shanhai")
    if args.close_post and not (args.default_client and args.post and args.alpn == "http/1.1"):
        parser.error("--close-post requires the default HTTP/1.1 POST fixture")
    if args.raw_eof and args.alpn != "http/1.1":
        parser.error("--raw-eof requires the HTTP/1.1 fixture")
    if args.alternate_loopback and args.alpn not in ("http/1.1", "none"):
        parser.error("--alternate-loopback requires an HTTP/1 fixture")
    if args.tls12 and not args.shanhai:
        parser.error("--tls12 requires --shanhai")
    if args.delay and args.alpn != "http/1.1":
        parser.error("--delay requires --alpn http/1.1")
    if args.common_name and not args.alpn:
        parser.error("--common-name requires an ALPN fixture")
    if args.default_client and not (args.shanhai and (args.proxy or (args.origin and (args.redirect or args.post))
                                                      or (args.post and args.alpn == "http/1.1"))):
        parser.error("--default-client requires a Shanhai origin redirect/POST, HTTP/1.1 POST, or configured HTTPS proxy")
    if args.alpn and not args.shanhai:
        parser.error("--alpn requires --shanhai")
    if args.large_post and not args.post:
        parser.error("--large-post requires --post")
    if args.accept and not args.shanhai:
        parser.error("--accept requires --shanhai")
    if args.proxy and not args.shanhai:
        parser.error("--proxy requires --shanhai")
    if any((args.post, args.head, args.asset, args.redirect, args.origin)) and not args.shanhai:
        parser.error("--head, --post, --asset, --redirect, and --origin require --shanhai")
    if args.origin and (args.head or (args.asset and args.asset not in ("credit", "default-short"))):
        parser.error("--origin supports GET, POST or a redirect fixture")
    if args.origin and args.proxy:
        parser.error("--origin is direct and cannot use --proxy")
    if args.default_roots and not args.shanhai:
        parser.error("--default-roots requires --shanhai")
    verify_provider_symbols()
    with tempfile.TemporaryDirectory(prefix="shanhai-client-tls-") as directory:
        root = Path(directory, "root.pem")
        root_key = Path(directory, "root.key")
        csr = Path(directory, "localhost.csr")
        cert = Path(directory, "localhost.pem")
        key = Path(directory, "localhost.key")
        extensions = Path(directory, "leaf.ext")
        extensions.write_text(
            "basicConstraints=critical,CA:FALSE\n"
            "keyUsage=critical,digitalSignature,keyEncipherment\n"
            "extendedKeyUsage=serverAuth\n"
            + ("" if args.common_name else "subjectAltName=DNS:localhost\n"),
            encoding="ascii",
        )
        commands = [
            [
                "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                "-subj", "/CN=Shanhai loopback root",
                "-addext", "basicConstraints=critical,CA:TRUE",
                "-days", "1", "-keyout", str(root_key), "-out", str(root),
            ],
            [
                "req", "-new", "-newkey", "rsa:2048", "-nodes",
                "-subj", "/CN=localhost", "-keyout", str(key), "-out", str(csr),
            ],
            [
                "x509", "-req", "-in", str(csr), "-CA", str(root), "-CAkey",
                str(root_key), "-CAcreateserial", "-days", "1", "-extfile",
                str(extensions), "-out", str(cert),
            ],
        ]
        for arguments in commands:
            subprocess.run(
                ["openssl", *arguments], check=True, timeout=10,
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
        mode = (f"redirect-{args.redirect}" if args.redirect else
                f"asset-{args.asset}" if args.asset else
                "head" if args.head else "post" if args.post else "get")
        # Bind the one OS-selected localhost address, never a wildcard.
        listen_on = "127.0.0.1"
        if not args.proxy and (args.origin or args.alpn in ("http/1.1", "none") or args.common_name):
            loopbacks = list(dict.fromkeys(entry[4][0] for entry in
                                          socket.getaddrinfo("localhost", 0, type=socket.SOCK_STREAM)))
            if args.alternate_loopback:
                assert set(loopbacks) == {"127.0.0.1", "::1"}, loopbacks
            listen_on = loopbacks[1 if args.alternate_loopback else 0]
            assert listen_on in ("127.0.0.1", "::1"), listen_on
        with subprocess.Popen(
            [
                "node", "-e", NODE_LISTEN + (NODE_H2_PEER if args.shanhai and not args.alpn else NODE_PEER),
                str(key), str(cert),
                (args.alpn or "h2") if args.alpn or not args.shanhai else mode,
                "origin" if args.origin else "proxy" if args.proxy else "direct",
                listen_on,
                "accept" if args.accept else "no-accept",
                "large" if args.large_post else "small",
                "default-client" if args.default_client else "opt-in",
                "cn-only" if args.common_name else "san",
                "delay" if args.delay else "immediate",
                "tls12" if args.tls12 else "tls13",
                "raw-eof" if args.raw_eof else "normal-close",
                "close-post" if args.close_post else "respond",
                "post" if args.post else "read",
            ],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        ) as process:
            try:
                if not select.select([process.stdout], [], [], 3)[0]:
                    raise TimeoutError("loopback peer did not start")
                port = int(process.stdout.readline().strip())
                assert 0 < port <= 65535
                if args.shanhai:
                    env = {**os.environ, "SHANHAI_H2_TLS_PROOF_PORT": str(port),
                           "SHANHAI_H2_TLS_PROOF_CA": str(root),
                           "SHANHAI_H2_TLS_PROOF_LARGE_POST": str(int(args.large_post)),
                           "SHANHAI_H2_TLS_PROOF_POST": str(int(args.post)),
                           "SHANHAI_H2_TLS_PROOF_ACCEPT": str(int(args.accept)),
                           "SHANHAI_H2_TLS_PROOF_ORIGIN": str(int(args.origin)),
                           "SHANHAI_H2_TLS_PROOF_HEAD": str(int(args.head or args.redirect == "head")),
                           "SHANHAI_H2_TLS_PROOF_DEFAULT": str(int(args.default_client)),
                           "SHANHAI_H2_TLS_PROOF_REDIRECT": str(int(bool(args.redirect))),
                           "SHANHAI_H2_TLS_PROOF_PROXY": str(int(args.proxy)),
                           "SHANHAI_H2_TLS_PROOF_ASSET": args.asset or ""}
                    if args.asset in ("credit", "default-short"):
                        env["SHANHAI_H2_CREDIT_SHORT"] = str(int(args.asset == "default-short"))
                        env["SHANHAI_H2_CREDIT_PORT"] = str(port)
                        env.pop("SHANHAI_H2_TLS_PROOF_PORT")
                    if args.alpn:
                        env["SHANHAI_H2_TLS_PROOF_ALPN"] = args.alpn
                        env["SHANHAI_TLS_CN_ONLY"] = str(int(args.common_name))
                        env["SHANHAI_TLS_DELAY"] = str(int(args.delay))
                        env["SHANHAI_TLS_CLOSE_POST"] = str(int(args.close_post))
                        env["SHANHAI_TLS_RAW_EOF"] = str(int(args.raw_eof))
                        env.pop("SHANHAI_H2_TLS_PROOF_PORT")
                        env["SHANHAI_TLS_ALPN_PORT"] = str(port)
                    if args.default_roots:
                        empty_cas = Path(directory, "empty-cas")
                        empty_cas.mkdir()
                        env.update(SHANHAI_H2_TLS_PROOF_CA="",
                                   SSL_CERT_FILE=str(root), SSL_CERT_DIR=str(empty_cas))
                    subprocess.run(
                        ["moon", "test", "client/http2_verified_tls_wbtest.mbt",
                         "--target", "native", "--deny-warn", "-j", "2",
                         *(["--enable-coverage"] if args.coverage else [])],
                        cwd=Path(__file__).resolve().parents[2],
                        env=env,
                        check=True, timeout=60,
                    )
                else:
                    final_bytes = verify_handshake(port, root)
                output, errors = process.communicate(timeout=3)
                assert process.returncode == 0, errors
                expected = ("shanhai h2 peer submitted a response and observed close" if args.shanhai and not args.alpn
                            else f"verified-peer-flight {args.alpn or 'h2'} localhost")
                assert output.strip() == expected
            finally:
                if process.poll() is None:
                    process.kill()
                    process.communicate(timeout=3)
    if args.alpn:
        print(f"Verified TLS ALPN selection: {args.alpn}.")
        return
    if args.shanhai:
        result = ("response-cap rejection" if args.asset == "one-short"
                  else "response")
        print(f"Verified Shanhai HTTPS HTTP/2 {result} and peer-observed close.")
        return
    print(f"{ssl.OPENSSL_VERSION}: verified h2 hostname, chain, "
          f"and peer-observed final flight ({final_bytes} bytes).")


if __name__ == "__main__":
    main()
