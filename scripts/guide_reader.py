"""Read the packaged Arch plugin guide offline from a terminal or MCP client.

Adapted from taeyoon0137/design scripts/design.py at f0e0df1.
See services/landing/guide/LICENSE-design (LICENSE-design inside the archive).
"""
import argparse
import json
import sys
import zipfile
from pathlib import Path

LEGACY = ("2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05")
MODERN = "2026-07-28"
META = "io.modelcontextprotocol/"
TOOLS = {
    "list": "List English and Korean Arch plugin guide chapters and the revision.",
    "search": "Find chapters containing all query words in English or Korean.",
    "read": "Read a whole chapter by exact ID from list, such as ko/plugin.",
}


class Guide:
    def __init__(self, bundle):
        self.id = bundle.read("revision").decode()
        self.pages = json.loads(bundle.read("guide.json"))

    def tools(self):
        for name, description in TOOLS.items():
            properties = {"revision": {"type": "string", "description": f"Require guide {self.id}."}}
            if name != "list":
                properties["query"] = {"type": "string", "minLength": 1}
            yield {
                "name": name, "description": description,
                "annotations": {"readOnlyHint": True, "openWorldHint": False},
                "inputSchema": {
                    "type": "object", "properties": properties, "additionalProperties": False,
                    "required": [] if name == "list" else ["query"],
                },
            }

    def run(self, name, args):
        if not isinstance(args, dict) or args.keys() - {"query", "revision"}:
            raise ValueError("Expected query and/or revision.")
        if args.get("revision", self.id) != self.id:
            raise ValueError(f"Guide revision mismatch. Installed revision: {self.id}")
        query = args.get("query", "")
        if name == "list" and "query" in args:
            raise ValueError("List takes no query.")
        if not isinstance(query, str) or (name != "list" and not query.strip()):
            raise ValueError("Supply a chapter ID or search words.")
        if name == "read":
            if query not in self.pages:
                raise ValueError("Unknown chapter. Use list for chapter IDs.")
            return self.pages[query]
        terms = query.casefold().split()
        matches = [
            f"{key}  {page.splitlines()[0][2:]}" for key, page in self.pages.items()
            if all(term in page.casefold() for term in terms)
        ]
        return f"Revision {self.id}\n" + ("\n".join(matches) or "No matches.") + "\n"


def serve(guide):
    info = {"name": "arch-plugins", "title": "Arch plugins", "version": guide.id}
    capabilities = {"tools": {}}
    initialized = False

    def reply(msg):
        nonlocal initialized
        if not isinstance(msg, dict) or msg.get("jsonrpc") != "2.0" or not isinstance(msg.get("method"), str):
            return error(None, -32600, "Invalid request")
        if "id" not in msg:
            return None
        rid, method, params = msg["id"], msg["method"], msg.get("params", {})
        if type(rid) not in (int, str):
            return error(None, -32600, "Invalid id")
        if not isinstance(params, dict) or not isinstance(params.get("_meta", {}), dict):
            return error(rid, -32602, "Invalid parameters")
        meta = params.get("_meta", {})
        modern = META + "protocolVersion" in meta
        if modern:
            if meta[META + "protocolVersion"] != MODERN:
                return error(rid, -32022, "Unsupported protocol version",
                             {"supported": [MODERN], "requested": meta[META + "protocolVersion"]})
            if not isinstance(meta.get(META + "clientCapabilities"), dict):
                return error(rid, -32602, "Missing client capabilities")
        if method == "initialize" and not modern and not initialized:
            version = params.get("protocolVersion")
            if not isinstance(version, str):
                return error(rid, -32602, "Missing protocol version")
            initialized = True
            result = {"protocolVersion": version if version in LEGACY else LEGACY[0],
                      "capabilities": capabilities, "serverInfo": info}
        elif method == "server/discover" and modern:
            result = {"supportedVersions": [MODERN], "capabilities": capabilities,
                      "_meta": {META + "serverInfo": info}, "ttlMs": 0, "cacheScope": "private"}
        elif method == "ping":
            result = {}
        elif not modern and not initialized:
            return error(rid, -32602, "Initialize first")
        elif method == "tools/list":
            result = {"tools": list(guide.tools())}
            if modern:
                result.update(ttlMs=0, cacheScope="private")
        elif method == "tools/call":
            name = params.get("name")
            if not isinstance(name, str) or name not in TOOLS:
                return error(rid, -32602, "Unknown tool")
            try:
                text, failed = guide.run(name, params.get("arguments", {})), False
            except ValueError as exc:
                text, failed = str(exc), True
            result = {"content": [{"type": "text", "text": text}], "isError": failed}
        else:
            return error(rid, -32601, "Method not found")
        if modern:
            result["resultType"] = "complete"
        return {"jsonrpc": "2.0", "id": rid, "result": result}

    def error(rid, code, message, data=None):
        detail = {"code": code, "message": message}
        if data is not None:
            detail["data"] = data
        return {"jsonrpc": "2.0", "id": rid, "error": detail}

    for line in sys.stdin.buffer:
        try:
            response = reply(json.loads(line.decode("utf-8")))
        except (ValueError, RecursionError):
            response = error(None, -32700, "Parse error")
        if response is not None:
            sys.stdout.buffer.write(json.dumps(response).encode() + b"\n")
            sys.stdout.buffer.flush()


def main():
    parser = argparse.ArgumentParser(description="Read the Arch plugin guide from the command line or MCP.")
    parser.add_argument("command", choices=[*TOOLS, "mcp"])
    parser.add_argument("query", nargs="?")
    parser.add_argument("--revision")
    args = vars(parser.parse_args())
    name = args.pop("command")
    with zipfile.ZipFile(Path(__file__).parent) as bundle:
        guide = Guide(bundle)
    if name == "mcp":
        serve(guide)
    else:
        try:
            sys.stdout.buffer.write(guide.run(name, {k: v for k, v in args.items() if v is not None}).encode())
        except ValueError as exc:
            parser.error(str(exc))


if __name__ == "__main__":
    main()
