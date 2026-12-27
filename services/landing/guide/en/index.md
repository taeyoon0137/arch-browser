# Plugins

Start with two files. Declare a command and a sidebar item in `plugin.json`, then handle clicks with the `arch` JavaScript API in `background.js`. The plugin runs without MCP.

## Build a plugin

- [Add a sidebar counter](plugin.md) with a command and a badge. The example runs without access to websites or the network.
- [Read the guide in an agent](agents.md) or search it offline from a terminal. The MCP server is optional and only looks up documentation.

## Choose the package

| What you want to add | Manifest in the package folder | Where to start |
|---|---|---|
| An Arch command, sidebar panel or page script | `plugin.json` | [Arch script API](plugin.md) |
| A web extension | `manifest.json` with `manifest_version` set to `3` | [Chromium manifest reference](https://developer.chrome.com/docs/extensions/reference/manifest) |

Keep one manifest in each package. Arch checks for `plugin.json` first. For a web extension, use the [Chromium API reference](https://developer.chrome.com/docs/extensions/reference/api) for shared interfaces. The APIs available to an extension can differ between Chromium and WebKit. Check each engine separately.

## Install in a Persona

Open Settings ▸ Extensions and choose the Persona that will use the plugin. Choose Add Extension ▸ Install from File… and select the folder or ZIP file. Review the requested access before installing. Each Persona has its own installation and grants.
