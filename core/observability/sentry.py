"""Sentry or GlitchTip error reporting with PII scrubbed before send.

Started by ``CoreConfig.ready()`` when ``SENTRY_DSN`` is set. Needs the
`sentry` extra; without it, development logs an error and continues, and
every other ``ENVIRONMENT`` refuses to start. GlitchTip accepts the same SDK
and DSN format.

What leaves the process:
- ``DATA_COLLECTION``: no user email, username, IP, cookies, request bodies,
  SQL parameters or task arguments from the integrations, and no stack-frame
  locals, which can hold tokens, passwords or user data. Headers and query
  parameters whose name contains a ``SCRUBBED_KEYS`` term are filtered.
- ``_scrub_event`` and ``_scrub_span`` filter the keys in ``SCRUBBED_KEYS``
  (exact match, case-insensitive) at any depth, also in data the project adds
  itself, such as ``extra``.
"""

from __future__ import annotations

import logging
from typing import Any

from django.core.exceptions import ImproperlyConfigured

logger = logging.getLogger(__name__)

FILTERED = "[Filtered]"

# Names of secrets and personal data. sentry-sdk 3 filters only what its
# integrations collect, so the generic names are listed here too.
SCRUBBED_KEYS = [
    "password",
    "passwd",
    "secret",
    "api_key",
    "apikey",
    "auth",
    "authorization",
    "proxy-authorization",
    "credentials",
    "private_key",
    "privatekey",
    "token",
    "session",
    "sessionid",
    "cookie",
    "set_cookie",
    "set-cookie",
    "csrf",
    "csrf_token",
    "x_forwarded_for",
    "x-forwarded-for",
    "x_real_ip",
    "x-real-ip",
    "ip_address",
    "remote_addr",
    "access",
    "access_token",
    "refresh",
    "refresh_token",
    "csrftoken",
    "x-csrftoken",
    "x_csrftoken",
    "x-api-key",
    "x_api_key",
    "http_x_api_key",
    "http_authorization",
    "api_token",
    "client_secret",
    "secret_key",
    "signing_key",
    "otp",
    "code",
    "email",
]

_SCRUBBED = frozenset(SCRUBBED_KEYS)
_BY_NAME = {"mode": "denylist", "terms": SCRUBBED_KEYS}
# Every category the SDK would collect by default, turned off or filtered.
DATA_COLLECTION: Any = {
    "user_info": False,
    "cookies": {"mode": "off"},
    "http_headers": {"request": _BY_NAME},
    "http_bodies": [],
    "url_query_params": _BY_NAME,
    "graphql": {"document": False, "variables": False},
    "gen_ai": {"inputs": False, "outputs": False},
    "mcp": {"inputs": False, "outputs": False},
    "database_query_data": False,
    "queues": False,
    "stack_frame_variables": False,
}
# The event parts that hold free-form data. The exception and SDK parts have
# fixed keys, and stack-frame locals are never collected.
_SCRUBBED_PARTS = ("request", "extra", "user", "contexts", "breadcrumbs", "tags")


def _scrub(value: Any) -> Any:
    if isinstance(value, dict):
        return {
            key: FILTERED if str(key).lower() in _SCRUBBED else _scrub(item)
            for key, item in value.items()
        }
    if isinstance(value, (list, tuple)):
        return [_scrub(item) for item in value]
    return value


def _scrub_event(event: Any, _hint: Any) -> Any:
    for part in _SCRUBBED_PARTS:
        if part in event:
            event[part] = _scrub(event[part])
    return event


def _scrub_span(span: Any, _hint: Any) -> Any:
    if "attributes" in span:
        span["attributes"] = _scrub(span["attributes"])
    return span


def init_sentry(
    *, dsn: str, environment: str, release: str, traces_sample_rate: float
) -> bool:
    """Start the Sentry SDK with the Django integration and PII scrubbing.

    When sentry-sdk is not installed, development (``environment ==
    "development"``) logs an error and returns False. Every other environment
    raises ``ImproperlyConfigured``, so a deploy with a DSN never runs without
    error reporting.
    """
    try:
        import sentry_sdk
        from sentry_sdk.integrations.django import DjangoIntegration
    except ImportError as exc:
        message = (
            "SENTRY_DSN is set but sentry-sdk is not installed. Install the "
            "`sentry` extra (`uv sync --extra sentry`, or build the image with "
            'UV_EXTRAS="sentry"), or unset SENTRY_DSN.'
        )
        if environment != "development":
            raise ImproperlyConfigured(message) from exc
        logger.error("%s Errors are NOT reported.", message)
        return False

    sentry_sdk.init(
        dsn=dsn,
        environment=environment,
        release=release,
        traces_sample_rate=traces_sample_rate,
        integrations=[DjangoIntegration()],
        data_collection=DATA_COLLECTION,
        before_send=_scrub_event,
        before_send_span=_scrub_span,
    )
    return True
