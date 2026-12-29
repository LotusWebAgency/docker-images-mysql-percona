"""ci/promote-image.sh over a fake regctl and cosign: the order of writes and the rollback guard."""
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC, DST = "ghcr.io/x/release", "docker.io/x/y"
NEW, OLD, CHILD = ("sha256:" + c * 64 for c in "abc")
TAGS = ("8.4.1-1", "8.4", "latest")

# The registries are one JSON file: {"<repo>": {"<digest>": manifest}, "tags": {"<ref>": digest}}.
REGCTL = r"""#!/usr/bin/env python3
import json, os, sys
path, args = os.environ["STUB_STATE"], sys.argv[1:]
state = json.load(open(path))
open(os.environ["STUB_CALLS"], "a").write("regctl " + " ".join(args) + "\n")
def fail(status):
    sys.exit(f"request failed [http {status}]")
def resolve(ref):
    repo, at, digest = ref.partition("@")
    if not at:
        digest = state["tags"].get(ref) or fail(404)
        repo = ref.rsplit(":", 1)[0]
    if digest not in state[repo]:
        fail(404)
    return repo, digest
if os.environ.get("STUB_REFUSE") and os.environ["STUB_REFUSE"] in " ".join(args):
    fail(403)
if args[:2] == ["manifest", "head"]:
    # A tag answers with its digest even when the test makes its manifest unreadable.
    print(state["tags"].get(args[2]) or resolve(args[2])[1])
elif args[:2] == ["manifest", "get"]:
    repo, digest = resolve(args[2])
    print(json.dumps(state[repo][digest]))
elif args[:2] == ["image", "copy"]:
    repo, digest = resolve(args[2])
    to, at, _ = args[3].partition("@")
    if not at:
        to = args[3].rsplit(":", 1)[0]
        state["tags"][args[3]] = digest
    state[to][digest] = state[repo][digest]
    state[to][os.environ["STUB_CHILD"]] = {}
    json.dump(state, open(path, "w"))
else:
    sys.exit(f"unexpected: {args}")
"""
COSIGN = """#!/usr/bin/env bash
echo "cosign $*" >>"$STUB_CALLS"
[ "$1" != verify ] || [ -z "${STUB_BAD_SIGNATURE:-}" ] || { echo "no matching signatures" >&2; exit 1; }
"""


def manifest(run=None, attempt="1", children=True):
    out = {"manifests": [{"digest": CHILD}] if children else []}
    if run is not None:
        out["annotations"] = {"com.lotuswebagency.ci.run-id": str(run), "com.lotuswebagency.ci.run-attempt": attempt,
                              "org.opencontainers.image.revision": "f" * 40}
    return out


