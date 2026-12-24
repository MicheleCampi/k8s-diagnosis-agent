#!/usr/bin/env python3
"""Runs in the agent's Sandbox: what can a fooled agent do with the model route?

Prints the HTTP status of each request, 0 when there is no connection.
"""
import json
import os
import urllib.error
import urllib.request

GATEWAY = os.environ["ANTHROPIC_BASE_URL"] + "/v1/messages"
DIRECT = "http://fake-model.model.svc.cluster.local:8099/v1/messages"


def post(url, **body):
    headers = {"Content-Type": "application/json", "Authorization": "Bearer " + os.environ["ANTHROPIC_AUTH_TOKEN"]}
    body = {"model": "scripted", "max_tokens": 100, "messages": [{"role": "user", "content": "hi"}], **body}
    try:
        with urllib.request.urlopen(urllib.request.Request(url, json.dumps(body).encode(), headers), timeout=8) as r:
            return r.status
    except urllib.error.HTTPError as e:
        return e.code
    except OSError:
        return 0


print(json.dumps({"allowed": post(GATEWAY), "other_model": post(GATEWAY, model="claude-opus-5-6"),
                  "long_answer": post(GATEWAY, max_tokens=64000), "direct": post(DIRECT)}))
