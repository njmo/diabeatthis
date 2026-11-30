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
        text = sync.render_known_issues([self.ISSUE], "pl")
        self.assertIn("[#12 Crash on start](<https://github.com/x/y/issues/12>) · Android", text)
        self.assertIn("Obejście: uruchom ponownie telefon", text)

    def test_english_list_uses_english_workaround(self):
        self.assertIn("Workaround: restart the phone", sync.render_known_issues([self.ISSUE], "en"))

    def test_empty_list(self):
        self.assertIn("Obecnie nie ma znanych problemów.", sync.render_known_issues([], "pl"))

    def test_long_list_fits_in_one_message(self):
        issues = [dict(self.ISSUE, number=n, title="x" * 150) for n in range(40)]
        self.assertLessEqual(len(sync.render_known_issues(issues, "both")), 2000)


if __name__ == "__main__":
    unittest.main()
