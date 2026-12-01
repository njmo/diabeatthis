"""Keep Discord bug forums and GitHub issues in sync.

Runs from the Discord sync workflow (cron + issue events). Every step is idempotent:
state lives in hidden markers inside the GitHub issue body, so no database is needed.

1. Template guard: new bug threads get the "New" tag and, when the app version or the
   device is missing, one bot reply asking for it.
2. Thread -> issue: once staff applies the moderated "Confirmed" tag, the thread becomes a
   GitHub issue (labels from tags) and the thread gets the issue link. Staff review comes
   first because the repository is public and reports may contain medical data, so a report
   whose title or text changed after the tag was applied (per the audit log) loses the tag
   and has to be confirmed again.
3. Issue status -> thread: closing (fixed / duplicate / not planned) or reopening an issue
   updates the thread tags and tells the reporter.
4. "Fixed in version X": when a release tag that contains the closing commit has a successful
   release workflow run, the thread is told which platform build has it.
5. Known issues: open issues labelled known-issue are rendered into bot messages in each
   known-issues channel, edited in place.

Environment: DISCORD_BOT_TOKEN (bot needs View Audit Log), GITHUB_TOKEN, GITHUB_REPOSITORY.
Pass --dry-run to only print. Release tags are read with git, so run it from a full checkout.
"""

import argparse
import base64
import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timedelta, timezone

GUILD = "1576994070058766517"
DISCORD_API = "https://discord.com/api/v10"
GITHUB_API = "https://api.github.com"

BUG_FORUMS = {"bug-reports": False, "beta-bugs": True}  # forum name -> is beta
KNOWN_ISSUE_CHANNELS = {"znane-problemy": "pl", "known-issues": "en", "beta-known-issues": "both"}
KNOWN_ISSUE_LABEL = "known-issue"
TRACKING_LABEL = "discord"

TAG_NEW = "Nowy / New"
TAG_CONFIRMED = "Potwierdzony / Confirmed"
TAG_IN_PROGRESS = "W trakcie / In progress"
TAG_FIXED = "Naprawiony / Fixed"
TAG_DUPLICATE = "Duplikat / Duplicate"
TAG_CANT_REPRODUCE = "Nie do odtworzenia / Can't reproduce"
STATUS_TAGS = {TAG_NEW, TAG_CONFIRMED, TAG_IN_PROGRESS, TAG_FIXED, TAG_DUPLICATE, TAG_CANT_REPRODUCE}
MAX_APPLIED_TAGS = 5
# Discord tag -> GitHub label
TAG_LABELS = {
    "Android": "platform: android", "iOS": "platform: ios", "Wear OS": "platform: wear-os",
    "Apple Watch": "platform: apple-watch", "Nightscout": "source: nightscout", "CGM": "source: cgm",
    "AAPS": "source: aaps",
}
# Discord tag -> release platform
TAG_PLATFORMS = {"Android": "android", "iOS": "ios", "Wear OS": "wear", "Apple Watch": "ios"}
PLATFORM_NAMES = {"android": "Android", "wear": "Wear OS", "ios": "iPhone"}
LABEL_PLATFORMS = {"platform: android": "Android", "platform: ios": "iOS",
                   "platform: wear-os": "Wear OS", "platform: apple-watch": "Apple Watch"}

TEMPLATE_WINDOW = timedelta(days=3)
VERSION_RE = re.compile(r"\b\d+\.\d+\.\d+\b|\bb\d{2,}\b|wersj|version|build", re.I)
DEVICE_RE = re.compile(
    r"pixel|samsung|galaxy|xiaomi|redmi|poco|oneplus|motorola|\bmoto\b|huawei|honor|oppo|realme|vivo|"
    r"sony|xperia|nokia|nothing|fairphone|iphone|ipad|telefon|phone|smartfon|android\s*\d+|ios\s*\d+",
    re.I,
)
THREAD_MARKER = "<!-- discord-thread: {} -->"
THREAD_RE = re.compile(r"<!-- discord-thread: (\d+) -->")
STATE_RE = re.compile(r"<!-- discord-state: (.*?) -->")
PENDING_RE = re.compile(r"<!-- discord-pending: ([A-Za-z0-9+/=]*) -->")
# release workflow file -> platforms a successful tag run ships
RELEASE_WORKFLOWS = {"android-release.yml": {"android", "wear"}, "ios-testflight.yml": {"ios"}}
DISCORD_EPOCH_MS = 1420070400000
AUDIT_THREAD_UPDATE = 111
AUDIT_PAGES = 10
MAX_MESSAGE = 2000

