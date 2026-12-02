import asyncio
import importlib.util
import json
import sys
import unittest
from pathlib import Path
from time import time
from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock, patch

import httpx
from azure.ai.agentserver.responses import InMemoryResponseProvider, ResponsesAgentServerHost
from azure.core.credentials import AccessToken
from azure.identity.aio import get_bearer_token_provider
from copilot.session_events import (
    AssistantMessageData,
    AssistantMessageDeltaData,
    AssistantTurnRetryData,
    AssistantUsageData,
)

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
        toolbox = Toolbox("https://example.test/mcp", None, None)
        toolbox.rpc = AsyncMock(
            side_effect=[
                {"tools": [{"name": "first"}], "nextCursor": "next"},
                {"tools": [{"name": "second"}]},
            ]
        )
        self.assertEqual(await toolbox.list_tools(), [{"name": "first"}, {"name": "second"}])
        toolbox.rpc.assert_awaited_with("tools/list", {"cursor": "next"})

    async def test_sdk_streaming_forwards_messages_and_logs_usage_without_content(self):
        handlers, forwarded = [], []
        unsubscribe = Mock()
        self.desk.connect = AsyncMock()

        async def send(prompt, timeout):
            for data in (
                AssistantMessageDeltaData(message_id="answer", delta_content="Private answer"),
                AssistantUsageData(model="chat", input_tokens=100, output_tokens=2, cache_read_tokens=50),
                AssistantTurnRetryData(turn_id="turn", model="chat", reason="429 private error body"),
                AssistantMessageData(message_id="answer", content="Private answer"),
            ):
                handlers[0](SimpleNamespace(data=data))
            return SimpleNamespace(data=AssistantMessageData(message_id="answer", content="Private answer"))

        self.desk.session = SimpleNamespace(
            on=Mock(side_effect=lambda handler: handlers.append(handler) or unsubscribe),
            send_and_wait=AsyncMock(side_effect=send),
        )
        with self.assertLogs(main.logger, level="INFO") as logs:
            result = await self.desk.reply({"input": "Private question"}, forwarded.append)
        self.assertEqual(len(forwarded), 2)
        self.assertEqual(result["message"].content, "Private answer")
        self.assertIn("input_tokens=100 output_tokens=2 cached_tokens=50", "\n".join(logs.output))
        self.assertIn("model_retry model=chat rate_limited=True", "\n".join(logs.output))
        self.assertIn("first_text duration_ms=", "\n".join(logs.output))
        self.assertNotIn("Private", "\n".join(logs.output))
        self.assertNotIn("private error", "\n".join(logs.output))
        unsubscribe.assert_called_once()

    async def test_model_timeout_and_cancellation_abort_sdk_and_remove_listener(self):
        self.desk.connect = AsyncMock()
        for error in (TimeoutError, asyncio.CancelledError):
            with self.subTest(error=error):
                unsubscribe = Mock()
                self.desk.session = SimpleNamespace(
                    on=Mock(return_value=unsubscribe), send_and_wait=AsyncMock(side_effect=error), abort=AsyncMock()
                )
                with self.assertRaises(error):
                    await self.desk.reply({"input": "Wait"}, Mock())
                self.desk.session.abort.assert_awaited_once()
                unsubscribe.assert_called_once()

    async def test_connect_enables_sdk_streaming_and_shares_model_and_tool_token_provider(self):
        self.desk.toolbox.list_tools = AsyncMock(
            return_value=[
                {"name": name, "inputSchema": {"type": "object"}} for name in self.desk.reads | self.desk.writes
            ]
        )
        with (
            patch.dict(
                "os.environ",
                {
                    "AZURE_AI_PROJECT_ENDPOINT": "https://example.test/project",
                    "AZURE_AI_MODEL_DEPLOYMENT_NAME": "chat",
                    "SUPPORT_GUARDRAIL_NAME": "guardrail",
                },
            ),
            patch.object(main.client, "start", new_callable=AsyncMock),
            patch.object(main.client, "create_session", new_callable=AsyncMock) as create,
        ):
            await self.desk.connect()
        self.assertTrue(create.call_args.kwargs["streaming"])
        self.assertIs(create.call_args.kwargs["provider"]["bearer_token_provider"], self.desk.toolbox.bearer_token)
        self.assertIs(self.desk.toolbox.http, main.http)


