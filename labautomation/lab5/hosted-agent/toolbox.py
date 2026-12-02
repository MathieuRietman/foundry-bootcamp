"""Foundry owns tool credentials and the Code Interpreter sandbox."""

import asyncio
import json
import uuid

import httpx


class Toolbox:
    def __init__(self, endpoint, credential):
        self.endpoint = endpoint
        self.credential = credential

    async def rpc(self, method, params):
        token = await asyncio.to_thread(self.credential.get_token, "https://ai.azure.com/.default")
        request_id = str(uuid.uuid4())
        async with httpx.AsyncClient(timeout=120) as client:
            response = await client.post(
                self.endpoint,
                headers={"Authorization": f"Bearer {token.token}", "Accept": "application/json, text/event-stream"},
                json={"jsonrpc": "2.0", "id": request_id, "method": method, "params": params},
            )
        response.raise_for_status()
        if response.headers.get("content-type", "").startswith("text/event-stream"):
            messages = [json.loads(line[5:].strip()) for line in response.text.splitlines() if line.startswith("data:")]
            payload = next(message for message in messages if message.get("id") == request_id)
        else:
            payload = response.json()
        if "error" in payload:
            raise RuntimeError(f"Toolbox RPC failed ({payload['error'].get('code')}).")
        return payload["result"]

    async def list_tools(self):
        tools, params, cursors = [], {}, set()
        while True:
            page = await self.rpc("tools/list", params)
            tools.extend(page["tools"])
            cursor = page.get("nextCursor")
            if not cursor:
                return tools
            if cursor in cursors:
                raise RuntimeError("Toolbox pagination did not advance.")
            cursors.add(cursor)
            params = {"cursor": cursor}

    async def call(self, name, arguments):
        return await self.rpc("tools/call", {"name": name, "arguments": arguments})


class Approvals:
    """Only a separate client request can approve the exact proposed write."""

    def __init__(self):
        self.pending = None

    def propose(self, name, arguments):
        if self.pending is None:
            self.pending = {"id": str(uuid.uuid4()), "name": name, "arguments": json.loads(json.dumps(arguments))}
        return {"approval_required": self.pending, "executed": False}

    async def resolve(self, decision, toolbox):
        if (
            not isinstance(decision, dict)
            or set(decision) != {"id", "approve"}
            or type(decision["approve"]) is not bool
            or not self.pending
            or decision["id"] != self.pending["id"]
        ):
            raise ValueError("Approval must match a pending proposal in this session.")
        proposal, self.pending = self.pending, None
        if not decision["approve"]:
            return {"name": proposal["name"], "executed": False, "denied": True}
        # Consume before dispatch: an ambiguous network failure must never replay a write.
        result = await toolbox.call(proposal["name"], proposal["arguments"])
        return {"name": proposal["name"], "arguments": proposal["arguments"], "result": result}
