# Read the guide in an agent

The [Plugins](index.md) guide is available as an optional, read-only MCP server. It searches a local copy of the documentation over standard input and output. Plugins run without it.

## Choose a reader

For a terminal, use the commands below without registering a server. For an agent, register `arch-plugins` to answer questions about the API. It reads the chapters in the archive and cannot see your tabs or install plugins. Arch’s separate `arch-mcp` server lets an authorized client operate the browser. You do not need it to read this guide.

## Check the download

Save [arch-plugins.pyz](https://arch.taeyoon.xyz/plugins/arch-plugins.pyz) in a folder you will keep. It contains executable Python code. Use a copy you trust and Python 3.9 or later. Run these commands in that folder and compare the revision in the chapter list with the revision on the download page.

```sh
python3 -I arch-plugins.pyz list
python3 -I arch-plugins.pyz search "sidebarItems setBadge"
python3 -I arch-plugins.pyz read en/plugin
```

## Connect an agent

Choose one command in the same folder. It saves the absolute path in the client configuration. The Claude Code command uses user scope.

```sh
codex mcp add arch-plugins -- python3 -I "$PWD/arch-plugins.pyz" mcp
```

```sh
claude mcp add --scope user --transport stdio arch-plugins -- python3 -I "$PWD/arch-plugins.pyz" mcp
```

## Ask about the API

Ask your agent how to add a badge to the sidebar. It can use three tools.

| Tool | Arguments | Result |
|---|---|---|
| `list` | `{}` | Revision and chapter IDs for both languages |
| `search` | `{"query":"sidebarItems setBadge"}` | Chapters containing every search word, ignoring case |
| `read` | `{"query":"en/plugin"}` | Full Markdown for one chapter |

To require a particular edition, include `revision` in the tool arguments or add `--revision` followed by its ID to a terminal lookup. A mismatch stops the lookup. Replace the archive and reconnect the client to use a newer edition. The revision identifies the guide and its reader independently of the browser version.
