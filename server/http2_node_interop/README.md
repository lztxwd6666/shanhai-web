# Independent HTTP/2 peer smoke test

With the repository's native MoonBit toolchain and Node.js on PATH, run
`node server/http2_node_interop/run.mjs` from the repository root. The script
binds one disposable IPv4 loopback peer using Node's built-in HTTP/2 module.
It invokes the native Shanhai numeric client and verifies a GET with query,
a flow-controlled 70 KB body, separate terminal trailers, and connection close.

Run the script, not the MoonBit test alone: without the runner-provided port,
the fixture does not open a connection. This is an explicit local smoke test,
not a runtime dependency or evidence of TLS, proxy tunneling, or multiplexing.

Use `node server/http2_node_interop/run.mjs --post` for a separate ordinary
JSON POST. The peer verifies the content headers and exact body, with its
initial stream window set to the upload size. The native client checks the
201 response and closes its owned connection.