DRY_RUN = False


# ---------------------------------------------------------------- HTTP

def _request(method, url, headers, body=None):
    data = json.dumps(body).encode() if body is not None else None
    while True:
        request = urllib.request.Request(url, data=data, method=method, headers=headers)
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                raw = response.read()
                return json.loads(raw) if raw else None
        except urllib.error.HTTPError as error:
            if error.code == 429:
                time.sleep(float(json.loads(error.read()).get("retry_after", 1)) + 0.5)
                continue
            raise RuntimeError(f"{method} {url} -> {error.code}: {error.read().decode()[:300]}") from None


def discord(method, path, body=None, write=False):
    if write and DRY_RUN:
        print(f"  [dry-run] Discord {method} {path} {json.dumps(body, ensure_ascii=False)[:160] if body else ''}")
        return None
    headers = {"Authorization": f"Bot {os.environ['DISCORD_BOT_TOKEN']}", "Content-Type": "application/json",
               "User-Agent": "DiscordBot (https://github.com/njmo/diabeatthis, 1.0)"}
    return _request(method, DISCORD_API + path, headers, body)


def github(method, path, body=None, write=False):
    if write and DRY_RUN:
        print(f"  [dry-run] GitHub {method} {path} {json.dumps(body, ensure_ascii=False)[:160] if body else ''}")
        return None
    headers = {"Authorization": f"Bearer {os.environ['GITHUB_TOKEN']}", "Accept": "application/vnd.github+json",
               "Content-Type": "application/json", "User-Agent": "diabeatthis-discord-sync"}
    return _request(method, GITHUB_API + path, headers, body)


def repo():
    return os.environ["GITHUB_REPOSITORY"]


def say(thread_id, content):
    discord("POST", f"/channels/{thread_id}/messages",
            {"content": content, "allowed_mentions": {"parse": []}, "flags": 4}, write=True)


def github_pages(path, limit=None):
    """All items of a paginated GitHub list endpoint (path must already have a query string)."""
    items, page = [], 1
    while True:
        batch = github("GET", f"{path}&per_page=100&page={page}")
        batch = batch.get("workflow_runs", []) if isinstance(batch, dict) else batch
        items += batch
        if len(batch) < 100 or (limit and page >= limit):
            return items
        page += 1


# ---------------------------------------------------------------- pure helpers (unit tested)

def thread_language(tag_names):
    pl, en = "PL" in tag_names, "EN" in tag_names
    return "pl" if pl and not en else "en" if en and not pl else "both"


def localized(language, pl, en):
    return pl if language == "pl" else en if language == "en" else f"🇵🇱 {pl}\n🇬🇧 {en}"


def missing_template_fields(text):
    missing = []
    if not VERSION_RE.search(text):
        missing.append("version")
    if not DEVICE_RE.search(text):
        missing.append("device")
    return missing


def tag_platforms(tag):
    """Platforms a release tag ships to testers, or an empty set for internal builds."""
    match = re.fullmatch(r"v(\d+\.\d+\.\d+)(-.*)?", tag)
    if not match:
        return set()
    suffix = match.group(2) or ""
    return {
        "-android": {"android", "wear"}, "-android-both": {"android", "wear"}, "-android-all": {"android", "wear"},
        "-android-phone": {"android"}, "-android-testing": {"android"}, "-android-wear": {"wear"},
        "-ios": {"ios"}, "-all": {"android", "wear", "ios"},
    }.get(suffix, set())


