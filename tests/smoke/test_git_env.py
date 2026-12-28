"""Tests run from a git hook must not write to the repository being pushed."""

import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def test_hook_git_dir_does_not_reach_throwaway_repositories(tmp_path: Path) -> None:
    subprocess.run(["git", "init", "-q", str(tmp_path)], check=True)
    config = tmp_path / ".git" / "config"
    before = config.read_text(encoding="utf-8")

    result = subprocess.run(
        [
            sys.executable,
            "-m",
            "pytest",
            "-q",
            "--no-cov",
            "tests/smoke/test_check_dependencies.py",
        ],
        cwd=ROOT,
        env={**os.environ, "GIT_DIR": str(tmp_path / ".git")},
        capture_output=True,
        text=True,
        check=False,
    )

    assert config.read_text(encoding="utf-8") == before
    assert result.returncode == 0, result.stdout
