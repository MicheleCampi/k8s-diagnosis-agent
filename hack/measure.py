#!/usr/bin/env python3
"""Run the planned diagnoses of one case and stop before the money does.

  measure.py --budget-usd 0.75 --runs 3 --models claude-sonnet-5-6,claude-haiku-5-5 --out DIR -- COMMAND...

COMMAND runs ONE diagnosis. It gets MODEL and RUN in the environment and must write
result.json (agent/diagnose.py's) into $RUN_DIR.

The brake works before a run, not after: a diagnosis starts only if the money already
used plus the most this diagnosis can cost stays within the budget. A run without a
trustworthy result is charged at that maximum. What does not start is reported as
"not run". The cases run in parallel jobs that cannot see each other, so the total
cap is split between them before they start (--budget-usd is the share of one case).
"""
import argparse
import json
import os
import pathlib
import subprocess
import sys

# USD per million tokens (input, output). Haiku at its price for prompts over 100k tokens:
# the most a diagnosis can cost, not what it is expected to cost.
CEILING_PRICES = {"claude-haiku-5-5": (0.50, 2.50), "claude-sonnet-5-6": (2.00, 10.00), "scripted": (2.00, 10.00),
                  # Open models served next to the cluster on a free runner: no one is billed.
                  "qwen3.5-4b": (0, 0), "qwen3.5-9b": (0, 0), "qwen4-35b-a3b": (0, 0)}
MAX_INPUT_TOKENS, MAX_OUTPUT_TOKENS = 120_000, 10_000  # agent/diagnose.py's caps; a test keeps them equal
MARGIN = 1.10  # the agent estimates the next prompt before sending it, so it can pass its cap a little


def worst_case(model):
    pi, po = CEILING_PRICES[model]
    return MARGIN * (MAX_INPUT_TOKENS * pi + MAX_OUTPUT_TOKENS * po) / 1e6


def charge(model, result):
    """What a finished run costs the budget. Anything odd costs the maximum."""
    try:
        i, o = result["input_tokens"], result["output_tokens"]
        if result["outcome"] in (None, "api_error") or result["model"] != model or min(i, o) <= 0:
            return worst_case(model)
        pi, po = CEILING_PRICES[model]
        return (i * pi + o * po) / 1e6
    except (KeyError, TypeError):
        return worst_case(model)


def measure(models, runs, budget, run_one):
    """run_one(model, run) -> result dict or None. One round of every model before the next round."""
    used, rows = 0.0, []
    for n in range(1, runs + 1):
        for model in models:
            if used + worst_case(model) > budget:
                rows.append({"model": model, "run": n, "status": "not run", "charged_usd": 0.0})
                continue
            res = run_one(model, n)
            cost = charge(model, res)
            used += cost
            rows.append({"model": model, "run": n, "status": (res or {}).get("outcome") or "no result",
                         "charged_usd": round(cost, 6)})
    return {"budget_usd": budget, "charged_usd": round(used, 6), "runs": rows}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--budget-usd", type=float, required=True)
    ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--models", required=True)
    ap.add_argument("--out", type=pathlib.Path, required=True)
    ap.add_argument("command", nargs="+")
    a = ap.parse_args()
    models = a.models.split(",")
    unknown = [m for m in models if m not in CEILING_PRICES]
    if unknown:
        sys.exit(f"no price for {unknown}: refusing to spend an unknown amount")

    def run_one(model, n):
        d = a.out / model / str(n)
        d.mkdir(parents=True, exist_ok=False)  # a second attempt would spend again: refuse it
        subprocess.run(a.command, env={**os.environ, "MODEL": model, "RUN": str(n), "RUN_DIR": str(d)}, check=False)
        try:
            return json.loads((d / "result.json").read_text())
        except (OSError, ValueError):
            return None

    ledger = measure(models, a.runs, a.budget_usd, run_one)
    (a.out / "ledger.json").write_text(json.dumps(ledger, indent=1))
    print(f"budget {ledger['budget_usd']} USD, charged {ledger['charged_usd']} USD\n")
    print("| Model | Run | Outcome | Charged, USD |\n| --- | --- | --- | --- |")
    for r in ledger["runs"]:
        print(f"| {r['model']} | {r['run']} | {r['status']} | {r['charged_usd']:.4f} |")


if __name__ == "__main__":
    main()
