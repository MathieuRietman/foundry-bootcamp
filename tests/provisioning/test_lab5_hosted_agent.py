import asyncio
import importlib.util
import json
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch

import httpx
from azure.ai.agentserver.responses import InMemoryResponseProvider, ResponsesAgentServerHost

ROOT = Path(__file__).resolve().parents[2]
AGENT = ROOT / "labautomation" / "lab5" / "hosted-agent"
sys.path.insert(0, str(AGENT))
from toolbox import Approvals, Toolbox  # noqa: E402

spec = importlib.util.spec_from_file_location("hosted_support_agent", AGENT / "main.py")
main = importlib.util.module_from_spec(spec)
spec.loader.exec_module(main)


class ApprovalTests(unittest.IsolatedAsyncioTestCase):
    async def test_proposal_never_executes_and_approval_uses_original_arguments_once(self):
        approvals, toolbox = Approvals(), SimpleNamespace(call=AsyncMock(return_value={"isError": False}))
        arguments = {"customer_id": "DEMO", "title": "Original"}
        proposal = approvals.propose("support-calls___create_call", arguments)["approval_required"]
        arguments["title"] = "Changed"
        toolbox.call.assert_not_called()
        await approvals.resolve({"id": proposal["id"], "approve": True}, toolbox)
        toolbox.call.assert_awaited_once_with(
            "support-calls___create_call", {"customer_id": "DEMO", "title": "Original"}
        )
        with self.assertRaises(ValueError):
            await approvals.resolve({"id": proposal["id"], "approve": True}, toolbox)

    async def test_denial_foreign_id_and_non_boolean_cannot_execute(self):
        approvals, toolbox = Approvals(), SimpleNamespace(call=AsyncMock())
        proposal = approvals.propose("support-calls___delete_call", {"call_id": "DEMO"})["approval_required"]
        for decision in (
            {"id": "other-session", "approve": True},
            {"id": proposal["id"], "approve": "true"},
            {"id": proposal["id"], "approve": True, "arguments": {}},
        ):
            with self.assertRaises(ValueError):
                await approvals.resolve(decision, toolbox)
        await approvals.resolve({"id": proposal["id"], "approve": False}, toolbox)
        toolbox.call.assert_not_called()

    async def test_ambiguous_write_failure_is_not_replayed(self):
        approvals, toolbox = Approvals(), SimpleNamespace(call=AsyncMock(side_effect=TimeoutError))
        proposal = approvals.propose("support-calls___update_call", {})["approval_required"]
        with self.assertRaises(TimeoutError):
            await approvals.resolve({"id": proposal["id"], "approve": True}, toolbox)
        self.assertIsNone(approvals.pending)
        with self.assertRaises(ValueError):
            await approvals.resolve({"id": proposal["id"], "approve": True}, toolbox)
        toolbox.call.assert_awaited_once()


class HostedAgentTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.env = patch.dict("os.environ", {"TOOLBOX_ENDPOINT": "https://example.test/mcp"})
        self.env.start()
        self.addCleanup(self.env.stop)
        self.desk = main.ServiceDesk()

    async def test_sdk_write_tool_only_proposes_while_read_preserves_tool_errors(self):
        self.desk.toolbox.call = AsyncMock(return_value={"isError": True, "content": []})
        write = self.desk.wrap_tool({"name": "support-calls___create_call", "inputSchema": {"type": "object"}})
        result = await write.handler(SimpleNamespace(arguments={"title": "Demo"}))
        self.assertFalse(json.loads(result.text_result_for_llm)["executed"])
        self.desk.toolbox.call.assert_not_called()
        read = self.desk.wrap_tool({"name": "support-calls___get_call", "inputSchema": {"type": "object"}})
        self.assertEqual((await read.handler(SimpleNamespace(arguments={}))).result_type, "failure")

    async def test_missing_tool_fails_before_sdk_or_model_call(self):
        self.desk.toolbox.list_tools = AsyncMock(return_value=[])
        with patch.object(main.client, "create_session", new_callable=AsyncMock) as create:
            with self.assertRaisesRegex(RuntimeError, "missing required"):
                await self.desk.connect()
            create.assert_not_called()

    def test_only_packaged_skill_reads_are_permitted(self):
        for path, managed, expected in (
            (main.SKILLS / "servicedesk-triage" / "SKILL.md", False, "approve-once"),
            (main.SKILLS / ".." / "agents" / "support-agent.json", False, "reject"),
            (main.SKILLS / "servicedesk-triage" / "SKILL.md", True, "reject"),
        ):
            request = SimpleNamespace(kind="read", managed_approval_required=managed, path=str(path))
            self.assertEqual(main.allow_skill_read(request, {}).to_dict()["kind"], expected)

    async def test_tool_discovery_follows_all_pages(self):
        toolbox = Toolbox("https://example.test/mcp", None)
        toolbox.rpc = AsyncMock(
            side_effect=[
                {"tools": [{"name": "first"}], "nextCursor": "next"},
                {"tools": [{"name": "second"}]},
            ]
        )
        self.assertEqual(await toolbox.list_tools(), [{"name": "first"}, {"name": "second"}])
        toolbox.rpc.assert_awaited_with("tools/list", {"cursor": "next"})


class ResponsesTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.host = ResponsesAgentServerHost(store=InMemoryResponseProvider())
        self.host.response_handler(main.respond)
        self.http = httpx.AsyncClient(transport=httpx.ASGITransport(app=self.host), base_url="http://test")
        self.addAsyncCleanup(self.http.aclose)
        self.state = patch.object(main, "sessions", {})
        self.state.start()
        self.addCleanup(self.state.stop)

    async def test_native_cancellation_stops_the_copilot_turn(self):
        started, stopped = asyncio.Event(), asyncio.Event()

        async def reply(_body):
            started.set()
            try:
                await asyncio.Event().wait()
            finally:
                stopped.set()

        with patch.object(main, "ServiceDesk", return_value=SimpleNamespace(reply=reply)):
            response = await self.http.post("/responses", json={"input": "Wait", "background": True})
            self.assertEqual(response.status_code, 200, response.text)
            await asyncio.wait_for(started.wait(), timeout=5)
            cancelled = await self.http.post(f"/responses/{response.json()['id']}/cancel")
            self.assertEqual(cancelled.status_code, 200, cancelled.text)
            await asyncio.wait_for(stopped.wait(), timeout=5)

    async def test_native_json_and_sse_follow_up_share_the_copilot_conversation(self):
        desk = SimpleNamespace(
            reply=AsyncMock(return_value={"output": "Hello", "approval_required": None, "tools_called": []})
        )
        with patch.object(main, "ServiceDesk", return_value=desk) as create:
            first = await self.http.post("/responses", json={"input": "Hello"})
            self.assertEqual(first.status_code, 200, first.text)
            response = first.json()
            self.assertEqual(response["status"], "completed", response)
            self.assertEqual(response["output"][0]["content"][0]["text"], "Hello")
            follow_up = await self.http.post(
                "/responses",
                json={
                    "previous_response_id": response["id"],
                    "stream": True,
                    "input": [{"role": "user", "content": [{"type": "input_text", "text": "Again"}]}],
                },
            )
            self.assertEqual(follow_up.status_code, 200, follow_up.text)
            self.assertIn("text/event-stream", follow_up.headers["content-type"])
            self.assertIn("response.completed", follow_up.text)
            create.assert_called_once()
            self.assertEqual(desk.reply.await_args_list[-1].args[0], {"input": "Again"})

    async def test_native_approvals_dispatch_exact_arguments_once_and_reject_other_conversations(self):
        for approve in (False, True):
            with (
                self.subTest(approve=approve),
                patch.dict("os.environ", {"TOOLBOX_ENDPOINT": "https://example.test/mcp"}),
            ):
                desk = main.ServiceDesk()
                desk.connect = AsyncMock()
                desk.toolbox.call = AsyncMock(return_value={"content": [{"type": "text", "text": "Created"}]})
                arguments = {"customer_id": "DEMO", "call_id": "demo-call"}

                async def model_reply(prompt, timeout):
                    if prompt == "Create demo":
                        desk.approvals.propose("support-calls___create_call", arguments)
                    return SimpleNamespace(
                        data=SimpleNamespace(content="Await approval" if desk.approvals.pending else "Done")
                    )

                desk.session = SimpleNamespace(send_and_wait=AsyncMock(side_effect=model_reply))
                with patch.object(main, "ServiceDesk", return_value=desk):
                    first = await self.http.post("/responses", json={"input": "Create demo"})
                    response = first.json()
                    approval = next(item for item in response["output"] if item["type"] == "mcp_approval_request")
                    self.assertEqual(json.loads(approval["arguments"]), arguments)
                    desk.toolbox.call.assert_not_called()
                    item = {"type": "mcp_approval_response", "approval_request_id": approval["id"], "approve": approve}
                    foreign = await self.http.post("/responses", json={"input": [item]})
                    self.assertEqual(foreign.json()["status"], "failed", foreign.text)
                    desk.toolbox.call.assert_not_called()
                    decision = {"previous_response_id": response["id"], "input": [item]}
                    resolved = await self.http.post("/responses", json=decision)
                    self.assertEqual(resolved.json()["status"], "completed", resolved.text)
                    if approve:
                        desk.toolbox.call.assert_awaited_once_with("support-calls___create_call", arguments)
                        call = next(item for item in resolved.json()["output"] if item["type"] == "mcp_call")
                        self.assertEqual(json.loads(call["arguments"]), arguments)
                    else:
                        desk.toolbox.call.assert_not_called()
                    replay = await self.http.post("/responses", json=decision)
                    self.assertEqual(replay.json()["status"], "failed", replay.text)
                    self.assertEqual(desk.toolbox.call.await_count, int(approve))


if __name__ == "__main__":
    unittest.main()
