"""Post release announcements, develop commits and CI failures to Discord webhooks.

Never fails the calling job: a missing webhook or a Discord error is reported and skipped.

  discord_notify.py release <android|wear|ios> <version> <build> <notes_dir> [--stage beta|production] [--link URL]...
                    [--step "step name"]   (skip if this step already ran in an earlier attempt of the run)
  discord_notify.py commits   (reads the push event from GITHUB_EVENT_PATH)
  discord_notify.py ci        (reads the workflow_run event from GITHUB_EVENT_PATH)

Webhooks: release posts go to DISCORD_WEBHOOK_CHANGELOG, and beta builds also to DISCORD_WEBHOOK_BETA
with a Beta Updates ping (production builds ping Release Updates in the changelog instead).
commits and ci use DISCORD_WEBHOOK.
"""

import argparse
import json
import os
import sys
import urllib.error
import urllib.request
from pathlib import Path

PLATFORM_NAMES = {"android": "Android", "wear": "Wear OS", "ios": "iPhone"}
MAX_MESSAGE = 2000
MAX_COMMITS = 10
# Discord notification roles members opt into during onboarding (role IDs are not secret).
BETA_UPDATES_ROLE = "1577068440282337350"
RELEASE_UPDATES_ROLE = "1577068438872916109"


def post(content, ping=None, webhook_env="DISCORD_WEBHOOK"):
    url = os.environ.get(webhook_env, "").strip()
    if not url:
        print(f"{webhook_env} is not set; skipping Discord post")
        return
    if len(content) > MAX_MESSAGE:
        content = content[: MAX_MESSAGE - 1] + "…"
    body = {
        "content": content,
        "allowed_mentions": {"parse": [], "roles": [ping] if ping else []},
        "flags": 4,  # suppress link embeds
    }
    request = urllib.request.Request(
        url,
        data=json.dumps(body).encode(),
        method="POST",
        headers={"Content-Type": "application/json", "User-Agent": "diabeatthis-ci (github actions)"},
    )
    try:
        with urllib.request.urlopen(request, timeout=20):
            print("Posted to Discord")
    except (urllib.error.URLError, TimeoutError) as error:
        detail = error.read().decode()[:300] if isinstance(error, urllib.error.HTTPError) else error
        print(f"::warning::Discord post failed: {detail}")


def ran_in_earlier_attempt(step_name):
    """True if a re-run's earlier attempt already ran this announce step, so roles are not pinged twice.
    Needs GITHUB_TOKEN with actions: read; when it cannot tell, it returns False and the post goes out."""
    attempt = int(os.environ.get("GITHUB_RUN_ATTEMPT") or 1)
    token = os.environ.get("GITHUB_TOKEN")
    if attempt <= 1 or not token or not step_name:
        return False
    api = f"{os.environ.get('GITHUB_API_URL', 'https://api.github.com')}/repos/{os.environ['GITHUB_REPOSITORY']}"
    for earlier in range(1, attempt):
        request = urllib.request.Request(
            f"{api}/actions/runs/{os.environ['GITHUB_RUN_ID']}/attempts/{earlier}/jobs?per_page=100",
            headers={"Authorization": f"Bearer {token}", "Accept": "application/vnd.github+json",
                     "User-Agent": "diabeatthis-ci"})
        try:
            with urllib.request.urlopen(request, timeout=20) as response:
                jobs = json.load(response)["jobs"]
        except (urllib.error.URLError, TimeoutError, KeyError, ValueError) as error:
            print(f"::warning::could not check earlier attempts: {error}")
            return False
        for job in jobs:
            for step in job.get("steps") or []:
                if step.get("name") == step_name and step.get("conclusion") in ("success", "failure"):
                    return True
    return False


def release_message(platform, version, build, notes_dir, links, ping):
    notes = {
        locale: (Path(notes_dir) / f"whatsnew-{locale}").read_text(encoding="utf-8").strip()
        for locale in ("pl-PL", "en-US")
    }
    lines = []
    if ping:
        lines.append(f"<@&{ping}>")
    lines += [
        f"## {PLATFORM_NAMES[platform]} {version} (build {build})",
        "**🇵🇱 Co nowego**",
        notes["pl-PL"],
        "",
        "**🇬🇧 What's new**",
        notes["en-US"],
    ]
    if links:
        lines += ["", " · ".join(f"<{link}>" for link in links)]
    return "\n".join(lines)


def event():
    return json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text(encoding="utf-8"))


def commits_message(payload):
    commits = [c for c in payload.get("commits", []) if c.get("distinct", True)]
    if not commits:
        return None
    branch = payload["ref"].removeprefix("refs/heads/")
    noun = "commit" if len(commits) == 1 else "commits"
    lines = [f"**{len(commits)} new {noun} on `{branch}`** · <{payload['compare']}>"]
    for commit in commits[:MAX_COMMITS]:
        title = commit["message"].splitlines()[0]
        author = commit.get("author", {}).get("username") or commit.get("author", {}).get("name", "?")
        lines.append(f"[`{commit['id'][:7]}`](<{commit['url']}>) {title} — {author}")
    if len(commits) > MAX_COMMITS:
        lines.append(f"…and {len(commits) - MAX_COMMITS} more")
    return "\n".join(lines)


def ci_message(payload):
    run = payload["workflow_run"]
    if run.get("conclusion") not in ("failure", "timed_out", "startup_failure"):
        return None
    commit = (run.get("head_commit") or {}).get("message", "").splitlines()[:1]
    actor = (run.get("triggering_actor") or run.get("actor") or {}).get("login", "?")
    return "\n".join([
        f"**{run['name']} failed** on `{run['head_branch']}` ({run['event']}, by {actor})",
        f"{commit[0] if commit else ''}",
        f"<{run['html_url']}>",
    ]).replace("\n\n", "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    release = sub.add_parser("release")
    release.add_argument("platform", choices=PLATFORM_NAMES)
    release.add_argument("version")
    release.add_argument("build")
    release.add_argument("notes_dir")
    release.add_argument("--link", action="append", default=[])
    release.add_argument("--stage", choices=("beta", "production"), default="beta")
    release.add_argument("--step", help="name of the calling workflow step, to skip re-runs")
    sub.add_parser("commits")
    sub.add_parser("ci")
    args = parser.parse_args()

    try:
        if args.command == "release":
            if ran_in_earlier_attempt(args.step):
                print("Already announced in an earlier attempt of this run; skipping")
                return
            parts = (args.platform, args.version, args.build, args.notes_dir, args.link)
            if args.stage == "production":
                post(release_message(*parts, RELEASE_UPDATES_ROLE), RELEASE_UPDATES_ROLE, "DISCORD_WEBHOOK_CHANGELOG")
            else:
                post(release_message(*parts, None), None, "DISCORD_WEBHOOK_CHANGELOG")
                post(release_message(*parts, BETA_UPDATES_ROLE), BETA_UPDATES_ROLE, "DISCORD_WEBHOOK_BETA")
            return
        message = commits_message(event()) if args.command == "commits" else ci_message(event())
        if message:
            post(message)
        else:
            print("Nothing to post")
    except Exception as error:  # never break a release or CI run because of Discord
        print(f"::warning::Discord notification skipped: {error}")


if __name__ == "__main__":
    sys.exit(main())
