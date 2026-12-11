import os
from pathlib import Path
import subprocess
import tempfile
import textwrap
import unittest


WORKFLOW = Path(__file__).resolve().parents[2] / '.github/workflows/android-release.yml'


def shell_step(name):
    step = WORKFLOW.read_text().split(f'      - name: {name}\n', 1)[1]
    step = step.split('\n      - name: ', 1)[0]
    return textwrap.dedent(step.split('        run: |\n', 1)[1])


class AndroidReleaseWorkflowTest(unittest.TestCase):
    def test_tag_scopes(self):
        # Phone, Wear, GitHub release, GitHub-only testing, Google Play track.
        cases = {
            'v1.0.21-android-phone': ('true', 'false', 'true', 'false', 'alpha'),
            'v1.0.21-android-testing': ('true', 'false', 'true', 'true', 'alpha'),
            'v1.0.21-android-wear': ('false', 'true', 'false', 'false', 'alpha'),
            'v1.0.21-android-both': ('true', 'true', 'true', 'false', 'alpha'),
            'v1.0.21-android-all': ('true', 'true', 'true', 'false', 'alpha'),
            'v1.0.21-android': ('true', 'true', 'true', 'false', 'alpha'),
            'v1.0.21-all': ('true', 'true', 'true', 'false', 'alpha'),
            'v1.0.21': ('true', 'true', 'true', 'false', 'internal'),
        }
        for tag, expected in cases.items():
            with self.subTest(tag=tag), tempfile.TemporaryDirectory() as tmp:
                env_file = Path(tmp) / 'github-env'
                subprocess.run(
                    ['bash', '-e', '-c', shell_step('Resolve release scope and version')],
                    check=True,
                    env={**os.environ, 'GITHUB_EVENT_NAME': 'push',
                         'GITHUB_REF_TYPE': 'tag', 'GITHUB_REF_NAME': tag,
                         'GITHUB_RUN_NUMBER': '114', 'GITHUB_ENV': str(env_file)},
                )
                result = dict(line.split('=', 1) for line in env_file.read_text().splitlines())
                self.assertEqual(tuple(result[key] for key in (
                    'BUILD_PHONE', 'BUILD_WEAR', 'CREATE_GITHUB_RELEASE',
                    'GITHUB_ONLY_TESTING_RELEASE', 'GOOGLE_PLAY_TRACK',
                )), expected)
                self.assertEqual(result['RELEASE_VERSION'], '1.0.21')
                self.assertEqual(result['RELEASE_BUILD_NUMBER'], '114')

    def test_phone_only_release_description_does_not_promise_wear_packages(self):
        with tempfile.TemporaryDirectory() as tmp:
            notes = Path(tmp) / 'android-release-notes'
            notes.mkdir()
            for locale in ('pl-PL', 'en-US'):
                (notes / f'whatsnew-{locale}').write_text('Test notes')
            subprocess.run(
                ['bash', '-e', '-c', shell_step('Prepare GitHub Release description')],
                check=True,
                env={**os.environ, 'RUNNER_TEMP': tmp, 'BUILD_WEAR': 'false',
                     'GITHUB_ONLY_TESTING_RELEASE': 'false', 'GOOGLE_PLAY_TRACK': 'alpha'},
            )
            description = (Path(tmp) / 'github-release.md').read_text()
            self.assertIn('Android phone APK and app bundle', description)
            self.assertIn('Google Play phone track: alpha', description)
            self.assertNotIn('Wear OS', description)


if __name__ == '__main__':
    unittest.main()
