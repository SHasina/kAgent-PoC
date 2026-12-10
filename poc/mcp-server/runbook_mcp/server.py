"""runbook-mcp: a small MCP server exposing a service catalog, runbooks, and incident notes.

It is deliberately simple and stateless apart from an in-memory note store, so it can run as an
ordinary Deployment and be registered with kagent as a RemoteMCPServer.
"""

from __future__ import annotations

import itertools
import logging
import os
import threading
from dataclasses import dataclass, field
from datetime import UTC, datetime
from pathlib import Path
from typing import Any, Literal

import yaml
from mcp.server.mcpserver import MCPServer
from mcp.server.mcpserver.exceptions import ToolError
from mcp.server.transport_security import TransportSecuritySettings
from mcp.types import ToolAnnotations
from starlette.applications import Starlette
from starlette.requests import Request
from starlette.responses import JSONResponse, Response

__version__ = "0.1.0"

log = logging.getLogger("runbook_mcp")

DEFAULT_CATALOG = Path(__file__).with_name("catalog.yaml")

INSTRUCTIONS = (
    "Service catalog and runbook lookup for the demo-apps platform. "
    "Use list_services or get_service to learn ownership, tier, and dependencies. "
    "Use find_runbook with an observed symptom (for example an event reason or error text) "
    "to retrieve remediation steps. record_incident_note writes state and may require approval."
)

Severity = Literal["SEV1", "SEV2", "SEV3", "SEV4"]


@dataclass(frozen=True)
class Catalog:
    services: dict[str, dict[str, Any]]
    runbooks: dict[str, dict[str, Any]]

    @classmethod
    def load(cls, path: Path) -> Catalog:
        data = yaml.safe_load(path.read_text(encoding="utf-8")) or {}
        services = {s["name"]: s for s in data.get("services", [])}
        runbooks = {r["id"]: r for r in data.get("runbooks", [])}
        for svc in services.values():
            missing = [rb for rb in svc.get("runbooks", []) if rb not in runbooks]
            if missing:
                raise ValueError(f"service {svc['name']} references unknown runbooks {missing}")
        return cls(services=services, runbooks=runbooks)


@dataclass
class NoteStore:
    """Process-local note store. Notes are lost on restart, which is acceptable for a demo tool."""

    max_notes: int = 500
    _notes: list[dict[str, Any]] = field(default_factory=list)
    _ids: itertools.count = field(default_factory=lambda: itertools.count(1))
    _lock: threading.Lock = field(default_factory=threading.Lock)

    def add(self, service: str, severity: str, summary: str) -> dict[str, Any]:
        with self._lock:
            note = {
                "id": f"INC-{next(self._ids):04d}",
                "service": service,
                "severity": severity,
                "summary": summary,
                "created_at": datetime.now(UTC).isoformat(timespec="seconds"),
            }
            self._notes.append(note)
            del self._notes[: max(0, len(self._notes) - self.max_notes)]
            return note

    def list(self, service: str | None) -> list[dict[str, Any]]:
        with self._lock:
            return [n for n in self._notes if service is None or n["service"] == service]


