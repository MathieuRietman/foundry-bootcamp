import importlib.util
import json
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch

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

    def test_playground_text_and_json_prompts_are_accepted(self):
        for text in ("Hello", "  Hello  ", '"Hello"', '{"input":"Hello"}'):
            self.assertEqual(main.parse_input(text), {"input": "Hello"})
        self.assertEqual(main.parse_input("42"), {"input": "42"})

    def test_structured_approvals_are_preserved_and_malformed_requests_rejected(self):
        decision = {"approval": {"id": "pending", "approve": False}}
        self.assertEqual(main.parse_input(json.dumps(decision)), decision)
        for text in ("", "  ", '{"approval":', '["Hello"]', '{"input":""}', '{"input":7}'):
            with self.subTest(text=text), self.assertRaises(ValueError):
                main.parse_input(text)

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


if __name__ == "__main__":
    unittest.main()