def tag_version(tag):
    return tuple(int(part) for part in re.match(r"v(\d+)\.(\d+)\.(\d+)", tag).groups())


def neutralize(text):
    """Make reporter text inert in a GitHub issue: no hidden markers, no @mention notifications."""
    return text.replace("<!--", "&lt;!--").replace("-->", "--&gt;").replace("@", "@\u200b")


def thread_marker(body):
    """Thread id from the bot-written marker (the last one; imported text is neutralized)."""
    found = THREAD_RE.findall(body or "")
    return found[-1] if found else None


def read_state(body):
    found = STATE_RE.findall(body or "")
    return set(filter(None, found[-1].split(","))) if found else set()


def write_state(body, state):
    body = STATE_RE.sub("", body or "").rstrip("\n")
    return f"{body}\n<!-- discord-state: {','.join(sorted(state))} -->"


def closure_state(state, closed_at):
    """State for the issue's current closure: a closure not seen before starts its release notices over."""
    if not closed_at:
        return state
    key = f"closed:{closed_at}"
    if key in state:
        return state
    return {s for s in state if not s.startswith(("closed:", "released:"))} | {key}


def read_pending(body):
    found = PENDING_RE.findall(body or "")
    return base64.b64decode(found[-1]).decode() if found else None


def write_pending(body, content):
    body = PENDING_RE.sub("", body or "").rstrip("\n")
    if content is None:
        return body
    return f"{body}\n<!-- discord-pending: {base64.b64encode(content.encode()).decode()} -->"


def reopened_state(state):
    """State after a reopen: release notices belong to the earlier fix, so they start over."""
    return {s for s in state if not s.startswith(("status:", "released:"))} | {"status:open"}


def snowflake_time(snowflake):
    return datetime.fromtimestamp(((int(snowflake) >> 22) + DISCORD_EPOCH_MS) / 1000, timezone.utc)


def confirmed_at(entries, thread_id, confirmed_tag):
    """When the Confirmed tag was last added to a thread, and whether its title changed afterwards."""
    added, renamed = None, []
    for entry in entries:
        if entry.get("target_id") != thread_id:
            continue
        when = snowflake_time(entry["id"])
        for change in entry.get("changes") or []:
            if change.get("key") == "applied_tags":
                if confirmed_tag in (change.get("new_value") or []) and confirmed_tag not in (change.get("old_value") or []):
                    added = max(added, when) if added else when
            elif change.get("key") == "name":
                renamed.append(when)
    return added, any(added and when > added for when in renamed)


def chunk_lines(lines, limit=MAX_MESSAGE):
    """Split lines into messages of at most limit characters, keeping each issue's lines together."""
    chunks, current = [], ""
    for block in lines:
        block = block if len(block) <= limit else block[: limit - 1] + "…"
        candidate = f"{current}\n{block}" if current else block
        if len(candidate) > limit:
            chunks.append(current)
            candidate = block
        current = candidate
    return chunks + [current] if current else chunks


def workaround(body, language):
    found = {}
    for key, text in re.findall(r"(?im)^\s*\**(obejście|workaround)\**\s*:\s*\**\s*(.+?)\s*$", body or ""):
        found["pl" if key.lower().startswith("obej") else "en"] = text
    if language == "pl":
        return found.get("pl") or found.get("en")
    return found.get("en") or found.get("pl")


KNOWN_ISSUE_TITLES = {"pl": "# Znane problemy", "en": "# Known issues", "both": "# Znane problemy / Known issues"}


