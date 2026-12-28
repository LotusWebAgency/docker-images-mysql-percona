"""ci/stage-key.sh and ci/stage_dockerfile.py: what moves a compile stage's key and what must not."""
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "ci"))

import stage_dockerfile  # noqa: E402

DOCKERFILE = (ROOT / "Dockerfile").read_text()
KINDS = ("sources", "profile", "server", "xtrabackup")


class TestStageKey(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.repo = Path(cls.tmp.name)
        for name in ("ci", "build", "config", "patches"):
            shutil.copytree(ROOT / name, cls.repo / name, ignore=shutil.ignore_patterns("__pycache__"))
        subprocess.run(["git", "init", "-q", str(cls.repo)], check=True)
        cls.base = cls.keys(DOCKERFILE)

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    @classmethod
    def keys(cls, dockerfile):
        (cls.repo / "Dockerfile").write_text(dockerfile)
        return {
            kind: subprocess.run(["sh", str(cls.repo / "ci/stage-key.sh"), kind, "8.4", "amd64", "baseline", "gcc=1"],
                                 check=True, capture_output=True, text=True).stdout.strip()
            for kind in KINDS
        }

    def changed(self, old, new):
        self.assertIn(old, DOCKERFILE)
        keys = self.keys(DOCKERFILE.replace(old, new, 1))
        return {kind for kind in KINDS if keys[kind] != self.base[kind]}

    def test_runtime_stage_and_comment_edits_recompile_nothing(self):
        for old, new in (
            ('LABEL org.opencontainers.image.title="mysql-percona"', 'LABEL org.opencontainers.image.title="other"'),
            ('CMD ["mysqld"]', 'CMD ["mysqld", "--verbose"]'),
            ("ENV LANG=C.UTF-8", "ENV LANG=C"),
            ("# --- toolchain ---", "# --- the toolchain ---"),
        ):
            with self.subTest(new=new):
                self.assertEqual(self.changed(old, new), set())

    def test_what_every_stage_reads(self):
        for old, new in (
            ("wolfi-base:latest@sha256:", "wolfi-base:latest@sha256:0"),
            ("ARG NINJA_ARGS=\n", "ARG NINJA_ARGS=-v\n"),
            ("# syntax=docker/dockerfile:1.29@", "# syntax=docker/dockerfile:1.30@"),
            ("curl -fsSL --retry 5 --retry-all-errors -o /dl/ps.tar.gz", "curl -fsSL -o /dl/ps.tar.gz"),
        ):
            with self.subTest(new=new):
                self.assertEqual(self.changed(old, new), set(KINDS))

    def test_a_stage_moves_the_kinds_that_depend_on_it(self):
        compiled = {"profile", "server", "xtrabackup"}
        for old, new, moved in (
            ("apk add --no-cache $pkgs;", "apk add --no-cache $pkgs tar;", compiled),
            ("--disable-ftp", "--disable-ftp --disable-ntlm", compiled),
            # reached only through a `FROM pgo-${PGO}`
            ("MTR_PARALLEL=", "MTR_TIMEOUT=1 MTR_PARALLEL=", {"profile", "server"}),
            ("COPY --from=pgo-data /pgo /pgo", "COPY --from=pgo-data /pgo/ /pgo/", {"server"}),
            ("-DWITH_FIDO=none", "-DWITH_FIDO=none -DWITH_DEBUG=OFF", {"xtrabackup"}),
        ):
            with self.subTest(new=new):
                self.assertEqual(self.changed(old, new), moved)

    def test_stage_sh_is_part_of_every_key(self):
        script = self.repo / "ci/stage.sh"
        original = script.read_text()
        try:
            script.write_text(original + "# edit\n")
            keys = self.keys(DOCKERFILE)
        finally:
            script.write_text(original)
        self.assertEqual({kind for kind in KINDS if keys[kind] != self.base[kind]}, set(KINDS))

    def test_an_unexpected_dockerfile_is_hashed_whole(self):
        base = "# syntax=x\nARG B=img\nFROM ${B} AS a\nRUN true\nFROM a AS b\nRUN true\nFROM scratch AS other\nRUN echo other\n"
        self.assertNotIn("other", stage_dockerfile.relevant(base, "b"))
        for extra in (
            "RUN <<EOF\n", "ONBUILD RUN true\n", "FETCH x\n", "COPY --from=7 / /\n", "COPY --from=${NOPE} / /\n",
            "COPY --from=x-${NOPE} / /\n", "COPY --from=${B:-y} / /\n", "FROM scratch AS a\n", "RUN true \\\n",
        ):
            with self.subTest(extra=extra):
                text = base.replace("FROM a AS b\n", "FROM a AS b\n" + extra) if extra != "RUN true \\\n" else base + extra
                with self.assertRaises(stage_dockerfile.Unexpected):
                    stage_dockerfile.relevant(text, "b")
        with self.assertRaises(stage_dockerfile.Unexpected):
            stage_dockerfile.relevant(base, "nope")
        done = subprocess.run([sys.executable, str(ROOT / "ci/stage_dockerfile.py"), "/dev/stdin", "nope"],
                              input=base, capture_output=True, text=True, check=True)
        self.assertEqual(done.stdout, base)
        self.assertIn("hashing the whole", done.stderr)

    def test_references_by_index_mount_and_partial_name(self):
        text = ("ARG KIND=on\nFROM scratch AS zero\nRUN echo zero\nFROM scratch AS pgo-on\nRUN echo on\n"
                "FROM scratch AS pgo-off\nRUN echo off\nFROM img AS t\nCOPY --from=0 / /\n"
                "RUN --mount=type=bind,from=pgo-${KIND},target=/x true\n")
        out = stage_dockerfile.relevant(text, "t")
        for want in ("echo zero", "echo on", "echo off"):
            self.assertIn(want, out)


if __name__ == "__main__":
    unittest.main()