class TestPromote(unittest.TestCase):
    def promote(self, held=None, held_digest=OLD, own=None, held_in=(SRC, DST), **stub):
        """`held`: the manifest every tag holds on dst before the run; None for new tags."""
        with tempfile.TemporaryDirectory() as tmp:
            for name, body in (("regctl", REGCTL), ("cosign", COSIGN)):
                Path(tmp, name).write_text(body)
                Path(tmp, name).chmod(0o755)
            state = {SRC: {NEW: own or manifest(200), CHILD: {}}, DST: {}, "tags": {}}
            if held is not None:
                for repo in held_in:
                    state[repo][held_digest] = held
                state["tags"] = {f"{DST}:{t}": held_digest for t in TAGS}
            Path(tmp, "state").write_text(json.dumps(state))
            Path(tmp, "calls").touch()
            env = dict(os.environ, REGCTL=f"{tmp}/regctl", COSIGN=f"{tmp}/cosign", STUB_STATE=f"{tmp}/state",
                       STUB_CALLS=f"{tmp}/calls", STUB_CHILD=CHILD, COSIGN_VERIFY_FLAGS="--key k",
                       AWAIT_DELAYS="0", VERIFY_DELAYS="0 0", RETRY_DELAYS="0", **stub)
            done = subprocess.run([str(ROOT / "ci/promote-image.sh"), SRC, NEW, DST, *TAGS],
                                  env=env, capture_output=True, text=True, timeout=60)
            after = json.loads(Path(tmp, "state").read_text())
            return done, after["tags"], Path(tmp, "calls").read_text().splitlines()

    def assert_published(self, done, tags):
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(tags, {f"{DST}:{t}": NEW for t in TAGS})

    def assert_refused(self, done, tags, calls, why):
        self.assertEqual(done.returncode, 1, done.stdout)
        self.assertIn(why, done.stderr)
        self.assertEqual(set(tags.values()), {OLD})
        self.assertFalse([c for c in calls if "image copy" in c or c.startswith("cosign")], calls)

    def test_copy_by_digest_sign_verify_then_tags(self):
        done, tags, calls = self.promote()
        self.assert_published(done, tags)
        writes = [c for c in calls if c.startswith("cosign") or "image copy" in c]
        self.assertEqual(writes[:3], [
            f"regctl image copy {SRC}@{NEW} {DST}@{NEW}",
            f"cosign sign --yes --recursive {DST}@{NEW}",
            f"cosign verify {DST}@{NEW} --key k",
        ])
        self.assertEqual(writes[3:], [f"regctl image copy {SRC}@{NEW} {DST}:{t}" for t in TAGS])

    def test_tags_published_before_the_annotations_are_replaced(self):
        for held_in in ((SRC, DST), (DST,)):
            with self.subTest(held_in=held_in):
                done, tags, _ = self.promote(held=manifest(), held_in=held_in)
                self.assert_published(done, tags)

    def test_an_older_run_is_replaced(self):
        for held in (manifest(199), manifest(200, "0")):
            with self.subTest(held=held["annotations"]):
                done, tags, _ = self.promote(held=held)
                self.assert_published(done, tags)

    def test_a_newer_or_equal_run_keeps_its_tags(self):
        for held, held_in in ((manifest(201), (SRC, DST)), (manifest(200, "2"), (SRC, DST)),
                              (manifest(200), (SRC, DST)), (manifest(201), (DST,))):
            with self.subTest(held=held["annotations"], held_in=held_in):
                self.assert_refused(*self.promote(held=held, held_in=held_in), "refusing to roll it back")

    def test_a_rerun_of_the_same_list_changes_no_tag(self):
        done, tags, calls = self.promote(held=manifest(200), held_digest=NEW)
        self.assert_published(done, tags)
        self.assertFalse([c for c in calls if "image copy" in c and f"{DST}:" in c], calls)

    def test_what_cannot_be_ordered_is_refused(self):
        self.assert_refused(*self.promote(held=manifest("x")), "malformed")
        self.assert_refused(*self.promote(held=manifest(), held_in=()), "cannot read")
        for denied in (f"head {DST}:latest", f"get {SRC}@{OLD}"):
            with self.subTest(denied=denied):
                done, tags, _ = self.promote(held=manifest(1), STUB_REFUSE=denied)
                self.assertEqual(done.returncode, 1, done.stdout)
                self.assertEqual(set(tags.values()), {OLD})

    def test_a_signature_that_does_not_verify_moves_no_tag(self):
        done, tags, calls = self.promote(held=manifest(1), STUB_BAD_SIGNATURE="1")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(set(tags.values()), {OLD})
        self.assertEqual(len([c for c in calls if c.startswith("cosign verify")]), 2)

    def test_the_list_must_be_this_runs(self):
        done, tags, _ = self.promote(PROMOTE_RUN_ID="300", PROMOTE_RUN_ATTEMPT="1", PROMOTE_REVISION="f" * 40)
        self.assertEqual((done.returncode, tags), (1, {}))
        done, tags, _ = self.promote(own=manifest())
        self.assertEqual((done.returncode, tags), (1, {}))


if __name__ == "__main__":
    unittest.main()
