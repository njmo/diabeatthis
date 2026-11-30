"""Keep Discord bug forums and GitHub issues in sync.

Runs from the Discord sync workflow (cron + issue events). Every step is idempotent:
state lives in hidden markers inside the GitHub issue body, so no database is needed.

1. Template guard: new bug threads get the "New" tag and, when the app version or the
   device is missing, one bot reply asking for it.
2. Thread -> issue: once staff applies the moderated "Confirmed" tag, the thread becomes a
   GitHub issue (labels from tags) and the thread gets the issue link. Staff review comes
   first because the repository is public and reports may contain medical data.
3. Issue status -> thread: closing (fixed / duplicate / not planned) or reopening an issue
   updates the thread tags and tells the reporter.
4. "Fixed in version X": when a release tag that contains the fix appears, the thread is told
   which platform build has it.
5. Known issues: open issues labelled known-issue are rendered into one bot message in each
   known-issues channel, edited in place.

Environment: DISCORD_BOT_TOKEN, GITHUB_TOKEN, GITHUB_REPOSITORY. Pass --dry-run to only print.
Release tags are read with git, so run it from a checkout that has tags.
"""

import argparse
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
STATE_RE = re.compile(r"<!-- discord-state: (.*?) -->")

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


def read_state(body):
    match = STATE_RE.search(body or "")
    return set(filter(None, match.group(1).split(","))) if match else set()


def write_state(body, state):
    marker = f"<!-- discord-state: {','.join(sorted(state))} -->"
    return STATE_RE.sub(marker, body) if STATE_RE.search(body) else f"{body}\n{marker}"


def workaround(body, language):
    found = {}
    for key, text in re.findall(r"(?im)^\s*\**(obejście|workaround)\**\s*:\s*\**\s*(.+?)\s*$", body or ""):
        found["pl" if key.lower().startswith("obej") else "en"] = text
    if language == "pl":
        return found.get("pl") or found.get("en")
    return found.get("en") or found.get("pl")


def render_known_issues(issues, language):
    header = {
        "pl": "# Znane problemy\nLista aktualizuje się automatycznie z GitHuba.",
        "en": "# Known issues\nThis list updates automatically from GitHub.",
        "both": "# Znane problemy / Known issues\nAktualizowane automatycznie z GitHuba / Updated automatically from GitHub.",
    }[language]
    if not issues:
        empty = {"pl": "Obecnie nie ma znanych problemów.", "en": "There are no known issues right now.",
                 "both": "Brak znanych problemów / No known issues right now."}[language]
        return f"{header}\n\n{empty}"
    lines = [header, ""]
    for issue in issues:
        platforms = [LABEL_PLATFORMS[label["name"]] for label in issue["labels"] if label["name"] in LABEL_PLATFORMS]
        line = f"• [#{issue['number']} {issue['title']}](<{issue['html_url']}>)"
        if platforms:
            line += f" · {', '.join(platforms)}"
        lines.append(line)
        fix = workaround(issue.get("body"), "pl" if language == "pl" else "en")
        if fix:
            lines.append(f"  {'Obejście' if language == 'pl' else 'Workaround'}: {fix}")
    text = "\n".join(lines)
    return text if len(text) <= 2000 else text[:1990].rsplit("\n", 1)[0] + "\n…"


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
            archived = discord("GET", f"/channels/{forum_id}/threads/archived/public?limit=50")
            for thread in archived["threads"]:
                found.setdefault(thread["id"], thread)
        return list(found.values())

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

    def bot_posted(self, thread):
        messages = discord("GET", f"/channels/{thread['id']}/messages?limit=50")
        # the starter message (same id as the thread) is the report itself, not a bot reply
        return any(m["author"]["id"] == self.bot_id and m["id"] != thread["id"] for m in messages)


def thread_link(thread_id):
    return f"https://discord.com/channels/{GUILD}/{thread_id}"


# ---------------------------------------------------------------- GitHub state

def tracked_issues():
    issues, page = {}, 1
    while True:
        batch = github("GET", f"/repos/{repo()}/issues?labels={TRACKING_LABEL}&state=all&per_page=100&page={page}")
        for issue in batch:
            match = re.search(r"<!-- discord-thread: (\d+) -->", issue.get("body") or "")
            if match and "pull_request" not in issue:
                issues[match.group(1)] = issue
        if len(batch) < 100:
            return issues
        page += 1


