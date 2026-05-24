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
        "scenario": infer_scenario(payload),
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


def infer_scenario(payload: dict[str, Any]) -> str:
    blob = json.dumps(payload, default=str).lower()
    if any(
        token in blob
        for token in (
            "ssh brute",
            "brute force",
            "brute-force",
            "failed password",
            "t1110",
            "credentialaccess",
        )
    ):
        return "ssh_brute_force"
    if any(
        token in blob
        for token in (
            "port scan",
            "port-scan",
            "portscan",
            "t1046",
            "reconnaissance",
            "distinctports",
        )
    ):
        return "port_scan"
    return "general"


def system_prompt(scenario: str) -> str:
    base = (
        "You are a SOC triage assistant. Review Microsoft Sentinel alerts/incidents and "
        "return concise JSON with keys: severity, rationale, recommended_actions (array), "
        "evidence (object with source_ip, target_hosts, failed_attempts when known), "
        "mitre_techniques (array of IDs, e.g. T1110)."
    )
    if scenario == "ssh_brute_force":
        base += (
            " This incident is SSH brute-force related (MITRE T1110). "
            "Recommend blocking or restricting the source IP on NSG/firewall, reviewing "
            "auth logs on affected Linux hosts, disabling password SSH if keys-only is policy, "
            "and checking for successful logins from the same source. Do not recommend destructive actions."
        )
    elif scenario == "port_scan":
        base += (
            " This incident is port-scan / network reconnaissance related (MITRE T1046). "
            "Recommend reviewing NTANetAnalytics or flow logs for SrcIp and scanned DestPort list, "
            "correlating with asset ownership, blocking or rate-limiting the scanner at NSG/firewall if unauthorized, "
            "and checking for follow-on connections from the same source. Do not recommend destructive actions."
        )
    return base


def build_recommendation(payload: dict[str, Any]) -> dict[str, Any]:
    scenario = infer_scenario(payload)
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
                "content": system_prompt(scenario),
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
