"""Loopback-only pilot inference proxy; never expose this module to a LAN."""
import asyncio
import hmac
import json
import os

import anyio
import httpx
from starlette.applications import Starlette
from starlette.requests import ClientDisconnect
from starlette.responses import JSONResponse, Response, StreamingResponse
from starlette.routing import Route
from starlette.background import BackgroundTask

UPSTREAM = "http://127.0.0.1:4000"
MODEL = "local-fast"
MAX_REQUEST = 2 * 1024 * 1024
MAX_RESPONSE = 8 * 1024 * 1024
MAX_TOKENS = 4096
ALLOWED = {
    "model", "messages", "tools", "tool_choice", "parallel_tool_calls",
    "stream", "stream_options", "max_tokens", "max_completion_tokens",
    "temperature", "top_p", "frequency_penalty", "presence_penalty",
    "stop", "seed", "n", "reasoning_effort",
}
MESSAGE_FIELDS = {
    "role", "content", "name", "tool_calls", "tool_call_id",
    "reasoning_content", "reasoning", "refusal",
}


def error(status, message):
    return JSONResponse({"error": {"message": message}}, status_code=status,
                        headers={"Cache-Control": "no-store"})


def text_content(value):
    return value is None or isinstance(value, str) or (
        isinstance(value, list) and all(
            isinstance(part, dict) and set(part) == {"type", "text"}
            and part["type"] == "text" and isinstance(part["text"], str)
            for part in value
        )
    )


def function_call(call):
    return (isinstance(call, dict) and set(call) <= {"id", "type", "function"}
            and call.get("type") == "function" and isinstance(call.get("id"), str)
            and isinstance(call.get("function"), dict)
            and set(call["function"]) == {"name", "arguments"}
            and all(isinstance(v, str) for v in call["function"].values()))


def validate(body):
    if not isinstance(body, dict) or set(body) - ALLOWED or body.get("model") != MODEL:
        raise ValueError("Unsupported field or model")
    messages = body.get("messages")
    if not isinstance(messages, list) or not messages:
        raise ValueError("Messages required")
    for msg in messages:
        if (not isinstance(msg, dict) or set(msg) - MESSAGE_FIELDS
                or msg.get("role") not in {"system", "developer", "user", "assistant", "tool"}
                or not text_content(msg.get("content"))):
            raise ValueError("Only text messages and function calls are supported")
        for field in ("name", "tool_call_id", "reasoning_content", "reasoning", "refusal"):
            if field in msg and msg[field] is not None and not isinstance(msg[field], str):
                raise ValueError("Invalid message field")
        if "tool_calls" in msg and (not isinstance(msg["tool_calls"], list)
                or not all(function_call(c) for c in msg["tool_calls"])):
            raise ValueError("Invalid function call")
    if "tools" in body:
        if not isinstance(body["tools"], list) or not all(
            isinstance(t, dict) and set(t) == {"type", "function"}
            and t["type"] == "function" and isinstance(t["function"], dict)
            and set(t["function"]) <= {"name", "description", "parameters", "strict"}
            and isinstance(t["function"].get("name"), str)
            for t in body["tools"]
        ):
            raise ValueError("Only function tools are supported")
    if "tool_choice" in body:
        choice = body["tool_choice"]
        if not ((isinstance(choice, str) and choice in {"auto", "none", "required"})
                or (isinstance(choice, dict) and set(choice) == {"type", "function"}
                    and choice["type"] == "function" and isinstance(choice["function"], dict)
                    and set(choice["function"]) == {"name"}
                    and isinstance(choice["function"]["name"], str))):
            raise ValueError("Invalid tool choice")
    for field in ("stream", "parallel_tool_calls"):
        if field in body and type(body[field]) is not bool:
            raise ValueError("Invalid boolean")
    if "stream_options" in body and (not isinstance(body["stream_options"], dict)
            or set(body["stream_options"]) - {"include_usage"}
            or any(type(v) is not bool for v in body["stream_options"].values())):
        raise ValueError("Invalid stream options")
    for field, lower, upper in (("temperature", 0, 2), ("top_p", 0, 1),
                                ("frequency_penalty", -2, 2), ("presence_penalty", -2, 2)):
        if field in body and (type(body[field]) not in (int, float)
                or not lower <= body[field] <= upper):
            raise ValueError("Invalid sampling parameter")
    if "seed" in body and (type(body["seed"]) is not int or not -(2**63) <= body["seed"] < 2**63):
        raise ValueError("Invalid seed")
    if "stop" in body and body["stop"] is not None and not (
            isinstance(body["stop"], str) or (isinstance(body["stop"], list)
                and len(body["stop"]) <= 4 and all(isinstance(s, str) for s in body["stop"]))):
        raise ValueError("Invalid stop sequence")
    if "reasoning_effort" in body and (not isinstance(body["reasoning_effort"], str)
            or body["reasoning_effort"] not in {"none", "minimal", "low", "medium", "high", "xhigh"}):
        raise ValueError("Invalid reasoning effort")
    if type(body.get("n", 1)) is not int or body.get("n", 1) != 1:
        raise ValueError("Only one completion is permitted")
    limits = [k for k in ("max_tokens", "max_completion_tokens") if k in body]
    if len(limits) > 1 or any(type(body[k]) is not int or not 1 <= body[k] <= MAX_TOKENS for k in limits):
        raise ValueError("Invalid output token limit")
    if not limits:
        body["max_tokens"] = MAX_TOKENS
    return body