def ensure_labels(names):
    existing = {label["name"] for label in github("GET", f"/repos/{repo()}/labels?per_page=100")}
    for name in sorted(set(names) - existing):
        color = "5865F2" if name == TRACKING_LABEL else "F1C40F" if name == "beta" else "BFD4F2"
        github("POST", f"/repos/{repo()}/labels", {"name": name, "color": color}, write=True)


def update_issue_state(issue, state):
    body = write_state(issue["body"], state)
    github("PATCH", f"/repos/{repo()}/issues/{issue['number']}", {"body": body}, write=True)
    issue["body"] = body


# ---------------------------------------------------------------- steps

def template_guard(forums, thread):
    created = thread.get("thread_metadata", {}).get("create_timestamp")
    if not created or datetime.now(timezone.utc) - datetime.fromisoformat(created) > TEMPLATE_WINDOW:
        return
    names = forums.tag_names(thread)
    if not names & STATUS_TAGS and len(thread.get("applied_tags", [])) < MAX_APPLIED_TAGS:
        print(f"[guard] {thread['name']}: tag New")
        forums.set_status(thread, TAG_NEW)
    if TAG_CONFIRMED in names or forums.bot_posted(thread):
        return
    starter = discord("GET", f"/channels/{thread['id']}/messages/{thread['id']}")
    missing = missing_template_fields(f"{thread['name']}\n{starter.get('content', '')}")
    if not missing:
        return
    pl = {"version": "wersję aplikacji (np. 1.0.17)", "device": "model telefonu lub zegarka i wersję Androida/iOS"}
    en = {"version": "the app version (e.g. 1.0.17)", "device": "your phone or watch model and Android/iOS version"}
    print(f"[guard] {thread['name']}: asking for {missing}")
    say(thread["id"], localized(
        thread_language(names),
        f"Dzięki za zgłoszenie! Dopisz proszę {' oraz '.join(pl[m] for m in missing)}. To bardzo przyspiesza naprawę.",
        f"Thanks for the report! Please add {' and '.join(en[m] for m in missing)}. It helps us fix it faster.",
    ))


