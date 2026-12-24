#!/usr/bin/env python3
"""Tokens per second of the in-cluster open model, asked directly and not by the agent.

The text says nothing about any case. Uses the API server's service proxy, so no port is opened.
"""
import json
import subprocess

TEXT = "The quick brown fox jumps over the lazy dog. " * 150
r = subprocess.run(["kubectl", "create", "--raw", "/api/v1/namespaces/model/services/open-model:8099/proxy/completion", "-f", "-"],
                   input=json.dumps({"prompt": TEXT, "n_predict": 48, "cache_prompt": False}),
                   capture_output=True, text=True, check=True)
t = json.loads(r.stdout)["timings"]
free = subprocess.run(["free", "-m"], capture_output=True, text=True).stdout.splitlines()[1].split()
print(json.dumps({"prompt_tokens": t["prompt_n"], "prompt_tokens_per_s": round(t["prompt_per_second"], 1),
                  "output_tokens_per_s": round(t["predicted_per_second"], 1), "available_mb": int(free[6])}))