def render_known_issues(issues, language):
    """Known-issues messages; each starts with the title so the sync can find its own messages."""
    title = KNOWN_ISSUE_TITLES[language]
    subtitle = {
        "pl": "Lista aktualizuje się automatycznie z GitHuba.",
        "en": "This list updates automatically from GitHub.",
        "both": "Aktualizowane automatycznie z GitHuba / Updated automatically from GitHub.",
    }[language]
    if not issues:
        empty = {"pl": "Obecnie nie ma znanych problemów.", "en": "There are no known issues right now.",
                 "both": "Brak znanych problemów / No known issues right now."}[language]
        return [f"{title}\n{subtitle}\n\n{empty}"]
    blocks = []
    for issue in issues:
        platforms = [LABEL_PLATFORMS[label["name"]] for label in issue["labels"] if label["name"] in LABEL_PLATFORMS]
        block = f"• [#{issue['number']} {issue['title']}](<{issue['html_url']}>)"
        if platforms:
            block += f" · {', '.join(platforms)}"
        fix = workaround(issue.get("body"), "pl" if language == "pl" else "en")
        if fix:
            block += f"\n  {'Obejście' if language == 'pl' else 'Workaround'}: {fix}"
        blocks.append(block)
    reserve = len(title) + len(subtitle) + len(" (99/99)") + 3
    bodies = chunk_lines(blocks, MAX_MESSAGE - reserve)
    count = len(bodies)
    return [f"{title}{f' ({i + 1}/{count})' if count > 1 else ''}\n{subtitle}\n\n{body}"
            for i, body in enumerate(bodies)]


def is_known_issues_message(content, language):
    title = KNOWN_ISSUE_TITLES[language]
    first = (content or "").split("\n", 1)[0]
    return first == title or re.fullmatch(re.escape(title) + r" \(\d+/\d+\)", first) is not None


# ---------------------------------------------------------------- Discord state

class Forums:
    def __init__(self):
        channels = discord("GET", f"/guilds/{GUILD}/channels")
        self.channels = channels
        self.bot_id = discord("GET", "/users/@me")["id"]
        self.forums = {c["id"]: c for c in channels if c["type"] == 15 and c["name"] in BUG_FORUMS}
        self.tags = {fid: {t["id"]: t["name"] for t in f["available_tags"]} for fid, f in self.forums.items()}
        self.tag_ids = {fid: {name: tid for tid, name in tags.items()} for fid, tags in self.tags.items()}

    def threads(self):
        found = {}
        for thread in discord("GET", f"/guilds/{GUILD}/threads/active")["threads"]:
            if thread.get("parent_id") in self.forums:
                found[thread["id"]] = thread
        for forum_id in self.forums:
            before = ""
            while True:
                archived = discord("GET", f"/channels/{forum_id}/threads/archived/public?limit=100{before}")
                for thread in archived["threads"]:
                    found.setdefault(thread["id"], thread)
                if not archived.get("has_more") or not archived["threads"]:
                    break
                oldest = min(t["thread_metadata"]["archive_timestamp"] for t in archived["threads"])
                before = "&before=" + urllib.parse.quote(oldest)
        return list(found.values())

    def audit_entries(self):
        """Recent thread-update audit log entries (tag and title changes), fetched once per run."""
        if getattr(self, "_audit", None) is None:
            entries, before = [], ""
            for _ in range(AUDIT_PAGES):
                page = discord("GET", f"/guilds/{GUILD}/audit-logs?action_type={AUDIT_THREAD_UPDATE}&limit=100{before}")
                entries += page["audit_log_entries"]
                if len(page["audit_log_entries"]) < 100:
                    break
                before = f"&before={page['audit_log_entries'][-1]['id']}"
            self._audit = entries
        return self._audit

    def tag_names(self, thread):
        return {self.tags[thread["parent_id"]].get(tid) for tid in thread.get("applied_tags", [])} - {None}

    def set_status(self, thread, status_tag):
        """Replace the status tags of a thread, keeping language/platform tags."""
        forum = thread["parent_id"]
        keep = [tid for tid in thread.get("applied_tags", []) if self.tags[forum].get(tid) not in STATUS_TAGS]
        wanted = keep + ([self.tag_ids[forum][status_tag]] if status_tag else [])
        wanted = wanted[-MAX_APPLIED_TAGS:] if status_tag else wanted[:MAX_APPLIED_TAGS]
        if sorted(wanted) == sorted(thread.get("applied_tags", [])):
            return
        body = {"applied_tags": wanted}
        if thread.get("thread_metadata", {}).get("archived"):
            body["archived"] = False
        discord("PATCH", f"/channels/{thread['id']}", body, write=True)
        thread["applied_tags"] = wanted

    def history(self, channel_id, pages=10):
        messages, before = [], ""
        for _ in range(pages):
            batch = discord("GET", f"/channels/{channel_id}/messages?limit=100{before}")
            messages += batch
            if len(batch) < 100:
                break
            before = f"&before={batch[-1]['id']}"
        return messages

    def bot_said(self, channel_id, content):
        messages = discord("GET", f"/channels/{channel_id}/messages?limit=100")
        return any(m["author"]["id"] == self.bot_id and m["content"] == content for m in messages)

    def bot_posted(self, thread):
        messages = discord("GET", f"/channels/{thread['id']}/messages?limit=50")
        # the starter message (same id as the thread) is the report itself, not a bot reply
        return any(m["author"]["id"] == self.bot_id and m["id"] != thread["id"] for m in messages)


