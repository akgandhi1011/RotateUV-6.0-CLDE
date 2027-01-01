"""Single source of truth for the expected worker version.

Five test files used to hardcode the version string, one of them as a regex
with escaped dots. A release bump that missed any one of them broke CI after
the push rather than before it, and an audit that greps for the plain form does
not see the escaped one. So nothing hardcodes it any more: the expected version
is read from the worker's own source, which is the thing being released.

Works both in the repository and in the CI staging tree, since both put src/
and tests/ side by side.
"""
import re
from pathlib import Path

_SOURCE = Path(__file__).resolve().parent.parent / "src" / "autoseam_worker.cpp"


def expected_version():
    """The version RUV_AUTOSEAM_VERSION is set to, e.g. '4.0.4.14-optionA-rc1'."""
    text = _SOURCE.read_text(encoding="utf-8", errors="replace")
    m = re.search(r'#define\s+RUV_AUTOSEAM_VERSION\s+"([^"]+)"', text)
    if not m:
        raise AssertionError("RUV_AUTOSEAM_VERSION not found in %s" % _SOURCE)
    return m.group(1)


def expected_banner():
    """The exact line the worker prints for --version."""
    return "RotateUV_AutoSeam " + expected_version()


def check(stdout, stderr=""):
    """Raise unless stdout is the worker's --version banner."""
    if stdout.strip() != expected_banner():
        raise AssertionError("Bad worker version: %r / %r (expected %r)"
                             % (stdout, stderr, expected_banner()))