# Tool parameters avoid nullable types (anyOf with null): optional strings default to "" so the
# generated JSON schemas stay within what every model provider's function calling accepts.
def build_server(catalog: Catalog, notes: NoteStore | None = None) -> MCPServer:
    notes = notes or NoteStore()
    mcp = MCPServer(
        name="runbook-mcp",
        title="Service catalog and runbooks",
        version=__version__,
        instructions=INSTRUCTIONS,
    )

    read_only = ToolAnnotations(read_only_hint=True, open_world_hint=False)

    @mcp.tool(title="List services", annotations=read_only)
    def list_services() -> dict[str, Any]:
        """List every service in the catalog with its namespace, owner, and tier."""
        return {
            "services": [
                {k: s.get(k) for k in ("name", "namespace", "owner", "tier")}
                for s in sorted(catalog.services.values(), key=lambda s: s["name"])
            ]
        }

    @mcp.tool(title="Get service", annotations=read_only)
    def get_service(name: str) -> dict[str, Any]:
        """Return ownership, tier, SLO, dependencies, and runbook IDs for one service.

        Args:
            name: Service name, for example "checkout".
        """
        svc = catalog.services.get(name.strip().lower())
        if svc is None:
            raise ToolError(f"unknown service {name!r}; known services: {sorted(catalog.services)}")
        return dict(svc)

    @mcp.tool(title="Find runbook", annotations=read_only)
    def find_runbook(symptom: str, service: str = "") -> dict[str, Any]:
        """Find runbooks whose symptoms match observed text such as an event reason or log line.

        Args:
            symptom: Observed text, for example "CrashLoopBackOff" or "Insufficient cpu".
            service: Optional service name to restrict results to that service's runbooks; empty for all.
        """
        text = symptom.lower()
        candidates = catalog.runbooks.values()
        if service.strip():
            svc = catalog.services.get(service.strip().lower())
            if svc is None:
                raise ToolError(f"unknown service {service!r}")
            candidates = [catalog.runbooks[rb] for rb in svc.get("runbooks", [])]
        scored = []
        for rb in candidates:
            hits = [s for s in rb.get("symptoms", []) if s.lower() in text or text in s.lower()]
            if hits:
                scored.append((len(hits), rb))
        scored.sort(key=lambda pair: (-pair[0], pair[1]["id"]))
        return {"symptom": symptom, "matches": [rb for _, rb in scored]}

    @mcp.tool(
        title="Record incident note",
        annotations=ToolAnnotations(read_only_hint=False, destructive_hint=False, idempotent_hint=False,
                                    open_world_hint=False),
    )
    def record_incident_note(service: str, severity: Severity, summary: str) -> dict[str, Any]:
        """Record an incident note for a service. This writes state and should be approved by a human.

        Args:
            service: Service name from the catalog.
            severity: One of SEV1, SEV2, SEV3, SEV4.
            summary: Current impact, hypothesis, and next step, at most 2000 characters.
        """
        name = service.strip().lower()
        if name not in catalog.services:
            raise ToolError(f"unknown service {service!r}")
        summary = summary.strip()
        if not summary or len(summary) > 2000:
            raise ToolError("summary must be between 1 and 2000 characters")
        note = notes.add(name, severity, summary)
        log.info("incident note recorded", extra={"note_id": note["id"], "service": name, "severity": severity})
        return note

    @mcp.tool(title="List incident notes", annotations=read_only)
    def list_incident_notes(service: str = "") -> dict[str, Any]:
        """List recorded incident notes, optionally for a single service (empty for all)."""
        return {"notes": notes.list(service.strip().lower() or None)}

    @mcp.custom_route("/healthz", methods=["GET"], include_in_schema=False)
    async def healthz(_: Request) -> Response:
        return JSONResponse({"status": "ok", "version": __version__})

    return mcp


def allowed_hosts() -> list[str]:
    raw = os.environ.get(
        "RUNBOOK_MCP_ALLOWED_HOSTS",
        "runbook-mcp.poc-tools.svc.cluster.local:8000,localhost:8000,127.0.0.1:8000",
    )
    return [h.strip() for h in raw.split(",") if h.strip()]


def build_app(catalog_path: Path | None = None) -> Starlette:
    catalog = Catalog.load(catalog_path or Path(os.environ.get("RUNBOOK_MCP_CATALOG", DEFAULT_CATALOG)))
    hosts = allowed_hosts()
    return build_server(catalog).streamable_http_app(
        # Stateless: any replica can serve any request without session affinity.
        stateless_http=True,
        transport_security=TransportSecuritySettings(
            enable_dns_rebinding_protection=True,
            allowed_hosts=hosts,
            allowed_origins=[f"http://{h}" for h in hosts],
        ),
        host=os.environ.get("RUNBOOK_MCP_HOST", "0.0.0.0"),
    )
