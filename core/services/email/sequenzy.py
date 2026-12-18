"""Zero-dependency HTTP client for the Sequenzy transactional email API."""

import html
import json
import urllib.error
import urllib.request
from typing import Any

DEFAULT_SEQUENZY_API_URL = "https://api.sequenzy.com/api/v1/transactional/send"


def send_via_sequenzy(
    *,
    api_key: str,
    from_email: str,
    to: list[str],
    subject: str,
    html_body: str | None = None,
    text_body: str | None = None,
    cc: list[str] | None = None,
    bcc: list[str] | None = None,
    reply_to: str | None = None,
    api_url: str | None = None,
    timeout: float = 10.0,
) -> dict[str, Any]:
    """POST a transactional email payload to the Sequenzy HTTP API."""
    endpoint = (api_url or "").strip() or DEFAULT_SEQUENZY_API_URL
    body = html_body if html_body else f"<pre>{html.escape(text_body or '')}</pre>"
    payload: dict[str, Any] = {
        "to": to,
        "from": from_email,
        "subject": subject,
        "body": body,
    }
    if cc:
        payload["cc"] = cc
    if bcc:
        payload["bcc"] = bcc
    if reply_to:
        payload["replyTo"] = reply_to

    req = urllib.request.Request(
        endpoint,
        data=json.dumps(payload).encode("utf-8"),
        headers={
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
        },
        method="POST",
    )

    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            status = resp.status if getattr(resp, "status", None) is not None else resp.getcode()
            raw = resp.read().decode("utf-8", errors="replace")
    except urllib.error.HTTPError as exc:
        err_raw = exc.read().decode("utf-8", errors="replace")
        err_msg = err_raw
        try:
            parsed = json.loads(err_raw)
            if isinstance(parsed, dict) and parsed.get("error"):
                err_msg = str(parsed["error"])
        except ValueError:
            pass
        raise RuntimeError(f"Sequenzy API error ({exc.code}): {err_msg}") from None

    parsed_body: dict[str, Any] = {}
    if raw:
        try:
            decoded = json.loads(raw)
            if isinstance(decoded, dict):
                parsed_body = decoded
        except ValueError:
            pass

    if not (200 <= int(status) < 300) or parsed_body.get("success") is False:
        err = parsed_body.get("error") or "Request failed"
        raise RuntimeError(f"Sequenzy API error ({status}): {err}")

    return parsed_body
