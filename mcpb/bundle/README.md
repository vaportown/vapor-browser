# Vapor Browser MCP bundle

Isolated macOS WebKit profiles for coding agents with epoch DOM safety and human 2FA handoff.

This bundle connects an MCP client, such as Claude Desktop, to the signed `VaporBrowser.app` installation already on your Mac. It contains a small launcher that verifies the bundle identifier, minimum version, and Developer ID signature before starting `vapor-browser mcp`.

## Before you install

Install [Vapor Browser](https://vapor.town/browser) `0.7.1` or newer in `/Applications` or `~/Applications` on macOS 14 or newer. See the [CLI and MCP guide](https://vapor.town/docs/vapor-browser-cli-and-mcp) for profile setup and workflows.

## License

The launcher in this bundle is licensed under MIT. Vapor Browser source is available at [github.com/vaportown/vapor-browser](https://github.com/vaportown/vapor-browser).