def thread_link(thread_id):
    return f"https://discord.com/channels/{GUILD}/{thread_id}"


# ---------------------------------------------------------------- GitHub state

def tracked_issues():
    """Issues linked to a thread, found by marker so removing the discord label cannot unlink them."""
    issues = {}
    for issue in github_pages(f"/repos/{repo()}/issues?state=all&sort=created&direction=asc"):
        thread_id = thread_marker(issue.get("body"))
        if thread_id and "pull_request" not in issue:
            issues.setdefault(thread_id, issue)  # the oldest issue wins if a thread was ever linked twice
    return issues


def ensure_labels(names):
    existing = {label["name"] for label in github_pages(f"/repos/{repo()}/labels?sort=name")}
    for name in sorted(set(names) - existing):
        color = "5865F2" if name == TRACKING_LABEL else "F1C40F" if name == "beta" else "BFD4F2"
        github("POST", f"/repos/{repo()}/labels", {"name": name, "color": color}, write=True)


def update_issue_state(issue, state):
    save_body(issue, write_state(issue["body"], state))


def save_body(issue, body):
    github("PATCH", f"/repos/{repo()}/issues/{issue['number']}", {"body": body}, write=True)
    issue["body"] = body


def deliver(forums, issue, state, thread_id, content):
    """Post a thread message exactly once, even across cancelled or failed runs.

    The new state and the message are saved on the issue as pending first. The pending mark is cleared
    only after the post succeeds, and a later run that finds it checks the thread before posting again."""
    save_body(issue, write_pending(write_state(issue["body"], state), content))
    say(thread_id, content)
    save_body(issue, write_pending(issue["body"], None))


def reconcile_pending(forums, issue, thread_id):
    """Finish a delivery an earlier run started. A failed history lookup raises, so nothing is guessed."""
    content = read_pending(issue["body"])
    if content is None:
        return
    if forums.bot_said(thread_id, content):
        print(f"[pending] #{issue['number']}: message was delivered")
    else:
        print(f"[pending] #{issue['number']}: posting undelivered message")
        say(thread_id, content)
    save_body(issue, write_pending(issue["body"], None))


def link_message(names, url):
    return localized(
        thread_language(names),
        f"Potwierdzone i przekazane do zespołu: <{url}>. Dam znać tutaj, gdy będzie poprawka.",
        f"Confirmed and tracked on GitHub: <{url}>. I'll post here when it's fixed.",
    )


def ensure_linked(forums, thread, issue):
    """Post the issue link in the thread once (also retried if the first attempt failed)."""
    state = read_state(issue["body"])
    if "linked" not in state:
        deliver(forums, issue, state | {"linked"}, thread["id"], link_message(forums.tag_names(thread), issue["html_url"]))


# ---------------------------------------------------------------- steps

