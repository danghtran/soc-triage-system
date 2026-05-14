import base64
import hashlib
import hmac
import html
import json
import logging
import os
import re
import time
import uuid
from typing import Any
from urllib.error import HTTPError
from urllib.parse import parse_qs, quote
from urllib.request import Request, urlopen

import azure.functions as func
from azure.identity import DefaultAzureCredential

ARM_SCOPE = "https://management.azure.com/.default"
SENTINEL_INCIDENTS_API = "2023-11-01"
COOKIE_NAME = "SentinelDemoSession"
COOKIE_MAX_AGE_SEC = 3600

_ARM_WORKSPACE = re.compile(
    r"/subscriptions/(?P<sub>[^/]+)/resourceGroups/(?P<rg>[^/]+)/"
    r"providers/Microsoft\.OperationalInsights/workspaces/(?P<ws>[^/]+)$",
    re.I,
)


def main(req: func.HttpRequest) -> func.HttpResponse:
    if os.getenv("INCIDENT_DEMO_ENABLED", "").lower() not in ("1", "true", "yes"):
        return _text_response(
            "Incident demo is disabled (set INCIDENT_DEMO_ENABLED=true in Function App settings).",
            404,
        )

    username = os.getenv("INCIDENT_DEMO_USERNAME", "demo")
    password = os.getenv("INCIDENT_DEMO_PASSWORD", "")
    secret = os.getenv("INCIDENT_DEMO_SESSION_SECRET", "")
    if not password or not secret:
        return _text_response("Incident demo is misconfigured (missing credentials).", 503)

    if req.method == "GET":
        return _handle_get(req, username, secret)

    if req.method == "POST":
        return _handle_post(req, username, password, secret)

    return _text_response("Method not allowed", 405)


def _handle_get(req: func.HttpRequest, username: str, secret: str) -> func.HttpResponse:
    cookie = req.headers.get("Cookie", "")
    payload = _read_session_cookie(cookie, secret)
    if payload and payload.get("u") == username and int(payload.get("exp", 0)) > time.time():
        return _html_response(_panel_html(), 200)
    return _html_response(_login_html(None), 200)


def _handle_post(
    req: func.HttpRequest,
    username: str,
    password: str,
    secret: str,
) -> func.HttpResponse:
    ctype = (req.headers.get("Content-Type") or "").lower()
    if "application/x-www-form-urlencoded" not in ctype:
        return _text_response("Expected application/x-www-form-urlencoded.", 415)

    raw = req.get_body()
    if not raw:
        return _html_response(_login_html("Missing form body."), 400)
    data = parse_qs(raw.decode("utf-8"), keep_blank_values=True)
    action = (data.get("action") or [""])[0]

    if action == "login":
        u = (data.get("username") or [""])[0]
        p = (data.get("password") or [""])[0]
        if hmac.compare_digest(u, username) and hmac.compare_digest(p, password):
            token = _sign_session({"u": username, "exp": int(time.time()) + COOKIE_MAX_AGE_SEC}, secret)
            resp = _html_response(_panel_html(), 200)
            resp.headers["Set-Cookie"] = _cookie_header(token)
            return resp
        return _html_response(_login_html("Invalid username or password."), 401)

    if action == "trigger":
        cookie = req.headers.get("Cookie", "")
        payload = _read_session_cookie(cookie, secret)
        if not payload or payload.get("u") != username or int(payload.get("exp", 0)) <= time.time():
            return _html_response(_login_html("Session expired. Sign in again."), 401)
        try:
            result = _create_sentinel_incident()
        except (RuntimeError, OSError, ValueError) as exc:
            logging.exception("Sentinel incident create failed")
            return _html_response(_panel_html(error=str(exc)), 502)
        return _html_response(_panel_html(success=result), 200)

    return _html_response(_login_html("Unknown action."), 400)


def _create_sentinel_incident() -> dict[str, Any]:
    rid = os.environ["SENTINEL_WORKSPACE_RESOURCE_ID"].strip()
    m = _ARM_WORKSPACE.match(rid)
    if not m:
        raise ValueError("SENTINEL_WORKSPACE_RESOURCE_ID must be a Log Analytics workspace resource ID.")

    sub, rg, ws = m.group("sub"), m.group("rg"), m.group("ws")
    incident_id = str(uuid.uuid4())
    title = os.getenv(
        "INCIDENT_DEMO_TITLE",
        "Demo: manual incident (soc-triage-system)",
    )
    body = {
        "properties": {
            "title": title,
            "description": (
                "Created from the Function App incident-demo page for workspace validation "
                "and playbook testing."
            ),
            "severity": "Informational",
            "status": "New",
        }
    }

    token = DefaultAzureCredential().get_token(ARM_SCOPE).token
    path = (
        f"/subscriptions/{quote(sub, safe='')}/resourceGroups/{quote(rg, safe='')}"
        f"/providers/Microsoft.OperationalInsights/workspaces/{quote(ws, safe='')}"
        f"/providers/Microsoft.SecurityInsights/incidents/{incident_id}"
        f"?api-version={SENTINEL_INCIDENTS_API}"
    )
    url = f"https://management.azure.com{path}"
    request = Request(
        url,
        data=json.dumps(body).encode("utf-8"),
        headers={
            "Authorization": f"Bearer {token}",
            "Content-Type": "application/json",
        },
        method="PUT",
    )

    try:
        with urlopen(request, timeout=60) as response:
            raw = response.read().decode("utf-8")
            parsed = json.loads(raw) if raw else {}
            props = parsed.get("properties") or {}
            return {
                "incident_id": incident_id,
                "incident_number": props.get("incidentNumber"),
                "incident_url": props.get("incidentUrl"),
                "status_code": response.status,
            }
    except HTTPError as exc:
        detail = exc.read().decode("utf-8", errors="replace") if exc.fp else str(exc)
        raise RuntimeError(f"Azure returned HTTP {exc.code}: {detail}") from exc


