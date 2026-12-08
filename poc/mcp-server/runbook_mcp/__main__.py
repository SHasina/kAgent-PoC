import logging
import os

import uvicorn

from runbook_mcp.server import build_app


def main() -> None:
    logging.basicConfig(
        level=os.environ.get("RUNBOOK_MCP_LOG_LEVEL", "INFO"),
        format='{"ts":"%(asctime)s","level":"%(levelname)s","logger":"%(name)s","msg":"%(message)s"}',
    )
    uvicorn.run(
        build_app(),
        host=os.environ.get("RUNBOOK_MCP_HOST", "0.0.0.0"),
        port=int(os.environ.get("RUNBOOK_MCP_PORT", "8000")),
        log_config=None,
        timeout_graceful_shutdown=10,
    )


if __name__ == "__main__":
    main()