def template_guard(forums, thread):
    created = thread.get("thread_metadata", {}).get("create_timestamp")
    if not created or datetime.now(timezone.utc) - datetime.fromisoformat(created) > TEMPLATE_WINDOW:
        return
    names = forums.tag_names(thread)
    if not names & STATUS_TAGS and len(thread.get("applied_tags", [])) < MAX_APPLIED_TAGS:
        print(f"[guard] thread {thread['id']}: tag New")
        forums.set_status(thread, TAG_NEW)
    if TAG_CONFIRMED in names or forums.bot_posted(thread):
        return
    starter = discord("GET", f"/channels/{thread['id']}/messages/{thread['id']}")
    missing = missing_template_fields(f"{thread['name']}\n{starter.get('content', '')}")
    if not missing:
        return
    pl = {"version": "wersję aplikacji (np. 1.0.17)", "device": "model telefonu lub zegarka i wersję Androida/iOS"}
    en = {"version": "the app version (e.g. 1.0.17)", "device": "your phone or watch model and Android/iOS version"}
    print(f"[guard] thread {thread['id']}: asking for {missing}")
    say(thread["id"], localized(
        thread_language(names),
        f"Dzięki za zgłoszenie! Dopisz proszę {' oraz '.join(pl[m] for m in missing)}. To bardzo przyspiesza naprawę.",
        f"Thanks for the report! Please add {' and '.join(en[m] for m in missing)}. It helps us fix it faster.",
    ))


def changed_since_confirmed(forums, thread, starter):
    """None if the report is unchanged since staff confirmed it, otherwise the reason it needs a new review."""
    confirmed_tag = forums.tag_ids[thread["parent_id"]][TAG_CONFIRMED]
    added, renamed = confirmed_at(forums.audit_entries(), thread["id"], confirmed_tag)
    if not added:
        return "no audit log entry for the Confirmed tag"
    edited = starter.get("edited_timestamp")
    if edited and datetime.fromisoformat(edited) > added:
        return "text edited after confirmation"
    if renamed:
        return "title changed after confirmation"
    return None


def create_issue(forums, thread):
    names = forums.tag_names(thread)
    forum = forums.forums[thread["parent_id"]]["name"]
    starter = discord("GET", f"/channels/{thread['id']}/messages/{thread['id']}")
    reason = changed_since_confirmed(forums, thread, starter)
    if reason == "no audit log entry for the Confirmed tag":
        # fail closed: without proof of when staff reviewed it, nothing is published
        print(f"::warning::thread {thread['id']}: {reason}; remove and re-apply the tag to publish")
        return
    if reason:
        print(f"[issue] thread {thread['id']}: {reason}; asking staff to confirm again")
        forums.set_status(thread, TAG_NEW)
        say(thread["id"], localized(
            thread_language(names),
            "Zgłoszenie zmieniło się po potwierdzeniu, więc zespół sprawdzi je jeszcze raz przed publikacją.",
            "The report changed after it was confirmed, so the team will review it again before publishing.",
        ))
        return
    labels = [TRACKING_LABEL, "bug"] + [TAG_LABELS[n] for n in sorted(names) if n in TAG_LABELS]
    if BUG_FORUMS[forum]:
        labels.append("beta")
    content = neutralize(starter.get("content", "").strip()) or "_(brak treści / no text)_"
    title = neutralize(thread["name"])
    attachments = starter.get("attachments", [])
    body = "\n".join([
        f"**Zgłoszenie z Discorda / Reported on Discord:** [{forum} → {title}]({thread_link(thread['id'])})",
        f"**Tagi / Tags:** {', '.join(sorted(names)) or '—'}",
        "",
        "---",
        "",
        "\n".join(f"> {line}" for line in content.splitlines()),
        "",
        f"_{len(attachments)} załącznik(i) / attachment(s) w wątku na Discordzie._" if attachments else "",
        "",
        "_Zgłoszenie sprawdzone przez zespół przed publikacją. / Reviewed by staff before publishing._",
        THREAD_MARKER.format(thread["id"]),
        "<!-- discord-state: status:open -->",
    ])
    ensure_labels(labels)
    print(f"[issue] creating from thread {thread['id']} labels={labels}")
    issue = github("POST", f"/repos/{repo()}/issues", {"title": title, "body": body, "labels": labels}, write=True)
    if issue:
        ensure_linked(forums, thread, issue)
    else:
        print(f"  [dry-run] would post: {link_message(names, '<issue url>')!r}")


