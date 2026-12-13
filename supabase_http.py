"""Bounded Supabase connections with credentials supplied for each operation."""

from contextlib import asynccontextmanager
from contextvars import ContextVar
from functools import partial
from http.cookiejar import DefaultCookiePolicy
import logging
from time import perf_counter
from uuid import uuid4

import httpx


logger = logging.getLogger("uvicorn.error.dispatchly.requests")


class NoCookies(DefaultCookiePolicy):
    def set_ok(self, cookie, request):
        return False


@asynccontextmanager
async def connection_scope():
    # Create the client lazily on the event loop that will use it.
    connection = Connections()
    marker = current_connections.set(connection)
    try:
        yield connection
    finally:
        current_connections.reset(marker)
        if connection.client is not None:
            await connection.client.aclose()


class Connections:
    client: httpx.AsyncClient | None = None

    def get_client(self):
        if self.client is None:
            self.client = httpx.AsyncClient(
                follow_redirects=False,
                limits=httpx.Limits(max_connections=24, max_keepalive_connections=12, keepalive_expiry=30),
            )
            self.client.cookies.jar.set_policy(NoCookies())
        return self.client


current_connections: ContextVar[Connections | None] = ContextVar("supabase_connections", default=None)


class TimedClient:
    def __init__(self, client: httpx.AsyncClient, timeout: float):
        limits = httpx.Timeout(timeout, connect=min(timeout, 5), pool=min(timeout, 2))
        self.get = partial(client.get, timeout=limits)
        self.post = partial(client.post, timeout=limits)
        self.stream = partial(client.stream, timeout=limits)


@asynccontextmanager
async def supabase_client(timeout: float):
    connections = current_connections.get()
    if connections is None:
        async with connection_scope() as connections:
            yield TimedClient(connections.get_client(), timeout)
    else:
        yield TimedClient(connections.get_client(), timeout)


@asynccontextmanager
async def lifespan(_app):
    async with connection_scope() as connections:
        yield {"supabase_connections": connections}


class ApiTiming:
    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http" or not scope["path"].startswith("/api/"):
            await self.app(scope, receive, send)
            return

        started = perf_counter()
        request_id = uuid4().hex
        scope.setdefault("state", {})["request_id"] = request_id
        status = 500

        async def send_with_id(message):
            nonlocal status
            if message["type"] == "http.response.start":
                status = message["status"]
                message["headers"] = [*message.get("headers", []), (b"x-request-id", request_id.encode("ascii"))]
            await send(message)

        try:
            connections = scope.get("state", {}).get("supabase_connections")
            if connections is None:
                # Some serverless ASGI adapters do not run lifespan events.
                async with connection_scope():
                    await self.app(scope, receive, send_with_id)
            else:
                marker = current_connections.set(connections)
                try:
                    await self.app(scope, receive, send_with_id)
                finally:
                    current_connections.reset(marker)
        finally:
            path = getattr(scope.get("route"), "path", "<unmatched>")
            logger.info("request_id=%s route=%s status=%d duration_ms=%.1f",
                        request_id, path, status, (perf_counter() - started) * 1000)
