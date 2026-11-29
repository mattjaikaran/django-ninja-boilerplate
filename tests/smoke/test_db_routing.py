"""Smoke tests for the opt-in read replica.

The settings and the router are exercised in a subprocess: Django caches
settings per process, and one probe must run with ``DATABASE_REPLICA_URL``
unset while the other sets it. The replica host is never resolved, which
proves the alias costs nothing until code reads through it.
"""

import json
import os
import subprocess
import sys
from pathlib import Path

import pytest

PROJECT_ROOT = Path(__file__).resolve().parents[2]

PROBE = """
import json
from types import SimpleNamespace

import django

django.setup()

from django.conf import settings

from core.db_routing import ReplicaRouter, read_replica

router = ReplicaRouter()


def row(db):
    return SimpleNamespace(_state=SimpleNamespace(db=db))


outside = router.db_for_read(None)
with read_replica():
    inside = router.db_for_read(None)

print("PROBE:" + json.dumps({
    "replica": {
        key: str(settings.DATABASES["replica"].get(key, ""))
        for key in ("NAME", "HOST", "PORT")
    },
    "default": {
        key: str(settings.DATABASES["default"].get(key, ""))
        for key in ("NAME", "HOST", "PORT")
    },
    "mirror": settings.DATABASES["replica"].get("TEST", {}).get("MIRROR"),
    "routers": list(settings.DATABASE_ROUTERS),
    "outside": outside,
    "inside": inside,
    "write": router.db_for_write(None),
    "migrate_replica": router.allow_migrate("replica", "core"),
    "migrate_default": router.allow_migrate("default", "core"),
    "relation": router.allow_relation(row("default"), row("replica")),
    "relation_other": router.allow_relation(row("default"), row("analytics")),
}))
"""


def probe(replica_url: str | None = None) -> dict:
    """Load the test settings in a subprocess and return what they produced."""
    env = {
        **os.environ,
        "DJANGO_SETTINGS_MODULE": "api.settings.test",
        "DJANGO_READ_DOT_ENV": "0",
    }
    env.pop("DATABASE_REPLICA_URL", None)
    if replica_url is not None:
        env["DATABASE_REPLICA_URL"] = replica_url

    result = subprocess.run(
        [sys.executable, "-c", PROBE],
        capture_output=True,
        text=True,
        timeout=60,
        cwd=PROJECT_ROOT,
        env=env,
        check=False,
    )
    assert result.returncode == 0, result.stderr
    line = next(
        line
        for line in reversed(result.stdout.splitlines())
        if line.startswith("PROBE:")
    )
    return json.loads(line.removeprefix("PROBE:"))


@pytest.mark.smoke
def test_unset_replica_url_keeps_every_read_on_the_primary() -> None:
    """Default behavior is unchanged: no second pool, no replica read."""
    data = probe()

    assert data["replica"] == data["default"]
    assert data["mirror"] == "default"
    assert data["routers"] == ["core.db_routing.ReplicaRouter"]
    assert data["outside"] == "default"
    assert data["inside"] == "default"
    assert data["write"] == "default"
    assert data["migrate_replica"] is False
    assert data["migrate_default"] is True
    assert data["relation"] is True
    assert data["relation_other"] is None


@pytest.mark.smoke
def test_replica_url_routes_reads_only_inside_the_context() -> None:
    data = probe("postgresql://replica:secret@replica-host:6432/boilerplate_db")

    assert data["replica"] == {
        "NAME": "boilerplate_db",
        "HOST": "replica-host",
        "PORT": "6432",
    }
    assert data["outside"] == "default"
    assert data["inside"] == "replica"
    assert data["write"] == "default"
    assert data["migrate_replica"] is False
