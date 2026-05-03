import json
import logging
import os
from typing import Any
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

import azure.functions as func
from azure.identity import DefaultAzureCredential


OPENAI_SCOPE = "https://cognitiveservices.azure.com/.default"
OPENAI_API_VERSION = "2024-02-15-preview"


def main(req: func.HttpRequest) -> func.HttpResponse:
    try:
        payload = req.get_json()
    except ValueError:
        return func.HttpResponse("Expected a JSON Sentinel alert or incident payload.", status_code=400)

    recommendation = build_recommendation(payload)
    response_body = {
        "mode": os.getenv("AUTO_RESPONSE_MODE", "recommend"),
        "recommendation": recommendation,
    }

    webhook_url = os.getenv("RESPONSE_WEBHOOK_URL")
    if webhook_url:
        post_json(webhook_url, response_body)

    return func.HttpResponse(
        json.dumps(response_body),
        status_code=200,
        mimetype="application/json",
    )


def build_recommendation(payload: dict[str, Any]) -> dict[str, Any]:
    endpoint = os.environ["AZURE_OPENAI_ENDPOINT"].rstrip("/")
    deployment = os.environ["AZURE_OPENAI_DEPLOYMENT"]
    token = DefaultAzureCredential().get_token(OPENAI_SCOPE).token
    url = (
        f"{endpoint}/openai/deployments/{deployment}/chat/completions"
        f"?api-version={OPENAI_API_VERSION}"
    )
    body = {
        "messages": [
            {
                "role": "system",
                "content": (
                    "You are a SOC triage assistant. Review Microsoft Sentinel network "
                    "alerts and return concise JSON with severity, rationale, recommended "
                    "containment actions, and evidence fields."
                ),
            },
            {
                "role": "user",
                "content": json.dumps(payload, default=str),
            },
        ],
        "temperature": 0.1,
        "response_format": {"type": "json_object"},
    }

    request = Request(
        url,
        data=json.dumps(body).encode("utf-8"),
        headers={
            "Authorization": f"Bearer {token}",
            "Content-Type": "application/json",
        },
        method="POST",
    )

    try:
        with urlopen(request, timeout=30) as response:
            completion = json.loads(response.read().decode("utf-8"))
    except (HTTPError, URLError, TimeoutError) as exc:
        logging.exception("Azure OpenAI triage request failed")
        return {
            "severity": "Unknown",
            "rationale": f"AI triage failed: {exc}",
            "recommended_actions": ["Review the Sentinel incident manually."],
            "evidence": {},
        }

    message = completion["choices"][0]["message"]["content"]
    try:
        return json.loads(message)
    except json.JSONDecodeError:
        return {
            "severity": "Unknown",
            "rationale": message,
            "recommended_actions": ["Review model output before taking action."],
            "evidence": {},
        }


def post_json(url: str, payload: dict[str, Any]) -> None:
    request = Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers={"Content-Type": "application/json"},
        method="POST",
    )

    try:
        with urlopen(request, timeout=10):
            return
    except (HTTPError, URLError, TimeoutError):
        logging.exception("Failed to post responder output to downstream webhook")