def _sign_session(payload: dict[str, Any], secret: str) -> str:
    body = json.dumps(payload, separators=(",", ":"), sort_keys=True).encode("utf-8")
    b64 = base64.urlsafe_b64encode(body).decode("ascii").rstrip("=")
    sig = hmac.new(secret.encode("utf-8"), b64.encode("ascii"), hashlib.sha256).hexdigest()
    return f"{b64}.{sig}"


def _read_session_cookie(cookie_header: str, secret: str) -> dict[str, Any] | None:
    for part in cookie_header.split(";"):
        part = part.strip()
        if part.startswith(f"{COOKIE_NAME}="):
            token = part.split("=", 1)[1].strip()
            return _verify_session(token, secret)
    return None


def _verify_session(token: str, secret: str) -> dict[str, Any] | None:
    if "." not in token:
        return None
    b64, sig = token.rsplit(".", 1)
    expect = hmac.new(secret.encode("utf-8"), b64.encode("ascii"), hashlib.sha256).hexdigest()
    if not hmac.compare_digest(expect, sig):
        return None
    pad = "=" * (-len(b64) % 4)
    try:
        raw = base64.urlsafe_b64decode(b64 + pad)
        return json.loads(raw.decode("utf-8"))
    except (json.JSONDecodeError, ValueError):
        return None


def _cookie_header(token: str) -> str:
    parts = [
        f"{COOKIE_NAME}={token}",
        "Path=/api/incident-demo",
        "HttpOnly",
        "Secure",
        "SameSite=Lax",
        f"Max-Age={COOKIE_MAX_AGE_SEC}",
    ]
    return "; ".join(parts)


def _login_html(error: str | None) -> str:
    err = f'<p class="err">{html.escape(error)}</p>' if error else ""
    return f"""<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"/><meta name="viewport" content="width=device-width,initial-scale=1"/>
<title>Sentinel incident demo — Sign in</title>
<style>
body{{font-family:system-ui,sans-serif;max-width:28rem;margin:3rem auto;padding:0 1rem;background:#0f1419;color:#e6edf3;}}
h1{{font-size:1.25rem;font-weight:600;}}
label{{display:block;margin:.75rem 0 .25rem;color:#8b949e;font-size:.875rem;}}
input{{width:100%;padding:.5rem .65rem;border-radius:6px;border:1px solid #30363d;background:#161b22;color:#e6edf3;box-sizing:border-box;}}
button{{margin-top:1rem;width:100%;padding:.6rem;border:none;border-radius:6px;background:#238636;color:#fff;font-weight:600;cursor:pointer;}}
button:hover{{filter:brightness(1.08);}}
.err{{color:#f85149;font-size:.9rem;}}
p.note{{font-size:.8rem;color:#8b949e;margin-top:1.5rem;line-height:1.4;}}
</style></head><body>
<h1>Sign in</h1>
<p class="note">Demo credentials only. Creates a real Microsoft Sentinel incident in this workspace.</p>
{err}
<form method="post" action="/api/incident-demo">
<input type="hidden" name="action" value="login"/>
<label for="username">Username</label>
<input id="username" name="username" autocomplete="username" required/>
<label for="password">Password</label>
<input id="password" name="password" type="password" autocomplete="current-password" required/>
<button type="submit">Sign in</button>
</form>
</body></html>"""


def _panel_html(success: dict[str, Any] | None = None, error: str | None = None) -> str:
    msg = ""
    if error:
        msg = f'<p class="err">{html.escape(error)}</p>'
    elif success:
        num = success.get("incident_number")
        url = success.get("incident_url") or ""
        iid = success.get("incident_id") or ""
        link = f'<p><a href="{html.escape(url)}" target="_blank" rel="noopener">Open in Azure Portal</a></p>' if url else ""
        msg = (
            f'<p class="ok">Incident created.</p>'
            f'<p class="meta">Number: {html.escape(str(num))} · ID: {html.escape(iid)}</p>'
            f"{link}"
        )
    return f"""<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"/><meta name="viewport" content="width=device-width,initial-scale=1"/>
<title>Sentinel incident demo</title>
<style>
body{{font-family:system-ui,sans-serif;max-width:28rem;margin:3rem auto;padding:0 1rem;background:#0f1419;color:#e6edf3;}}
h1{{font-size:1.25rem;font-weight:600;}}
form button{{margin-top:1rem;width:100%;padding:.6rem;border:none;border-radius:6px;background:#1f6feb;color:#fff;font-weight:600;cursor:pointer;}}
form button:hover{{filter:brightness(1.08);}}
a{{color:#58a6ff;}}
.err{{color:#f85149;}}
.ok{{color:#3fb950;}}
.meta{{font-size:.85rem;color:#8b949e;word-break:break-all;}}
p.note{{font-size:.8rem;color:#8b949e;margin-top:1.5rem;line-height:1.4;}}
</style></head><body>
<h1>Create test incident</h1>
<p class="note">This calls the Sentinel REST API using the Function App&rsquo;s managed identity.</p>
{msg}
<form method="post" action="/api/incident-demo">
<input type="hidden" name="action" value="trigger"/>
<button type="submit">Trigger Sentinel incident</button>
</form>
</body></html>"""


def _html_response(body: str, status: int) -> func.HttpResponse:
    return func.HttpResponse(
        body,
        status_code=status,
        mimetype="text/html; charset=utf-8",
    )


def _text_response(body: str, status: int) -> func.HttpResponse:
    return func.HttpResponse(body, status_code=status, mimetype="text/plain; charset=utf-8")
