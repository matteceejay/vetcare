"""Ask Claude to review a pull request and post the result as a PR comment.

  python ai_review.py --kind code      --diff diff.txt --pr 12
  python ai_review.py --kind terraform --diff diff.txt --plan plan.txt --pr 12
"""

import argparse
import subprocess
import sys
from pathlib import Path

import anthropic

MAX_CHARS = 600_000  # far below the model's context window; bigger PRs get a note instead of a silent cut

PROMPTS = {
    "code": """You review pull requests for VetCare, a Python/FastAPI app deployed on Kubernetes with Helm and Argo CD.
Report only real problems: bugs, security issues, missing error handling, Kubernetes or Helm mistakes,
and changes that could break a canary release. Skip style nits.""",
    "terraform": """You review Terraform changes for an AWS platform (VPC, EKS, RDS, IAM, S3).
You get the diff and the `terraform plan` output. Point out: resources that will be destroyed or replaced,
security risks (public access, wide IAM, missing encryption), cost surprises, and drift between the diff and the plan.""",
}

FORMAT = """Write in Markdown for a GitHub comment:
### Summary
One or two sentences.
### Findings
A numbered list. For each: severity (High / Medium / Low), file and line if known, what is wrong, how to fix it.
Write "No blocking issues found." if there are none.
### Risk
Low / Medium / High, with one sentence why."""


def main() -> int:
    p = argparse.ArgumentParser()
    p.add_argument("--kind", choices=PROMPTS, required=True)
    p.add_argument("--diff", required=True)
    p.add_argument("--plan")
    p.add_argument("--pr", required=True)
    args = p.parse_args()

    diff = Path(args.diff).read_text()
    plan = Path(args.plan).read_text() if args.plan and Path(args.plan).exists() else ""
    if not diff.strip():
        print("empty diff, nothing to review")
        return 0

    if len(diff) + len(plan) > MAX_CHARS:
        body = "### AI review\nThis PR is too large for an automated review. Please split it into smaller PRs."
    else:
        content = f"<diff>\n{diff}\n</diff>"
        if plan:
            content += f"\n\n<terraform_plan>\n{plan}\n</terraform_plan>"
        client = anthropic.Anthropic()
        response = client.beta.messages.create(
            model="claude-opus-5-5",
            max_tokens=16000,
            system=PROMPTS[args.kind] + "\n\n" + FORMAT,
            output_config={"effort": "high"},
            betas=["server-side-fallback-2026-07-01"],
            fallbacks="default",
            messages=[{"role": "user", "content": content}],
        )
        if response.stop_reason == "refusal":
            text = "The model declined to review this change."
        else:
            text = "".join(b.text for b in response.content if b.type == "text")
        body = f"## AI {args.kind} review\n\n{text}\n\n<sub>First-pass review by Claude. A human still approves.</sub>"

    Path("review.md").write_text(body)
    subprocess.run(["gh", "pr", "comment", args.pr, "--body-file", "review.md"], check=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