def sync_status(forums, thread, issue):
    names = forums.tag_names(thread)
    language = thread_language(names)
    state = read_state(issue["body"])
    current = "status:open" if issue["state"] == "open" else f"status:{issue.get('state_reason') or 'completed'}"
    closure = closure_state(state, issue.get("closed_at") if issue["state"] == "closed" else None)
    if current in state:
        if closure != state:  # reopened and closed again between two syncs
            update_issue_state(issue, closure)
        return
    state = closure
    previous = next((s for s in state if s.startswith("status:")), "status:open")
    url = issue["html_url"]
    new_state = (state - {previous}) | {current}
    print(f"[status] #{issue['number']} {previous} -> {current}")
    if current == "status:completed":
        forums.set_status(thread, TAG_FIXED)
        if closing_commit(issue):
            message = (f"Naprawione w kodzie (<{url}>). Dam znać, w której wersji pojawi się poprawka.",
                       f"Fixed in code (<{url}>). I'll post which build ships the fix.")
        else:
            message = (f"Oznaczone jako naprawione: <{url}>.", f"Marked as fixed: <{url}>.")
    elif current == "status:duplicate":
        forums.set_status(thread, TAG_DUPLICATE)
        message = (f"Oznaczone jako duplikat: <{url}>.", f"Marked as a duplicate: <{url}>.")
    elif current == "status:not_planned":
        forums.set_status(thread, None)
        message = (f"Zamknięte bez zmian w kodzie: <{url}>. Szczegóły w issue.",
                   f"Closed without a code change: <{url}>. See the issue for details.")
    elif current == "status:open" and previous != "status:open":
        forums.set_status(thread, TAG_CONFIRMED)
        new_state = reopened_state(state)
        message = (f"Zgłoszenie otwarte ponownie: <{url}>.", f"Reopened: <{url}>.")
    else:
        update_issue_state(issue, new_state)
        return
    deliver(forums, issue, new_state, thread["id"], localized(language, *message))


def released_platforms(tag, successful_runs):
    """Platforms a tag actually shipped to: its suffix's platforms whose release workflow succeeded."""
    shipped = set()
    for workflow, platforms in RELEASE_WORKFLOWS.items():
        if tag in successful_runs.get(workflow, set()):
            shipped |= platforms
    return tag_platforms(tag) & shipped


def release_tags():
    """[(tag, platforms)] for release tags whose release workflow succeeded, oldest version first."""
    out = subprocess.run(["git", "tag", "--list", "v*"], capture_output=True, text=True, check=True).stdout
    successful = {
        workflow: {run["head_branch"] for run in github_pages(
            f"/repos/{repo()}/actions/workflows/{workflow}/runs?event=push&status=success", limit=5)}
        for workflow in RELEASE_WORKFLOWS
    }
    tags = [(tag, released_platforms(tag, successful)) for tag in out.split()]
    return sorted(((tag, platforms) for tag, platforms in tags if platforms), key=lambda item: tag_version(item[0]))


def tags_containing(sha):
    result = subprocess.run(["git", "tag", "--contains", sha, "--list", "v*"], capture_output=True, text=True)
    return set(result.stdout.split()) if result.returncode == 0 else None


def closing_commit(issue):
    events = github_pages(f"/repos/{repo()}/issues/{issue['number']}/events?sort=created")
    closes = [e for e in events if e["event"] == "closed"]
    return closes[-1].get("commit_id") if closes else None


