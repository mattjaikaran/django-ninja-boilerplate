#!/usr/bin/env python3
"""Tests for commit-subject-check. Run: python3 test_commit_subject_check.py"""
import importlib.machinery
import importlib.util
import os
import sys
import unittest

here = os.path.dirname(os.path.abspath(__file__))
loader = importlib.machinery.SourceFileLoader("ccs", os.path.join(here, "commit-subject-check"))
spec = importlib.util.spec_from_loader("ccs", loader)
ccs = importlib.util.module_from_spec(spec)
loader.exec_module(ccs)


class CommitSubjectCheck(unittest.TestCase):
    def ok(self, msg):
        self.assertEqual(ccs.check(msg), [], msg)

    def bad(self, msg):
        self.assertTrue(ccs.check(msg), "expected a problem for %r" % msg)

    def test_valid_with_scope(self):
        self.ok("feat(hooks): Add commit subject check\n")

    def test_valid_without_scope(self):
        self.ok("fix: Handle empty config\n")

    def test_exactly_50_chars_passes(self):
        subject = "feat(hooks): " + "A" * (50 - len("feat(hooks): "))
        self.assertEqual(len(subject), 50)
        self.ok(subject + "\n")

    def test_51_chars_fails(self):
        subject = "feat(hooks): " + "A" * (51 - len("feat(hooks): "))
        self.assertEqual(len(subject), 51)
        problems = ccs.check(subject + "\n")
        self.assertTrue(any("51 characters; the limit is 50" in p for p in problems))

    def test_real_long_subject_reports_length_and_case(self):
        msg = "feat(prism): add situational split coverage audit (S-PRISM-53)\n"
        problems = ccs.check(msg)
        self.assertTrue(any("62 characters; the limit is 50" in p for p in problems))
        self.assertTrue(any("capital letter" in p for p in problems))

    def test_lowercase_summary_fails(self):
        self.bad("feat(api): add endpoint\n")

    def test_trailing_period_fails(self):
        self.bad("fix(api): Handle nulls.\n")

    def test_co_authored_by_fails(self):
        self.bad("feat: Add thing\n\nCo-Authored-By: Someone <a@b.c>\n")

    def test_co_authored_by_lowercase_fails(self):
        self.bad("feat: Add thing\n\nco-authored-by: Someone <a@b.c>\n")

    def test_merge_skipped(self):
        self.ok("Merge branch 'main' into feature\n")

    def test_revert_quoted_skipped(self):
        self.ok('Revert "feat: add thing"\n')

    def test_fixup_skipped(self):
        self.ok("fixup! feat: whatever it was\n")

    def test_squash_and_amend_skipped(self):
        self.ok("squash! wip\n")
        self.ok("amend! wip\n")

    def test_empty_skipped(self):
        self.ok("")
        self.ok("\n\n")

    def test_comment_only_skipped(self):
        self.ok("# Please enter the commit message\n# lines\n")

    def test_comments_before_subject_are_ignored(self):
        self.ok("# comment\nfeat: Add thing\n")

    def test_unicode_counted_by_characters(self):
        # 49 characters but more than 49 bytes in UTF-8.
        subject = "feat(i18n): Add " + "é" * (50 - len("feat(i18n): Add "))
        self.assertEqual(len(subject), 50)
        self.assertGreater(len(subject.encode("utf-8")), 50)
        self.ok(subject + "\n")

    def test_unicode_over_limit_fails(self):
        subject = "feat(i18n): Add " + "é" * (51 - len("feat(i18n): Add "))
        self.assertTrue(any("51 characters" in p for p in ccs.check(subject + "\n")))

    def test_bad_type_fails(self):
        self.bad("wip: Something\n")

    def test_bad_scope_chars_fail(self):
        self.bad("feat(Hooks): Add thing\n")

    def test_main_exit_codes(self):
        import tempfile
        with tempfile.NamedTemporaryFile("w", delete=False) as fh:
            fh.write("feat: Add thing\n")
        try:
            self.assertEqual(ccs.main(["x", fh.name]), 0)
        finally:
            os.unlink(fh.name)
        with tempfile.NamedTemporaryFile("w", delete=False) as fh:
            fh.write("feat: add thing\n")
        try:
            self.assertEqual(ccs.main(["x", fh.name]), 1)
        finally:
            os.unlink(fh.name)
        self.assertEqual(ccs.main(["x"]), 2)

    def test_warns_on_missing_blank_line(self):
        self.assertEqual(len(ccs.warnings("feat(x): Add y\nbody here\n")), 1)
        self.assertEqual(ccs.warnings("feat(x): Add y\n\nbody here\n"), [])

    def test_warns_on_long_body_line(self):
        long = "word " * 16
        self.assertEqual(len(ccs.warnings("feat(x): Add y\n\n" + long + "\n")), 1)
        self.assertEqual(ccs.warnings("feat(x): Add y\n\n" + "word " * 14 + "\n"), [])

    def test_warnings_do_not_fail_commit(self):
        import tempfile
        with tempfile.NamedTemporaryFile("w", delete=False) as fh:
            fh.write("feat(x): Add y\nno blank line\n")
        try:
            self.assertEqual(ccs.main(["x", fh.name]), 0)
        finally:
            os.unlink(fh.name)


if __name__ == "__main__":
    unittest.main(verbosity=2)