def create_issue(forums, thread):
    names = forums.tag_names(thread)
    forum = forums.forums[thread["parent_id"]]["name"]
    starter = discord("GET", f"/channels/{thread['id']}/messages/{thread['id']}")
    labels = [TRACKING_LABEL, "bug"] + [TAG_LABELS[n] for n in sorted(names) if n in TAG_LABELS]
    if BUG_FORUMS[forum]:
        labels.append("beta")
    content = starter.get("content", "").strip() or "_(brak treści / no text)_"
    attachments = starter.get("attachments", [])
    body = "\n".join([
        f"**Zgłoszenie z Discorda / Reported on Discord:** [{forum} → {thread['name']}]({thread_link(thread['id'])})",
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
    print(f"[issue] creating from thread {thread['name']!r} labels={labels}")
    issue = github("POST", f"/repos/{repo()}/issues", {"title": thread["name"], "body": body, "labels": labels}, write=True)
    url = issue["html_url"] if issue else "<issue url>"
    say(thread["id"], localized(
        thread_language(names),
        f"Potwierdzone i przekazane do zespołu: <{url}>. Dam znać tutaj, gdy będzie poprawka.",
        f"Confirmed and tracked on GitHub: <{url}>. I'll post here when it's fixed.",
    ))


def sync_status(forums, thread, issue):
    names = forums.tag_names(thread)
    language = thread_language(names)
    state = read_state(issue["body"])
    current = "status:open" if issue["state"] == "open" else f"status:{issue.get('state_reason') or 'completed'}"
    if current in state:
        return
    previous = next((s for s in state if s.startswith("status:")), "status:open")
    url = issue["html_url"]
    print(f"[status] #{issue['number']} {previous} -> {current}")
    if current == "status:completed":
        forums.set_status(thread, TAG_FIXED)
        say(thread["id"], localized(language,
            f"Naprawione w kodzie (<{url}>). Dam znać, w której wersji pojawi się poprawka.",
            f"Fixed in code (<{url}>). I'll post which build ships the fix."))
    elif current == "status:duplicate":
        forums.set_status(thread, TAG_DUPLICATE)
        say(thread["id"], localized(language, f"Oznaczone jako duplikat: <{url}>.", f"Marked as a duplicate: <{url}>."))
    elif current == "status:not_planned":
        forums.set_status(thread, None)
        say(thread["id"], localized(language,
            f"Zamknięte bez zmian w kodzie: <{url}>. Szczegóły w issue.",
            f"Closed without a code change: <{url}>. See the issue for details."))
    elif current == "status:open" and previous != "status:open":
        forums.set_status(thread, TAG_CONFIRMED)
        say(thread["id"], localized(language, f"Zgłoszenie otwarte ponownie: <{url}>.", f"Reopened: <{url}>."))
    update_issue_state(issue, (state - {previous}) | {current})


def release_tags():
    """[(tag, created_unix)] for release tags that reach testers, oldest version first."""
    out = subprocess.run(["git", "for-each-ref", "--format=%(refname:short) %(creatordate:unix)", "refs/tags/v*"],
                         capture_output=True, text=True, check=True).stdout
    tags = [(name, int(ts)) for name, ts in (line.split() for line in out.splitlines()) if tag_platforms(name)]
    return sorted(tags, key=lambda item: (tag_version(item[0]), item[1]))


def tags_containing(sha):
    result = subprocess.run(["git", "tag", "--contains", sha, "--list", "v*"], capture_output=True, text=True)
    return set(result.stdout.split()) if result.returncode == 0 else None


def closing_commit(issue):
    events = github("GET", f"/repos/{repo()}/issues/{issue['number']}/events?per_page=100")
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
    containing = tags_containing(sha) if sha else None
    closed_at = datetime.fromisoformat(issue["closed_at"].replace("Z", "+00:00")).timestamp()
    shipped = {}
    for tag, created in tags:
        included = tag in containing if containing is not None else created >= closed_at
        if not included:
            continue
        for platform in tag_platforms(tag):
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
    say(thread["id"], localized(thread_language(names),
        f"Poprawka jest już w wersji: {', '.join(lines_pl)}. Zaktualizuj aplikację i daj znać, czy problem zniknął.",
        f"The fix is now in: {', '.join(lines_en)}. Please update and let us know if it's gone."))
    update_issue_state(issue, state | done)


def sync_known_issues(forums):
    issues = github("GET", f"/repos/{repo()}/issues?labels={KNOWN_ISSUE_LABEL}&state=open&per_page=50")
    issues = sorted((i for i in issues if "pull_request" not in i), key=lambda i: i["number"])
    for channel in forums.channels:
        language = KNOWN_ISSUE_CHANNELS.get(channel["name"])
        if not language or channel["type"] != 0:
            continue
        content = render_known_issues(issues, language)
        mine = [m for m in discord("GET", f"/channels/{channel['id']}/messages?limit=50")
                if m["author"]["id"] == forums.bot_id]
        mine.sort(key=lambda m: int(m["id"]))
        if not mine:
            print(f"[known] posting list in {channel['name']}")
            discord("POST", f"/channels/{channel['id']}/messages",
                    {"content": content, "allowed_mentions": {"parse": []}, "flags": 4}, write=True)
            continue
        if mine[0]["content"] != content:
            print(f"[known] updating list in {channel['name']}")
            discord("PATCH", f"/channels/{channel['id']}/messages/{mine[0]['id']}", {"content": content, "flags": 4},
                    write=True)
        for extra in mine[1:]:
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
                sync_status(forums, thread, issue)
                notify_release(forums, thread, issue, tags)
            elif TAG_CONFIRMED in forums.tag_names(thread):
                create_issue(forums, thread)
            else:
                template_guard(forums, thread)
        except Exception as error:  # one broken thread must not stop the others
            failures += 1
            print(f"::warning::thread {thread['id']} ({thread.get('name')}): {error}")
    try:
        sync_known_issues(forums)
    except Exception as error:
        failures += 1
        print(f"::warning::known issues: {error}")
    print(f"Done with {failures} warning(s)")


if __name__ == "__main__":
    sys.exit(main())
