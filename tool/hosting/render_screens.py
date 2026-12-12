"""Regenerate the offline marketing PNGs, never connect to live services.

Run at repository root after flutter pub get, with LANDING_EMOJI_FONT pointing
to an Android NotoColorEmoji.ttf. Renderer-only font/label adjustments are
temporary. Do not run concurrently with development in the same worktree.
"""
from pathlib import Path
import os
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[2]
os.chdir(ROOT)
flutter = shutil.which("flutter") or str(Path.home() / "flutter/bin/flutter")
flutter = str(Path(flutter).resolve())
os.environ.setdefault("FLUTTER_ROOT", str(Path(flutter).parent.parent))
emoji = Path(os.environ.get("LANDING_EMOJI_FONT", "/tmp/dbt-landing-NotoColorEmoji.ttf"))
if not emoji.is_file():
    raise SystemExit("Set LANDING_EMOJI_FONT to Android NotoColorEmoji.ttf before rendering.")
os.environ["LANDING_EMOJI_FONT"] = str(emoji.resolve())

edits = [
 ('lib/features/family_request/presentation/treatment_request_form.dart', "label: Text(context.lang.familyChatSendTreatmentRequest),", "label: Text(context.lang.familyChatSendTreatmentRequest, style: const TextStyle(fontFamily: 'Roboto')),"),
 ('lib/features/family_chat/presentation/family_treatment_text.dart', "'piece' || 'szt.' => lang.familyChatUnitPiece,", "'piece' || 'szt.' => lang.localeName == 'en' ? 'piece' : lang.familyChatUnitPiece,"),
 ('lib/features/family_chat/presentation/family_chat_conversation.dart', "fontFamilyFallback: const ['Noto Color Emoji'],", "fontFamily: 'Noto Color Emoji', fontFamilyFallback: const ['Noto Color Emoji'],"),
 ('lib/features/dashboard/presentation/widgets/compact_loop_glucose_chart.dart', "style: TextStyle(\n            fontSize: 9,", "style: TextStyle(\n            fontFamily: 'Roboto',\n            fontSize: 9,"),
 ('lib/common/presentation/day/day_glucose_chart.dart', 'text: TextSpan(text: text, style: style),', "text: TextSpan(text: text, style: style.copyWith(fontFamily: 'Roboto')),"),
 ('lib/features/family_chat/presentation/family_chat_conversation.dart', 'child: Text(\n              widget.sendAfterSave\n                  ? context.lang.familyChatSendQuestion\n                  : context.lang.familyChatSaveQuestion,\n            ),', "child: Text(\n              widget.sendAfterSave\n                  ? context.lang.familyChatSendQuestion\n                  : context.lang.familyChatSaveQuestion,\n              style: const TextStyle(fontFamily: 'Roboto'),\n            ),"),
]

originals = {}
patched = {}
try:
    # Explicitly target only the handful of text widgets whose default Ahem
    # font in flutter_test differs from Android. The English mock quantity
    # uses the requested singular label; shipping app code stays unchanged.
    for path, old, new in edits:
        file = Path(path)
        original = file.read_bytes()
        content = original.decode()
        if content.count(old) != 1:
            raise RuntimeError(f"Renderer snippet changed: {path}")
        originals.setdefault(file, original)
        updated = content.replace(old, new).encode()
        file.write_bytes(updated)
        patched[file] = updated
    subprocess.run(
        [flutter, "test", "--no-pub",
         "tool/hosting/capture_screens_test.dart",
         "tool/hosting/capture_feature_screens_test.dart",
         "tool/hosting/capture_decision_screens_test.dart",
         "tool/hosting/capture_portion_screens_test.dart",
         "tool/hosting/capture_ai_screens_test.dart",
         "tool/hosting/capture_activity_screens_test.dart",
         "tool/hosting/capture_retrospective_meal_screens_test.dart",
         "--dart-define=LANDING_CAPTURE=true", "--reporter", "expanded"],
        check=True,
    )
finally:
    for file, original in originals.items():
        if file.read_bytes() != patched[file]:
            print(f"Concurrent edit detected; skipped restoration: {file}")
        else:
            file.write_bytes(original)

# These extra screenshots are diagnostic only; do not deploy them.
for language in ("pl", "en"):
    for name in ("family", "decision", "portion", "catalog", "history"):
        (ROOT / "hosting/public/screens" / language / f"{name}.png").unlink(missing_ok=True)
