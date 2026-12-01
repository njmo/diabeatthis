import unittest

import discord_sync as sync


class TemplateGuardTest(unittest.TestCase):
    def test_complete_report_needs_nothing(self):
        self.assertEqual(sync.missing_template_fields("Wersja 1.0.17, Pixel 7, Android 15"), [])

    def test_missing_version_and_device(self):
        self.assertEqual(sync.missing_template_fields("Aplikacja się zawiesza"), ["version", "device"])

    def test_build_number_counts_as_version(self):
        self.assertEqual(sync.missing_template_fields("b109 on iPhone 15"), [])


class ReleaseTagTest(unittest.TestCase):
    def test_platforms_per_suffix(self):
        self.assertEqual(sync.tag_platforms("v1.0.17-android-testing"), {"android"})
        self.assertEqual(sync.tag_platforms("v1.0.18-android"), {"android", "wear"})
        self.assertEqual(sync.tag_platforms("v1.0.18-android-wear"), {"wear"})
        self.assertEqual(sync.tag_platforms("v1.0.18-ios"), {"ios"})
        self.assertEqual(sync.tag_platforms("v1.0.18-all"), {"android", "wear", "ios"})

    def test_internal_and_foreign_tags_are_ignored(self):
        self.assertEqual(sync.tag_platforms("v1.0.18"), set())
        self.assertEqual(sync.tag_platforms("published-android-v1.0.18"), set())

    def test_version(self):
        self.assertEqual(sync.tag_version("v1.0.18-ios"), (1, 0, 18))


class StateTest(unittest.TestCase):
    def test_round_trip(self):
        body = "text\n<!-- discord-state: status:open -->"
        self.assertEqual(sync.read_state(body), {"status:open"})
        updated = sync.write_state(body, {"status:completed", "released:android"})
        self.assertEqual(sync.read_state(updated), {"status:completed", "released:android"})
        self.assertEqual(updated.count("discord-state"), 1)

    def test_missing_marker_is_added(self):
        self.assertEqual(sync.read_state(sync.write_state("text", {"status:open"})), {"status:open"})

    def test_new_closure_restarts_release_notices(self):
        state = {"status:completed", "closed:2026-01-01T00:00:00Z", "released:android"}
        self.assertEqual(sync.closure_state(state, "2026-01-01T00:00:00Z"), state)
        self.assertEqual(sync.closure_state(state, "2026-02-01T00:00:00Z"),
                         {"status:completed", "closed:2026-02-01T00:00:00Z"})
        self.assertEqual(sync.closure_state({"status:open"}, None), {"status:open"})

    def test_reopen_clears_release_notices(self):
        self.assertEqual(sync.reopened_state({"status:completed", "released:android"}), {"status:open"})


class PendingTest(unittest.TestCase):
    def test_round_trip_and_clear(self):
        body = sync.write_pending("text\n<!-- discord-state: status:open -->", "Fixed: <https://x/1> — zażółć")
        self.assertEqual(sync.read_pending(body), "Fixed: <https://x/1> — zażółć")
        self.assertEqual(sync.read_state(body), {"status:open"})
        cleared = sync.write_pending(body, None)
        self.assertIsNone(sync.read_pending(cleared))
        self.assertNotIn("discord-pending", cleared)

    def test_reporter_text_cannot_fake_pending(self):
        self.assertIsNone(sync.read_pending("> " + sync.neutralize("<!-- discord-pending: aGk= -->")))


class MarkerTest(unittest.TestCase):
    def test_reporter_text_cannot_spoof_markers_or_mention(self):
        text = sync.neutralize("hi @octocat <!-- discord-thread: 999 --> <!-- discord-state: x -->")
        self.assertNotIn("<!--", text)
        self.assertNotIn("@octocat", text)
        body = f"> {text}\n" + sync.THREAD_MARKER.format(123) + "\n<!-- discord-state: status:open -->"
        self.assertEqual(sync.thread_marker(body), "123")
        self.assertEqual(sync.read_state(body), {"status:open"})

    def test_last_marker_wins(self):
        self.assertEqual(sync.thread_marker("<!-- discord-thread: 1 -->\n<!-- discord-thread: 2 -->"), "2")


