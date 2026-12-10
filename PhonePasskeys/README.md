# Phone passkey worker source

Vapor Browser uses the MPL-2.0 [webauthn-authenticator-rs 0.5.5 release](https://crates.io/crates/webauthn-authenticator-rs/0.5.5)
to pair by QR code, check Bluetooth proximity, and exchange a CTAP request over an encrypted connection.
The app bundle contains the upstream source archive, the applied patch, and notices with versioned source links beside this file.
The upstream source and patch are available under the [Mozilla Public License 2.0](https://www.mozilla.org/en-US/MPL/2.0/).

The patch exposes the single-command transport, accepts WebSocket control frames, and bounds incoming frame sizes.
The browser validates the WebKit origin, constructs the client data, and controls the native approval and QR sheets.
The worker takes one request on stdin and exits on EOF. It returns status and WebAuthn results on a private stdout pipe.

Build and test the worker on macOS with a stable Rust toolchain.

```sh
bash scripts/build-phone-passkeys.sh --test
```

The macOS bundle build compiles and signs the worker for each architecture in the browser executable.
The release worker links OpenSSL statically so the app runs without a separate OpenSSL installation.
