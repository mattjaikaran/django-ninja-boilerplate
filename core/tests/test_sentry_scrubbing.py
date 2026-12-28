"""An error report must not carry secrets or personal data off the server."""

import json

import pytest
from django.urls import path

from core.observability.sentry import init_sentry

sentry_sdk = pytest.importorskip("sentry_sdk", reason="needs the sentry extra")

# Built at run time: reports quote source lines, which must not match.
LEAK = f"leak-{40 + 2}"


def failing_view(request):
    local_secret = LEAK
    sentry_sdk.set_user({"id": "42", "email": LEAK})
    sentry_sdk.set_extra("payload", {"items": [{"Refresh_Token": LEAK}]})
    sentry_sdk.set_extra("order", "kept-order")
    sentry_sdk.add_breadcrumb(message="login", data={"password": LEAK})
    raise RuntimeError("kept-message")


urlpatterns = [path("fail/", failing_view)]


@pytest.fixture
def reports(monkeypatch):
    """Start the real SDK as production does; collect what it would send."""
    from sentry_sdk.transport import HttpTransport

    sent = []
    monkeypatch.setattr(
        HttpTransport,
        "capture_envelope",
        lambda _self, envelope: sent.extend(
            item.payload.json for item in envelope.items if item.type == "event"
        ),
    )
    init_sentry(
        dsn="https://public@sentry.invalid/1",
        environment="production",
        release="test",
        traces_sample_rate=0.0,
    )
    yield sent
    sentry_sdk.init()


def test_error_report_filters_secrets_and_personal_data(reports, client, settings):
    settings.ROOT_URLCONF = __name__
    client.raise_request_exception = False
    client.cookies["access_token"] = LEAK
    response = client.post(
        f"/fail/?token={LEAK}&page=kept-page",
        data={"note": LEAK},
        content_type="application/json",
        headers={"X-Api-Key": LEAK, "X-Forwarded-For": LEAK},
    )

    assert response.status_code == 500
    report = json.dumps(reports)
    assert "kept-message" in report
    assert "kept-order" in report
    assert LEAK not in report
