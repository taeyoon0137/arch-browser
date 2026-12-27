# Add a sidebar counter

Make a folder called `Counter` with two files. Each time you click Counter in the sidebar, Arch runs a command that adds one to the saved number and displays it on a badge.

## Declare the command

Save this as `plugin.json` at the top of the folder. The command ID `increment` connects the sidebar item to the listener in the background script. The badge uses the item ID `counter`.

```json
{
  "id": "org.example.counter",
  "apiVersion": 1,
  "name": "Counter",
  "version": "1.0.0",
  "summary": "Count clicks on a sidebar item.",
  "background": "background.js",
  "contributes": {
    "commands": [
      { "id": "increment", "title": "Add one" }
    ],
    "sidebarItems": [
      {
        "id": "counter",
        "title": "Counter",
        "symbol": "plus.circle",
        "command": "increment"
      }
    ]
  }
}
```

## Handle a click

Save this as `background.js` beside the manifest. Arch loads it as a classic JavaScript script. Register the listener when the script loads. The background process can restart, so keep the number in the plugin’s storage.

```js
arch.commands.onRun("increment", async () => {
  const count = (await arch.storage.get("count") ?? 0) + 1;
  await arch.storage.set("count", count);
  await arch.ui.setBadge("counter", String(count));
});
```

`arch.storage.get(key)` returns a promise for the saved JSON value or `undefined` if the key is missing. Calling `arch.storage.set(key)` without a value deletes it. Passing `null` stores a JSON null. To clear the badge, call `arch.ui.setBadge("counter")` without the second argument.

## Try it in Arch

1. Open Settings ▸ Extensions ▸ Add Extension ▸ Install from File… and select the Counter folder.
2. Check the name and requested access, then click Install. This example needs no permissions.
3. In a window for that Persona, click Counter once. On a fresh installation the badge shows 1. Click again to see 2.
4. To try a change, save your edits and select the folder again. Check the proposed update before clicking Update. Arch runs the installed copy.

## Package rules

| Field | What Arch reads |
|---|---|
| `id` | A reverse-DNS string of at most 128 characters. Use at least two dot-separated labels of ASCII letters, digits or hyphens. Arch lowercases the ID. Reusing it in the same Persona updates the installed plugin. |
| `apiVersion` | The integer `1` for the current script API. |
| `name`, `version`, `summary` | Required strings. Use your own plugin name, release number and short description. |
| `background` | A path inside the package. Required for commands and events. |
| `settingsPage` | An optional path to an HTML settings page in the package. |
| `source` | An optional HTTPS package URL for installation on another Mac through Sync. Omit credentials, query and fragment. |
| `contributes.commands` | Give each command a unique `id` and a `title`. Register a matching listener with `arch.commands.onRun`. |
| `contributes.sidebarItems` | Give each item a unique `id`, a `title`, an SF Symbols name in `symbol` and either a command ID in `command` or a local HTML file in `panel`. |

Keep all files inside the package. Arch rejects symbolic links, unknown manifest keys and references to commands that the manifest does not declare. If installation fails, check the field named in the error and the paths relative to `plugin.json`.

## Run the same command from a menu

Add this `menus` array inside `contributes` to increment the counter from the Plugins menu. It refers to the existing `increment` command, so you only register one listener.

```json
{
  "menus": [{ "location": "pluginsMenu", "command": "increment" }]
}
```

The listener in `arch.commands.onRun(id, listener)` receives an invocation. Its `source` is `palette`, `menu`, `contextMenu`, `shortcut` or `sidebar`. Set `"takesArgument": true` on the command to receive text entered in the palette as `invocation.argument`. Hide a command with `arch.ui.setEnabled(id, false)` and pass `true` to bring it back.

## Manifest and JavaScript API

See the [package and manifest specification](https://github.com/taeyoon0137/arch-browser/blob/main/docs/plugins.md#package-and-manifest) for all fields and file rules. The [JavaScript API](https://github.com/taeyoon0137/arch-browser/blob/main/docs/plugins.md#javascript-api-for-script-plugins) describes arguments, results and errors. Use `await` for calls that ask Arch to do work and handle a rejected promise such as `permissionDenied` when access is missing.

| Feature | What to declare and call |
|---|---|
| Panels | Replace a sidebar item’s `command` with a `panel` HTML path. Set `presentation` to `popover` or `sidebar`. During a command, call `invocation.showPanel(itemId)` to open it. |
| Settings | Give each entry in `contributes.settings` a `key`, `title` and `type`. Read `toggle`, `text`, `number` and `choice` values with `arch.settings.get(key)`. Read a `secret` from Keychain with `arch.secrets.get(key)`. |
| Events | List event names such as `pageLoaded` in the top-level `events` array and register `arch.events.on(kind, listener)`. Avoid repeating an action in response to an event it caused. If you declare settings, use the `key` from a `settingChanged` event to read the new value. |
| Page scripts | Give each entry in `contributes.pageScripts` a `matches` list and `js` or `css` files. A [page script](https://github.com/taeyoon0137/arch-browser/blob/main/docs/plugins.md#page-scripts) can call `arch.send(message)` to reach `arch.pages.onMessage(listener)` in the background. For the reverse direction use `arch.pages.post(tabId, message)` and `arch.onMessage(listener)`. |

## Request access only when needed

Add these fields at the top level of `plugin.json` only for the features your plugin uses. Users review access at installation and can change it in Settings ▸ Extensions.

| Purpose | Manifest entry | API |
|---|---|---|
| Read tab titles and addresses | `"permissions": ["tabs"]` | `arch.tabs.list()` |
| Open and manage tabs | `"permissions": ["tabs.manage"]` | `arch.tabs.open(url)` |
| Fetch from a service | `"permissions": [{"network": ["api.example.org"]}]` | `arch.net.fetch(url)` |
| Suggest a tab name | `"permissions": ["tabs.rename"]` | `arch.tabs.rename(id, name)` |
| Search history | `"permissions": ["history"]` | `arch.history.search(text, limit)` |
| List downloads | `"permissions": ["downloads"]` | `arch.downloads.list()` |
| Rename a completed download | `"permissions": ["downloads.rename"]` | `arch.downloads.rename(id, name)` |
| Copy text | `"permissions": ["clipboard"]` | `arch.ui.copy(text)` |
| Post a notification | `"permissions": ["notifications"]` | `arch.ui.notify(title, body)` |
| Send text to AI | `"permissions": ["ai"]` | `arch.ai.reply(request)` |
| Call a browser tool within the plugin’s grant | `"permissions": ["agent.browse"]` | `arch.agent.call(name, arguments)` |

Check the [permission reference](https://github.com/taeyoon0137/arch-browser/blob/main/docs/plugins.md#permissions) and use one `permissions` array for all requested capabilities. Put network hosts in the `permissions` array, never in a top-level `network` field. Omit paths and ports. Page scripts need a separate `sites` list such as `["https://example.org/*"]`. With `"siteAccess": "whenInvoked"`, a matching tab gains access when the user runs a plugin command there and loses it when the tab leaves that host.

For an assistant that only needs to consult the API, use the [offline guide](agents.md). It needs no permission to operate Arch.
