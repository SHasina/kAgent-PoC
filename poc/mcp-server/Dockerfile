# syntax=docker/dockerfile:1.7
FROM python:3.13-slim AS build
WORKDIR /src
COPY pyproject.toml ./
COPY runbook_mcp ./runbook_mcp
RUN pip install --no-cache-dir --prefix=/install .

FROM python:3.13-slim
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin app
COPY --from=build /install /usr/local
USER 10001
ENV PYTHONUNBUFFERED=1 \
    RUNBOOK_MCP_PORT=8000
EXPOSE 8000
ENTRYPOINT ["python", "-m", "runbook_mcp"]
