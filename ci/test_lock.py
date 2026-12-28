"""ci/lock.sh and ci/stage.sh: only a 404 means "not there yet"."""
import os
import platform
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ARCH = {"x86_64": "amd64", "aarch64": "arm64"}[platform.machine()]

# regctl answers each read with STUB_ERROR (on stderr) or STUB_LOCK; docker is
# what ci/toolchain-lock.sh and a stage build would run.
REGCTL = r"""#!/usr/bin/env bash
echo "$*" >>"$STUB_CALLS"
case "$1 $2" in
  "artifact put") cat >/dev/null ;;
  "artifact get"|"manifest head")
    if [ -n "${STUB_ERROR:-}" ]; then echo "$STUB_ERROR" >&2; exit 1; fi
    echo "${STUB_LOCK:-sha256:1}" ;;
  *) echo "unexpected: $*" >&2; exit 2 ;;
esac
"""
DOCKER = """#!/usr/bin/env bash
echo "docker $*" >>"$STUB_CALLS"
case "$1" in run) cat >/dev/null; echo "(1/1) Installing gcc (1-r0)" ;; esac
"""
NOT_FOUND = "failed to request manifest get ghcr.io/x/stage:y: request failed: not found [http 404]"
REFUSED = [
    "failed to request manifest get: request failed: unauthorized [http 401]",
    "failed to request manifest get: request failed: forbidden [http 403]",
    'Get "https://ghcr.io/v2/": x509: certificate signed by unknown authority',
]


class Stubbed(unittest.TestCase):
    def run_ci(self, *cmd, **stub):
        with tempfile.TemporaryDirectory() as tmp:
            for name, body in (("regctl", REGCTL), ("docker", DOCKER)):
                Path(tmp, name).write_text(body)
                Path(tmp, name).chmod(0o755)
            calls = Path(tmp, "calls")
            calls.touch()
            env = dict(os.environ, PATH=tmp + os.pathsep + os.environ["PATH"], STUB_CALLS=str(calls),
                       STAGE_REPO="ghcr.io/x/stage", TOOLCHAIN_LOCK="gcc=1", RETRY_DELAYS="0",
                       FORCE="0", PUSH="1", **stub)  # the workflow sets both for the whole run
            done = subprocess.run([str(ROOT / cmd[0]), *cmd[1:]], env=env, capture_output=True, text=True, timeout=60)
            return done, calls.read_text().splitlines()


class TestLock(Stubbed):
    def test_an_existing_lock_is_reused(self):
        done, calls = self.run_ci("ci/lock.sh", STUB_LOCK="gcc=2")
        self.assertEqual((done.returncode, done.stdout), (0, "gcc=2\n"), done.stderr)
        self.assertEqual(len(calls), 1)

    def test_a_404_resolves_and_pushes_a_new_one(self):
        done, calls = self.run_ci("ci/lock.sh", STUB_ERROR=NOT_FOUND)
        self.assertEqual((done.returncode, done.stdout), (0, "gcc=1-r0\n"), done.stderr)
        self.assertTrue(any(c.startswith("artifact put") for c in calls), calls)

    def test_any_other_error_fails_and_pushes_nothing(self):
        for error in REFUSED:
            with self.subTest(error=error):
                done, calls = self.run_ci("ci/lock.sh", STUB_ERROR=error)
                self.assertEqual((done.returncode, done.stdout, len(calls)), (1, "", 1), done.stderr)

    def test_a_busy_registry_is_retried_then_fails(self):
        done, calls = self.run_ci("ci/lock.sh", STUB_ERROR="request failed [http 503]")
        self.assertEqual((done.returncode, len(calls)), (1, 2), done.stderr)
        self.assertFalse(any("put" in c for c in calls))


class TestStageExists(Stubbed):
    ARGS = ("ci/stage.sh", "ensure", "xtrabackup", "8.4")

    def builds(self, calls):
        return [c for c in calls if c.startswith("docker buildx build")]

    def test_an_existing_stage_is_reused(self):
        done, calls = self.run_ci(*self.ARGS)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn(f"reuse ghcr.io/x/stage:xtrabackup-8.4-{ARCH}-", done.stdout)
        self.assertEqual(self.builds(calls), [])

    def test_a_404_builds_it(self):
        done, calls = self.run_ci(*self.ARGS, STUB_ERROR=NOT_FOUND)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(len(self.builds(calls)), 1, calls)

    def test_any_other_error_fails_without_building(self):
        for error in [*REFUSED, "request failed [http 502]"]:
            with self.subTest(error=error):
                done, calls = self.run_ci(*self.ARGS, STUB_ERROR=error)
                self.assertEqual(done.returncode, 1, done.stdout)
                self.assertIn("cannot tell whether", done.stderr)
                self.assertEqual(self.builds(calls), [])


if __name__ == "__main__":
    unittest.main()
