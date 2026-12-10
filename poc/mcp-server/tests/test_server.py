import json
from typing import Any

import pytest
from mcp import Client
from starlette.testclient import TestClient

from runbook_mcp.server import DEFAULT_CATALOG, Catalog, build_app, build_server


@pytest.fixture
def anyio_backend() -> str:
    return "asyncio"


@pytest.fixture
async def client():
    async with Client(build_server(Catalog.load(DEFAULT_CATALOG))) as c:
        yield c


def payload(result: Any) -> dict[str, Any]:
    assert not result.is_error, result.content[0].text
    if result.structured_content is not None:
        return result.structured_content
    return json.loads(result.content[0].text)


@pytest.mark.anyio
async def test_lists_expected_tools(client):
    tools = {t.name: t for t in (await client.list_tools()).tools}
    assert set(tools) == {"list_services", "get_service", "find_runbook", "record_incident_note",
                          "list_incident_notes"}
    assert tools["get_service"].annotations.read_only_hint is True
    assert tools["record_incident_note"].annotations.read_only_hint is False


@pytest.mark.anyio
async def test_get_service(client):
    data = payload(await client.call_tool("get_service", {"name": "Checkout"}))
    assert data["owner"] == "team-commerce"
    assert data["dependencies"] == ["payments", "inventory"]


@pytest.mark.anyio
async def test_unknown_service_is_tool_error(client):
    result = await client.call_tool("get_service", {"name": "nope"})
    assert result.is_error and "unknown service" in result.content[0].text


@pytest.mark.anyio
async def test_find_runbook_matches_event_reason(client):
    data = payload(await client.call_tool("find_runbook", {"symptom": "Back-off restarting failed container"}))
    assert data["matches"][0]["id"] == "RB-001"


@pytest.mark.anyio
async def test_find_runbook_scoped_to_service(client):
    data = payload(await client.call_tool("find_runbook", {"symptom": "ErrImagePull", "service": "inventory"}))
    assert data["matches"] == []


@pytest.mark.anyio
async def test_record_and_list_notes(client):
    note = payload(await client.call_tool("record_incident_note",
                                          {"service": "payments", "severity": "SEV2", "summary": "Pulls failing"}))
    assert note["id"].startswith("INC-")
    notes = payload(await client.call_tool("list_incident_notes", {"service": "payments"}))["notes"]
    assert [n["id"] for n in notes] == [note["id"]]


@pytest.mark.anyio
async def test_record_rejects_invalid_severity(client):
    result = await client.call_tool("record_incident_note",
                                    {"service": "payments", "severity": "P1", "summary": "x"})
    assert result.is_error


@pytest.mark.anyio
async def test_tool_schemas_have_no_nullable_unions(client):
    for tool in (await client.list_tools()).tools:
        assert "anyOf" not in json.dumps(tool.input_schema), tool.name


@pytest.mark.anyio
async def test_list_notes_without_service(client):
    await client.call_tool("record_incident_note", {"service": "checkout", "severity": "SEV1", "summary": "x"})
    assert payload(await client.call_tool("list_incident_notes", {}))["notes"]


def test_catalog_rejects_dangling_runbook(tmp_path):
    bad = tmp_path / "catalog.yaml"
    bad.write_text("services:\n  - name: a\n    runbooks: [RB-999]\nrunbooks: []\n", encoding="utf-8")
    with pytest.raises(ValueError, match="unknown runbooks"):
        Catalog.load(bad)


INIT = {"jsonrpc": "2.0", "id": 1, "method": "initialize",
        "params": {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "t", "version": "1"}}}
MCP_HEADERS = {"Accept": "application/json, text/event-stream", "Content-Type": "application/json"}


@pytest.fixture
def http(monkeypatch):
    monkeypatch.setenv("RUNBOOK_MCP_ALLOWED_HOSTS", "testserver")
    with TestClient(build_app()) as c:
        yield c


def test_health(http):
    assert http.get("/healthz").json()["status"] == "ok"


def test_initialize_over_streamable_http(http):
    r = http.post("/mcp", json=INIT, headers=MCP_HEADERS)
    assert r.status_code == 200
    assert "runbook-mcp" in r.text


def test_dns_rebinding_protection_rejects_foreign_host(http):
    r = http.post("/mcp", json=INIT, headers={**MCP_HEADERS, "Host": "evil.example.com"})
    assert r.status_code in (400, 403, 421)
