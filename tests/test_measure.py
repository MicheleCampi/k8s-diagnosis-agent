"""Offline tests of the spend brake."""
import pathlib
import re
import sys
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "hack"))
import measure as m  # noqa: E402

S, H = "claude-sonnet-5-6", "claude-haiku-5-5"


def result(model, i=40_000, o=3_000, outcome="diagnosed"):
    return {"model": model, "input_tokens": i, "output_tokens": o, "outcome": outcome}


class Brake(unittest.TestCase):
    def test_caps_are_the_agents_caps(self):
        src = (ROOT / "agent/diagnose.py").read_text()
        for name in ("MAX_INPUT_TOKENS", "MAX_OUTPUT_TOKENS"):
            self.assertEqual(int(re.search(rf"^{name} = ([\d_]+)", src, re.M)[1]), getattr(m, name))

    def test_everything_runs_when_it_fits(self):
        led = m.measure([S, H], 3, 0.75, lambda model, n: result(model))
        self.assertEqual([r["status"] for r in led["runs"]], ["diagnosed"] * 6)

    def test_never_over_budget_even_if_every_run_costs_the_most(self):
        for budget in (0.1, 0.4, 0.75, 1.0, 2.0):
            led = m.measure([S, H], 3, budget, lambda model, n: None)
            self.assertLessEqual(led["charged_usd"], budget)

    def test_what_does_not_fit_is_reported_and_not_started(self):
        started = []
        led = m.measure([S], 3, 0.5, lambda model, n: started.append(n) or result(model, 110_000, 9_000))
        self.assertEqual(started, [1])
        self.assertEqual([r["status"] for r in led["runs"]], ["diagnosed", "not run", "not run"])

    def test_untrusted_results_cost_the_maximum(self):
        for bad in (None, {}, result(S, outcome="api_error"), result(S, i=0), result(H), {"outcome": "diagnosed"}):
            self.assertEqual(m.charge(S, bad), m.worst_case(S))


if __name__ == "__main__":
    unittest.main()