def notify_release(forums, thread, issue, tags):
    if issue["state"] != "closed" or issue.get("state_reason") not in (None, "completed"):
        return
    state = read_state(issue["body"])
    names = forums.tag_names(thread)
    wanted = {TAG_PLATFORMS[n] for n in names if n in TAG_PLATFORMS} or {"any"}
    pending = {p for p in wanted if f"released:{p}" not in state}
    if not pending:
        return
    sha = closing_commit(issue)
    if not sha:
        return  # closed by hand: no commit to look for in releases
    containing = tags_containing(sha)
    if containing is None:
        print(f"::warning::#{issue['number']}: closing commit {sha[:7]} is not in this checkout")
        return
    shipped = {}
    for tag, platforms in tags:
        if tag in containing:
            for platform in platforms:
                shipped.setdefault(platform, tag)
    lines_pl, lines_en, done = [], [], set()
    for platform in sorted(pending):
        if platform == "any":
            if not shipped:
                continue
            platform_name, tag = min(((PLATFORM_NAMES[p], t) for p, t in shipped.items()), key=lambda x: tag_version(x[1]))
        elif platform in shipped:
            platform_name, tag = PLATFORM_NAMES[platform], shipped[platform]
        else:
            continue
        version = ".".join(map(str, tag_version(tag)))
        lines_pl.append(f"{platform_name} {version}")
        lines_en.append(f"{platform_name} {version}")
        done.add(f"released:{platform}")
    if not done:
        return
    print(f"[release] #{issue['number']} shipped in {lines_en}")
    deliver(forums, issue, state | done, thread["id"], localized(thread_language(names),
        f"Poprawka jest już w wersji: {', '.join(lines_pl)}. Zaktualizuj aplikację i daj znać, czy problem zniknął.",
        f"The fix is now in: {', '.join(lines_en)}. Please update and let us know if it's gone."))


def sync_known_issues(forums):
    issues = github_pages(f"/repos/{repo()}/issues?labels={KNOWN_ISSUE_LABEL}&state=open")
    issues = sorted((i for i in issues if "pull_request" not in i), key=lambda i: i["number"])
    for channel in forums.channels:
        language = KNOWN_ISSUE_CHANNELS.get(channel["name"])
        if not language or channel["type"] != 0:
            continue
        chunks = render_known_issues(issues, language)
        mine = [m for m in forums.history(channel["id"])
                if m["author"]["id"] == forums.bot_id and is_known_issues_message(m["content"], language)]
        mine.sort(key=lambda m: int(m["id"]))
        for index, content in enumerate(chunks):
            message = {"content": content, "allowed_mentions": {"parse": []}, "flags": 4}
            if index < len(mine):
                if mine[index]["content"] != content:
                    print(f"[known] updating list part {index + 1} in {channel['name']}")
                    discord("PATCH", f"/channels/{channel['id']}/messages/{mine[index]['id']}", message, write=True)
            else:
                print(f"[known] posting list part {index + 1} in {channel['name']}")
                discord("POST", f"/channels/{channel['id']}/messages", message, write=True)
        for extra in mine[len(chunks):]:
            discord("DELETE", f"/channels/{channel['id']}/messages/{extra['id']}", write=True)


def main():
    global DRY_RUN
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--dry-run", action="store_true")
    DRY_RUN = parser.parse_args().dry_run

    forums = Forums()
    issues = tracked_issues()
    tags = release_tags()
    failures = 0
    for thread in forums.threads():
        try:
            issue = issues.get(thread["id"])
            if issue:
                reconcile_pending(forums, issue, thread["id"])
                ensure_linked(forums, thread, issue)
                sync_status(forums, thread, issue)
                notify_release(forums, thread, issue, tags)
            elif TAG_CONFIRMED in forums.tag_names(thread):
                create_issue(forums, thread)
            else:
                template_guard(forums, thread)
        except Exception as error:  # one broken thread must not stop the others
            failures += 1
            print(f"::warning::thread {thread['id']}: {error}")
    try:
        sync_known_issues(forums)
    except Exception as error:
        failures += 1
        print(f"::warning::known issues: {error}")
    print(f"Done with {failures} warning(s)")


if __name__ == "__main__":
    sys.exit(main())
