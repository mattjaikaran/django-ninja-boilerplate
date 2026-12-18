"""JSON renderer and parser for the API.

The API uses Django Ninja's default renderer and parser (no orjson). These
tests pin the encoding of the types the API returns and the status codes for
malformed request bodies.
"""

import datetime as dt
import decimal
import json
import uuid

import pytest
from django.test import RequestFactory
from ninja.parser import Parser
from ninja.renderers import JSONRenderer

from api.urls import api
from billing.schemas.billing_schema import PlanSchema


def _render(data) -> dict:
    request = RequestFactory().get("/")
    body = api.renderer.render(request, data, response_status=200)
    return json.loads(body)


@pytest.mark.smoke
def test_api_uses_ninja_default_json_codec():
    assert type(api.renderer) is JSONRenderer
    assert type(api.parser) is Parser


@pytest.mark.smoke
def test_aware_datetime_renders_utc_with_z_and_millisecond_precision():
    value = dt.datetime(2026, 1, 2, 3, 4, 5, 123456, tzinfo=dt.UTC)
    assert _render({"at": value}) == {"at": "2026-01-02T03:04:05.123Z"}


@pytest.mark.smoke
def test_naive_datetime_renders_without_timezone_suffix():
    value = dt.datetime(2026, 1, 2, 3, 4, 5)  # noqa: DTZ001 - naive on purpose
    assert _render({"at": value}) == {"at": "2026-01-02T03:04:05"}


@pytest.mark.smoke
def test_date_renders_iso_date():
    assert _render({"day": dt.date(2026, 1, 2)}) == {"day": "2026-01-02"}


@pytest.mark.smoke
def test_decimal_renders_as_string_keeping_scale():
    assert _render({"amount": decimal.Decimal("12.50")}) == {"amount": "12.50"}


@pytest.mark.smoke
def test_uuid_renders_canonical_string():
    value = uuid.UUID("12345678-1234-5678-1234-567812345678")
    assert _render({"id": value}) == {"id": "12345678-1234-5678-1234-567812345678"}


@pytest.mark.smoke
def test_unicode_round_trips_through_the_renderer():
    text = "h\u00e9llo \u2713 \U0001f600"
    body = api.renderer.render(
        RequestFactory().get("/"), {"text": text}, response_status=200
    )
    assert json.loads(body) == {"text": text}


@pytest.mark.smoke
@pytest.mark.django_db
def test_malformed_json_body_returns_400(smoke_client):
    response = smoke_client.post(
        "/api/token/pair", data="{bad", content_type="application/json"
    )
    assert response.status_code == 400
    assert response.json() == {"detail": "Cannot parse request body"}


@pytest.mark.smoke
@pytest.mark.django_db
def test_non_object_json_body_returns_422(smoke_client):
    response = smoke_client.post(
        "/api/token/pair", data="[1,2]", content_type="application/json"
    )
    assert response.status_code == 422


@pytest.mark.smoke
def test_plan_amount_stays_a_json_number():
    """GET /billing/plans kept amount as a number; the schema must not change it."""
    plan = PlanSchema(
        id="00000000-0000-0000-0000-000000000001",
        name="Pro",
        description="d",
        stripe_price_id="price_1",
        stripe_product_id="prod_1",
        amount=decimal.Decimal("12.50"),
        currency="usd",
        interval="month",
        features=[],
        is_active=True,
        is_free=False,
        created_at="2026-01-01T00:00:00Z",
        updated_at="2026-01-01T00:00:00Z",
    )
    body = _render(plan.model_dump(by_alias=True))
    assert body["amount"] == 12.5
    assert isinstance(body["amount"], float)
