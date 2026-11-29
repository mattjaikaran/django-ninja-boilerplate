"""Opt-in read routing to a read replica.

Every read and write goes to ``default``. A read reaches the ``replica`` alias
only when the caller enters :func:`read_replica` and ``DATABASE_REPLICA_URL``
is set. Unset, ``replica`` is a copy of ``default``, so routing alone never
opens a second pool to the primary.
"""

from __future__ import annotations

from collections.abc import Iterator
from contextlib import contextmanager
from contextvars import ContextVar
from copy import deepcopy
from typing import TYPE_CHECKING, Any
from urllib.parse import unquote, urlsplit

from django.conf import settings

if TYPE_CHECKING:
    from django.db.models import Model

#: Read aliases the router may hand out, and the only ones it allows relations
#: between.
READ_ALIASES = frozenset({"default", "replica"})

read_replica_context: ContextVar[bool] = ContextVar("read_replica", default=False)


@contextmanager
def read_replica() -> Iterator[None]:
    """Route reads to ``replica`` for the duration of the block."""
    token = read_replica_context.set(True)
    try:
        yield
    finally:
        read_replica_context.reset(token)


class ReplicaRouter:
    """Send reads to ``replica`` only inside :func:`read_replica`."""

    def db_for_read(self, model: type[Model], **hints: Any) -> str:
        if read_replica_context.get() and settings.DATABASE_REPLICA_URL:
            return "replica"
        return "default"

    def db_for_write(self, model: type[Model], **hints: Any) -> str:
        return "default"

    def allow_relation(self, obj1: Model, obj2: Model, **hints: Any) -> bool | None:
        databases = (obj1._state.db, obj2._state.db)
        if all(database in READ_ALIASES for database in databases):
            return True
        return None

    def allow_migrate(self, db: str, app_label: str, **hints: Any) -> bool:
        return db == "default"


def replica_database(default: dict[str, Any], url: str | None) -> dict[str, Any]:
    """Build the ``replica`` alias from the primary one.

    ``TEST["MIRROR"]`` keeps Django from creating a second test database. A
    non-empty *url* points the alias at the replica; without one it is a copy
    of *default*.
    """
    config = deepcopy(default)
    config["TEST"] = {"MIRROR": "default"}
    if url:
        parts = urlsplit(url)
        config.update(
            NAME=unquote(parts.path.lstrip("/")),
            USER=unquote(parts.username or ""),
            PASSWORD=unquote(parts.password or ""),
            HOST=parts.hostname or "",
            PORT=str(parts.port or ""),
        )
    return config