def key_valid(key, minimum):
    return isinstance(key, str) and len(key) >= minimum and all(33 <= ord(c) <= 126 for c in key)


def create_app(agent_key, upstream_key):
    if not key_valid(agent_key, 32) or not key_valid(upstream_key, 1) or agent_key == upstream_key:
        raise ValueError("Missing, invalid, or reused credential")
    gate = asyncio.Lock()
    expected = ("Bearer " + agent_key).encode()

    async def handle(request):
        if request.client is None or request.client.host != "127.0.0.1":
            return error(403, "Loopback only")
        auth = request.headers.getlist("authorization")
        if len(auth) != 1 or not hmac.compare_digest(auth[0].encode(), expected):
            return error(401, "Unauthorized")
        if request.url.query:
            return error(400, "Query parameters not permitted")
        is_models = request.url.path == "/v1/models"
        if request.method != ("GET" if is_models else "POST"):
            return error(405, "Method not permitted")
        if gate.locked():
            return error(429, "One request at a time")
        await gate.acquire()
        client = None
        upstream = None
        released = False
        streaming = False

        async def cleanup():
            nonlocal released
            if released:
                return
            released = True
            with anyio.CancelScope(shield=True):
                try:
                    try:
                        if upstream is not None:
                            await upstream.aclose()
                    finally:
                        if client is not None:
                            await client.aclose()
                finally:
                    gate.release()

        try:
            payload = None
            if not is_models:
                if request.headers.get("content-type", "").split(";")[0].strip().lower() != "application/json":
                    return error(415, "JSON required")
                if request.headers.get("content-encoding", "identity").lower() != "identity":
                    return error(415, "Compressed request not supported")
                data = bytearray()
                try:
                    with anyio.fail_after(15):
                        async for chunk in request.stream():
                            if len(data) + len(chunk) > MAX_REQUEST:
                                return error(413, "Request too large")
                            data.extend(chunk)
                    payload = validate(json.loads(data))
                    json.dumps(payload, allow_nan=False)
                except (ValueError, TypeError, RecursionError):
                    return error(400, "Invalid or unsupported request")
                except (TimeoutError, ClientDisconnect):
                    return error(408, "Request interrupted")
            client = httpx.AsyncClient(trust_env=False, follow_redirects=False,
                                       timeout=httpx.Timeout(300, connect=5))
            # The caller cannot control the upstream URL, method, headers, or credentials.
            req = client.build_request(
                "GET" if is_models else "POST",
                UPSTREAM + ("/v1/models" if is_models else "/v1/chat/completions"),
                headers={"Authorization": "Bearer " + upstream_key, "Accept-Encoding": "identity"},
                json=payload,
            )
            upstream = await client.send(req, stream=True)
            if upstream.status_code != 200:
                return error(502, "Inference gateway rejected request")
            content_type = upstream.headers.get("content-type", "").split(";")[0].strip().lower()

            async def chunks():
                size = 0
                async for chunk in upstream.aiter_bytes():
                    size += len(chunk)
                    if size > MAX_RESPONSE:
                        raise ValueError("Upstream response too large")
                    yield chunk

            if payload is not None and payload.get("stream") is True:
                if content_type != "text/event-stream":
                    return error(502, "Expected event stream")

                async def stream():
                    try:
                        async for chunk in chunks():
                            yield chunk
                    except (httpx.HTTPError, ValueError):
                        raise RuntimeError("Upstream stream interrupted") from None
                    finally:
                        await cleanup()

                response = StreamingResponse(stream(), media_type="text/event-stream",
                                             headers={"Cache-Control": "no-store"},
                                             background=BackgroundTask(cleanup))
                streaming = True
                return response
            if content_type != "application/json":
                return error(502, "Expected JSON response")
            result = b"".join([chunk async for chunk in chunks()])
            if is_models:
                catalog = json.loads(result)
                if not any(isinstance(m, dict) and m.get("id") == MODEL for m in catalog["data"]):
                    return error(502, "Local model unavailable")
                return JSONResponse({"object": "list", "data": [{"id": MODEL, "object": "model", "owned_by": "local"}]},
                                    headers={"Cache-Control": "no-store"})
            if not isinstance(json.loads(result), dict):
                return error(502, "Invalid inference response")
            return Response(result, media_type="application/json", headers={"Cache-Control": "no-store"})
        except (httpx.HTTPError, ValueError, TypeError, KeyError, RecursionError):
            return error(502, "Inference gateway unavailable")
        finally:
            if not streaming:
                await cleanup()

    app = Starlette(routes=[Route("/v1/models", handle, methods=["GET"]),
                            Route("/v1/chat/completions", handle, methods=["POST"])])
    app.router.redirect_slashes = False
    return app


if __name__ == "__main__":
    import uvicorn

    uvicorn.run(create_app(os.environ["LOCAL_AI_AGENT_KEY"], os.environ["LITELLM_MASTER_KEY"]),
                host="127.0.0.1", port=14001, proxy_headers=False,
                limit_concurrency=8, access_log=False, server_header=False)
