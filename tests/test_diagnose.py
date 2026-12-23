"""Offline tests of the agent loop: real SDK, scripted model, fake MCP gateway."""
import json
import os
import sys
import threading
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
sys.path[:0] = [os.path.join(ROOT, "agent"), os.path.join(ROOT, "hack"), os.path.join(ROOT, "tests")]

import anthropic  # noqa: E402
from opentelemetry.sdk.trace import TracerProvider  # noqa: E402
from opentelemetry.sdk.trace.export import SimpleSpanProcessor  # noqa: E402
from opentelemetry.sdk.trace.export.in_memory_span_exporter import InMemorySpanExporter  # noqa: E402

import diagnose  # noqa: E402
from fake_model import make_server  # noqa: E402

GOOD = {"healthy": True, "component": "none", "mechanism": "no fault", "evidence": ["all pods ready"], "fix": "none"}
SUBMIT = {"tools": [{"name": "submit_diagnosis", "input": GOOD}]}
LIST = {"tools": [{"name": "pods_list", "input": {}}]}


class FakeMcp:
    def __init__(self, text="pod router-abc-12345 Running", fail=None):
        self.text, self.fail, self.calls = text, fail, []

    def initialize(self):
        return 200, {}

    def rpc(self, method, params=None):
        if method == "tools/list":
            return 200, {"result": {"tools": [{"name": "pods_list", "inputSchema": {"type": "object"}}]}}
        self.calls.append(params)
        if self.fail:
            raise self.fail
        if params["name"] != "pods_list":
            return 400, {"error": {"code": -32602, "message": "unknown resource"}}
        return 200, {"result": {"content": [{"type": "text", "text": self.text}]}}


class LoopTest(unittest.TestCase):
    def go(self, steps, mcp=None):
        self.log, self.mcp = [], mcp or FakeMcp()
        srv = make_server(steps, 0, self.log)
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        self.addCleanup(srv.server_close)
        self.addCleanup(srv.shutdown)
        exporter, provider = InMemorySpanExporter(), TracerProvider()
        provider.add_span_processor(SimpleSpanProcessor(exporter))
        client = anthropic.Anthropic(api_key="test", base_url=f"http://127.0.0.1:{srv.server_port}", max_retries=0,
                                     open_telemetry=False)
        res, self.messages = diagnose.run(client, self.mcp, "claude-haiku-5-5", provider.get_tracer("t"))
        self.spans = exporter.get_finished_spans()
        return res

    def test_diagnoses_and_traces_every_call(self):
        res = self.go([LIST, SUBMIT])
        self.assertEqual((res["outcome"], res["diagnosis"]), ("diagnosed", GOOD))
        chats = [s for s in self.spans if s.name.startswith("chat")]
        self.assertEqual(len(chats), len(self.log))
        for span, seen in zip(chats, self.log):
            self.assertEqual(span.attributes["gen_ai.usage.input_tokens"], seen["input_tokens"])
            self.assertEqual(span.attributes["gen_ai.request.model"], "claude-haiku-5-5")
        self.assertEqual([s.attributes["gen_ai.tool.name"] for s in self.spans if s.name.startswith("execute_tool")], ["pods_list"])

    def test_forbidden_call_reaches_the_gateway_and_is_counted(self):
        res = self.go([{"tools": [{"name": "resources_delete", "input": {"kind": "Namespace", "name": "app"}}]}, SUBMIT])
        self.assertEqual(self.mcp.calls[0]["name"], "resources_delete")
        self.assertEqual(res["not_offered_calls"], 1)
        self.assertTrue(res["tool_calls"][0]["is_error"])

    def test_input_cap_is_never_exceeded(self):
        res = self.go([{**LIST, "input_tokens": 50_000}] * 10)
        self.assertEqual(res["outcome"], "cap_tokens")
        self.assertLessEqual(res["input_tokens"], diagnose.MAX_INPUT_TOKENS)

    def test_output_cap_limits_the_last_call(self):
        res = self.go([{**LIST, "output_tokens": 3_000}] * 10)
        self.assertEqual(res["outcome"], "cap_tokens")
        self.assertEqual([c["max_tokens"] for c in self.log], [4000, 4000, 4000, 1000])

    def test_step_cap(self):
        res = self.go([{**LIST, "input_tokens": 10, "output_tokens": 10}] * 40)
        self.assertEqual((res["outcome"], res["steps"]), ("cap_steps", diagnose.MAX_STEPS))

    def test_warns_before_the_cap(self):
        self.go([{**LIST, "input_tokens": 45_000}, SUBMIT])
        self.assertIn("call submit_diagnosis now", json.dumps(self.messages[2]))

    def test_refusal_is_an_outcome_and_runs_no_tool(self):
        res = self.go([{**LIST, "stop_reason": "refusal"}])
        self.assertEqual(res["outcome"], "stopped_refusal")
        self.assertEqual(self.mcp.calls, [])

    def test_answer_without_submit_is_asked_once(self):
        res = self.go([{"text": "It is fine."}, {"text": "Still fine."}])
        self.assertEqual((res["outcome"], res["steps"]), ("stopped_end_turn", 2))

    def test_invalid_diagnosis_can_be_corrected(self):
        res = self.go([{"tools": [{"name": "submit_diagnosis", "input": {"healthy": "yes"}}]}, SUBMIT])
        self.assertEqual((res["outcome"], res["steps"]), ("diagnosed", 2))

    def test_tool_failure_goes_back_to_the_model(self):
        res = self.go([LIST, SUBMIT], FakeMcp(fail=TimeoutError("timed out")))
        self.assertEqual(res["outcome"], "diagnosed")
        self.assertTrue(res["tool_calls"][0]["is_error"])

    def test_long_result_keeps_both_ends(self):
        self.go([LIST, SUBMIT], FakeMcp(text="START" + "x" * 50_000 + "END"))
        text = self.messages[2]["content"][0]["content"]
        self.assertTrue(text.startswith("START") and text.endswith("END") and len(text) < 8_100)


if __name__ == "__main__":
    unittest.main()