class SharedClientTests(unittest.IsolatedAsyncioTestCase):
    async def test_model_and_toolbox_share_cached_token_refresh_and_http_transport(self):
        now = int(time())
        credential = SimpleNamespace(
            get_token=AsyncMock(
                side_effect=[
                    AccessToken("private-token-1", now + 3600),
                    AccessToken("private-token-2", now + 7200),
                ]
            )
        )
        requests = []

        def rpc(request):
            requests.append(request)
            body = json.loads(request.content)
            return httpx.Response(200, json={"jsonrpc": "2.0", "id": body["id"], "result": {"tools": []}})

        async with httpx.AsyncClient(transport=httpx.MockTransport(rpc)) as http:
            toolbox = Toolbox("https://example.test/mcp", main.bearer_token, http)
            with patch.object(
                main, "token_provider", get_bearer_token_provider(credential, "https://ai.azure.com/.default")
            ):
                with self.assertLogs("toolbox", level="INFO") as logs:
                    await asyncio.gather(toolbox.list_tools(), toolbox.list_tools(), main.bearer_token({}))
                credential.get_token.assert_awaited_once()
                self.assertEqual(
                    [request.headers["Authorization"] for request in requests], ["Bearer private-token-1"] * 2
                )
                self.assertNotIn("private-token", "\n".join(logs.output))
                self.assertIn("token_ms=", "\n".join(logs.output))
                with patch("time.time", return_value=now + 3590):
                    self.assertEqual(await main.bearer_token({}), "private-token-2")
                    await toolbox.list_tools()
                self.assertEqual(credential.get_token.await_count, 2)
                self.assertEqual(requests[-1].headers["Authorization"], "Bearer private-token-2")

    async def test_shutdown_preserves_protocol_cleanup_and_closes_shared_clients_even_on_failure(self):
        with (
            patch.object(ResponsesAgentServerHost, "_dispatch_shutdown", new_callable=AsyncMock) as protocol_shutdown,
            patch.object(main.client, "stop", new_callable=AsyncMock, side_effect=RuntimeError("stop failed")) as stop,
            patch.object(main.http, "aclose", new_callable=AsyncMock) as close_http,
            patch.object(main.credential, "close", new_callable=AsyncMock) as close_credential,
        ):
            with self.assertRaisesRegex(RuntimeError, "stop failed"):
                await main.app._dispatch_shutdown()
            protocol_shutdown.assert_awaited_once()
            stop.assert_awaited_once()
            close_http.assert_awaited_once()
            close_credential.assert_awaited_once()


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

        async def reply(_body, _on_message, _response_id):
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
        async def reply(_body, on_message, _response_id):
            on_message(AssistantMessageDeltaData(message_id="answer", delta_content="Hel"))
            on_message(AssistantMessageDeltaData(message_id="answer", delta_content="lo"))
            message = AssistantMessageData(message_id="answer", content="Hello")
            on_message(message)
            return {"message": message, "approval_required": None, "tools_called": []}

        desk = SimpleNamespace(reply=AsyncMock(side_effect=reply))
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

    async def test_text_delta_arrives_before_model_completion_and_is_not_duplicated(self):
        finished = asyncio.Event()
        handlers = []
        desk = SimpleNamespace()

        async def reply(_body, on_message, _response_id):
            on_message(AssistantMessageDeltaData(message_id="preface", delta_content="Checking."))
            on_message(AssistantMessageData(message_id="preface", content="Checking."))
            on_message(AssistantMessageDeltaData(message_id="answer", delta_content="Hel"))
            await finished.wait()
            on_message(AssistantMessageDeltaData(message_id="answer", delta_content="lo"))
            message = AssistantMessageData(message_id="answer", content="Hello")
            on_message(message)
            return {"message": message, "approval_required": None, "tools_called": []}

        desk.reply = reply
        context = SimpleNamespace(
            response_id="resp-streaming",
            conversation_id=None,
            platform_context=SimpleNamespace(user_id_key="user"),
            get_input_items=AsyncMock(return_value=[]),
            get_input_text=AsyncMock(return_value="Hello"),
        )
        with patch.object(main, "ServiceDesk", return_value=desk):
            events = main.respond({"input": "Hello", "stream": True}, context, asyncio.Event())
            try:
                async with asyncio.timeout(5):
                    async for event in events:
                        handlers.append(event)
                        if event["type"] == "response.output_text.delta" and event["delta"] == "Hel":
                            break
                self.assertFalse(finished.is_set())
                finished.set()
                handlers.extend([event async for event in events])
            finally:
                finished.set()
                await events.aclose()
        self.assertEqual(
            [event["delta"] for event in handlers if event["type"] == "response.output_text.delta"],
            ["Checking.", "Hel", "lo"],
        )
        messages = [event["item"] for event in handlers if event["type"] == "response.output_item.done"]
        self.assertEqual([item["content"][0]["text"] for item in messages], ["Checking.", "Hello"])
        self.assertEqual(handlers[-1]["type"], "response.completed")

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
                        data=AssistantMessageData(
                            message_id="answer", content="Await approval" if desk.approvals.pending else "Done"
                        )
                    )

                desk.session = SimpleNamespace(
                    on=Mock(return_value=Mock()), send_and_wait=AsyncMock(side_effect=model_reply)
                )
                with patch.object(main, "ServiceDesk", return_value=desk):
                    first = await self.http.post("/responses", json={"input": "Create demo"})
                    response = first.json()
                    self.assertEqual(response["status"], "completed", response)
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
