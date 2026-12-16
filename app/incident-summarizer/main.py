"""Turns Alertmanager alerts into a first-draft incident summary.

Flow: Alertmanager webhook -> recent error logs from Loki -> Claude writes the draft -> GitHub issue.
Without GITHUB_TOKEN the draft is only printed to the pod log.
"""

import json
import logging
import os
import time
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import anthropic

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger("incident-summarizer")

LOKI_URL = os.getenv("LOKI_URL", "http://loki.observability:3100")
GITHUB_REPO = os.getenv("GITHUB_REPO", "")
GITHUB_TOKEN = os.getenv("GITHUB_TOKEN", "")
MODEL = os.getenv("CLAUDE_MODEL", "claude-opus-5-5")

client = anthropic.Anthropic()  # reads ANTHROPIC_API_KEY

SYSTEM = """You are an SRE writing the first draft of an incident report for the on-call engineer.
Use only the alert data and logs you are given. Do not guess facts that are not in them.
Write in plain English with these sections:
## Summary (2-3 sentences: what is broken and who is affected)
## Impact
## Likely cause (say how confident you are and why)
## Suggested next steps (short checklist of commands or dashboards to check)
## Timeline (from the alert timestamps)"""


def recent_error_logs(namespace: str, minutes: int = 15) -> str:
    query = f'{{k8s_namespace_name="{namespace}"}} |~ "(?i)(error|exception|traceback|timeout)"'
    params = urllib.parse.urlencode({
        "query": query,
        "limit": 60,
        "start": int((time.time() - minutes * 60) * 1e9),
    })
    try:
        with urllib.request.urlopen(f"{LOKI_URL}/loki/api/v1/query_range?{params}", timeout=10) as r:
            streams = json.load(r)["data"]["result"]
        lines = [line for s in streams for _, line in s["values"]]
        return "\n".join(lines[-60:]) or "(no error logs found)"
    except Exception as exc:
        return f"(could not read logs from Loki: {exc})"


def draft_summary(payload: dict) -> str:
    alerts = payload.get("alerts", [])
    namespace = payload.get("commonLabels", {}).get("namespace", "")
    logs = recent_error_logs(namespace) if namespace else "(alert has no namespace label)"
    prompt = (
        f"<alerts>\n{json.dumps(alerts, indent=2)}\n</alerts>\n\n"
        f"<logs namespace=\"{namespace}\">\n{logs}\n</logs>\n\n"
        "Write the incident draft."
    )
    response = client.beta.messages.create(
        model=MODEL,
        max_tokens=16000,
        system=SYSTEM,
        output_config={"effort": "medium"},
        betas=["server-side-fallback-2026-07-01"],
        fallbacks="default",  # if the model declines, the API retries on a fallback model
        messages=[{"role": "user", "content": prompt}],
    )
    if response.stop_reason == "refusal":
        return "The model declined to write a summary. Please triage manually."
    return "".join(b.text for b in response.content if b.type == "text")


def open_issue(title: str, body: str) -> None:
    if not (GITHUB_TOKEN and GITHUB_REPO):
        log.info("no GitHub token set, draft only logged:\n%s", body)
        return
    req = urllib.request.Request(
        f"https://api.github.com/repos/{GITHUB_REPO}/issues",
        data=json.dumps({"title": title, "body": body, "labels": ["incident"]}).encode(),
        headers={"Authorization": f"Bearer {GITHUB_TOKEN}", "Accept": "application/vnd.github+json"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=15) as r:
        log.info("opened issue %s", json.load(r)["html_url"])


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        self._reply(200, b"ok")

    def do_POST(self):
        if self.path != "/alerts":
            return self._reply(404, b"not found")
        payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
        self._reply(202, b"accepted")  # answer Alertmanager fast, then do the slow work
        if payload.get("status") != "firing":
            return
        name = payload.get("commonLabels", {}).get("alertname", "alert")
        try:
            open_issue(f"[incident] {name}", draft_summary(payload))
        except anthropic.APIError as exc:
            log.error("Claude API error: %s", exc)
        except Exception:
            log.exception("could not create incident draft")

    def _reply(self, code, body):
        self.send_response(code)
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    log.info("listening on :8080")
    ThreadingHTTPServer(("0.0.0.0", 8080), Handler).serve_forever()