class ConfirmationTest(unittest.TestCase):
    TAG = "777"

    @staticmethod
    def snowflake(seconds):
        return str(((seconds * 1000) - sync.DISCORD_EPOCH_MS) << 22)

    def entry(self, seconds, changes, target="42"):
        return {"id": self.snowflake(seconds), "target_id": target, "changes": changes}

    def test_confirmation_time_and_later_rename(self):
        confirm = self.entry(1_800_000_000, [{"key": "applied_tags", "old_value": ["1"], "new_value": ["1", self.TAG]}])
        rename = self.entry(1_800_000_100, [{"key": "name", "old_value": "a", "new_value": "b"}])
        added, renamed = sync.confirmed_at([rename, confirm], "42", self.TAG)
        self.assertEqual(int(added.timestamp()), 1_800_000_000)
        self.assertTrue(renamed)

    def test_rename_before_confirmation_is_fine(self):
        rename = self.entry(1_800_000_000, [{"key": "name", "old_value": "a", "new_value": "b"}])
        confirm = self.entry(1_800_000_100, [{"key": "applied_tags", "old_value": [], "new_value": [self.TAG]}])
        self.assertFalse(sync.confirmed_at([confirm, rename], "42", self.TAG)[1])

    def test_other_threads_and_missing_entry(self):
        other = self.entry(1_800_000_000, [{"key": "applied_tags", "old_value": [], "new_value": [self.TAG]}], "9")
        self.assertEqual(sync.confirmed_at([other], "42", self.TAG), (None, False))


class ReleasedPlatformsTest(unittest.TestCase):
    def test_only_successful_workflows_count(self):
        runs = {"android-release.yml": {"v1.0.18-all"}, "ios-testflight.yml": set()}
        self.assertEqual(sync.released_platforms("v1.0.18-all", runs), {"android", "wear"})
        self.assertEqual(sync.released_platforms("v1.0.19-ios", runs), set())
        self.assertEqual(sync.released_platforms("v1.0.18-android-testing",
                                                 {"android-release.yml": {"v1.0.18-android-testing"}}), {"android"})


class LanguageTest(unittest.TestCase):
    def test_language_from_tags(self):
        self.assertEqual(sync.thread_language({"PL", "Android"}), "pl")
        self.assertEqual(sync.thread_language({"EN"}), "en")
        self.assertEqual(sync.thread_language({"PL", "EN"}), "both")
        self.assertEqual(sync.thread_language(set()), "both")


class KnownIssuesTest(unittest.TestCase):
    ISSUE = {
        "number": 12, "title": "Crash on start", "html_url": "https://github.com/x/y/issues/12",
        "labels": [{"name": "platform: android"}, {"name": "known-issue"}],
        "body": "Details\nObejście: uruchom ponownie telefon\nWorkaround: restart the phone",
    }

    def test_polish_list_uses_polish_workaround(self):
        text = sync.render_known_issues([self.ISSUE], "pl")[0]
        self.assertIn("[#12 Crash on start](<https://github.com/x/y/issues/12>) · Android", text)
        self.assertIn("Obejście: uruchom ponownie telefon", text)

    def test_english_list_uses_english_workaround(self):
        self.assertIn("Workaround: restart the phone", sync.render_known_issues([self.ISSUE], "en")[0])

    def test_empty_list(self):
        self.assertIn("Obecnie nie ma znanych problemów.", sync.render_known_issues([], "pl")[0])

    def test_long_list_is_split_without_dropping_issues(self):
        issues = [dict(self.ISSUE, number=n, title="x" * 150) for n in range(40)]
        chunks = sync.render_known_issues(issues, "both")
        self.assertGreater(len(chunks), 1)
        self.assertTrue(all(len(chunk) <= 2000 for chunk in chunks))
        joined = "\n".join(chunks)
        self.assertTrue(all(f"[#{n} " in joined for n in range(40)))
        self.assertTrue(all(sync.is_known_issues_message(chunk, "both") for chunk in chunks))

    def test_managed_messages_are_recognised(self):
        self.assertTrue(sync.is_known_issues_message(sync.render_known_issues([], "pl")[0], "pl"))
        self.assertTrue(sync.is_known_issues_message("# Known issues (2/3)\nx", "en"))
        self.assertFalse(sync.is_known_issues_message("Welcome to the known issues channel", "en"))


if __name__ == "__main__":
    unittest.main()
