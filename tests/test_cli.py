import contextlib
import io
import sys
import unittest
from unittest import mock

from jidoka.cli import main


def run(*args):
    out = io.StringIO()
    with mock.patch.object(sys, "argv", ["jidoka", *args]), contextlib.redirect_stdout(out):
        try:
            main()
            code = 0
        except SystemExit as e:
            code = e.code
    return code, out.getvalue()


class Help(unittest.TestCase):
    def test_top_level(self):
        code, out = run("--help")
        self.assertEqual(code, 0)
        self.assertIn("upgrade", out)

    def test_command_help_never_runs_script(self):
        for args in (("upgrade", "--help"), ("upgrade", "nosuch", "-h")):
            with mock.patch("os.execv") as execv:
                code, out = run(*args)
            self.assertEqual(code, 0)
            self.assertIn("Usage: jidoka upgrade", out)
            execv.assert_not_called()

    def test_unknown_command_fails(self):
        self.assertNotEqual(run("bogus")[0], 0)
        self.assertNotEqual(run()[0], 0)


if __name__ == "__main__":
    unittest.main()
