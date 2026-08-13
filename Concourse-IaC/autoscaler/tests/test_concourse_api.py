from __future__ import annotations

import httpx
import pytest

from concourse_autoscaler.concourse_api import AutoscalerError, ConcourseApi

BASE_URL = "http://concourse.test"


def _token_response() -> httpx.Response:
    return httpx.Response(200, json={"access_token": "test-token", "token_type": "bearer"})


def make_client(handler) -> httpx.Client:
    return httpx.Client(transport=httpx.MockTransport(handler))


def test_get_builds_happy_path():
    calls = []

    def handler(request: httpx.Request) -> httpx.Response:
        calls.append((request.method, request.url.path))
        if request.url.path == "/sky/issuer/token":
            assert request.headers["authorization"].startswith("Basic ")
            return _token_response()
        if request.url.path == "/api/v1/builds":
            assert request.headers["authorization"] == "Bearer test-token"
            assert request.url.params["limit"] == "100"
            return httpx.Response(
                200,
                json=[
                    {"id": 1, "status": "pending"},
                    {"id": 2, "status": "pending"},
                    {"id": 3, "status": "started"},
                    {"id": 4, "status": "succeeded"},
                ],
            )
        raise AssertionError(f"unexpected request: {request.method} {request.url}")

    api = ConcourseApi(BASE_URL, "admin", "hunter2", client=make_client(handler))
    counts = api.get_builds()
    assert counts.pending == 2
    assert counts.started == 1
    assert ("POST", "/sky/issuer/token") in calls
    assert ("GET", "/api/v1/builds") in calls


def test_get_workers_happy_path():
    def handler(request: httpx.Request) -> httpx.Response:
        if request.url.path == "/sky/issuer/token":
            return _token_response()
        if request.url.path == "/api/v1/workers":
            return httpx.Response(
                200,
                json=[
                    {"name": "worker-static", "state": "running"},
                    {"name": "worker-elastic-0", "state": "stalled"},
                ],
            )
        raise AssertionError(f"unexpected request: {request.url}")

    api = ConcourseApi(BASE_URL, "admin", "hunter2", client=make_client(handler))
    workers = api.get_workers()
    assert [(w.name, w.state) for w in workers] == [
        ("worker-static", "running"),
        ("worker-elastic-0", "stalled"),
    ]


def test_token_reused_across_calls():
    token_calls = 0

    def handler(request: httpx.Request) -> httpx.Response:
        nonlocal token_calls
        if request.url.path == "/sky/issuer/token":
            token_calls += 1
            return _token_response()
        if request.url.path == "/api/v1/workers":
            return httpx.Response(200, json=[])
        if request.url.path == "/api/v1/builds":
            return httpx.Response(200, json=[])
        raise AssertionError("unexpected request")

    api = ConcourseApi(BASE_URL, "admin", "hunter2", client=make_client(handler))
    api.get_workers()
    api.get_builds()
    assert token_calls == 1


def test_auth_failure_raises_autoscaler_error_with_body_snippet():
    def handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(401, text="invalid username or password")

    api = ConcourseApi(BASE_URL, "admin", "wrong", client=make_client(handler))
    with pytest.raises(AutoscalerError, match="invalid username or password"):
        api.get_builds()


def test_builds_request_failure_raises_autoscaler_error():
    def handler(request: httpx.Request) -> httpx.Response:
        if request.url.path == "/sky/issuer/token":
            return _token_response()
        return httpx.Response(500, text="internal server error")

    api = ConcourseApi(BASE_URL, "admin", "hunter2", client=make_client(handler))
    with pytest.raises(AutoscalerError, match="500"):
        api.get_builds()


def test_land_worker_best_effort_swallows_failure(caplog):
    def handler(request: httpx.Request) -> httpx.Response:
        if request.url.path == "/sky/issuer/token":
            return _token_response()
        if request.url.path.endswith("/land"):
            return httpx.Response(500, text="cannot land")
        raise AssertionError("unexpected request")

    api = ConcourseApi(BASE_URL, "admin", "hunter2", client=make_client(handler))
    # must not raise
    api.land_worker("worker-elastic-2")


def test_prune_worker_best_effort_swallows_failure():
    def handler(request: httpx.Request) -> httpx.Response:
        if request.url.path == "/sky/issuer/token":
            return _token_response()
        if request.url.path.endswith("/prune"):
            return httpx.Response(404, text="not found")
        raise AssertionError("unexpected request")

    api = ConcourseApi(BASE_URL, "admin", "hunter2", client=make_client(handler))
    # must not raise
    api.prune_worker("worker-elastic-2")


def test_land_worker_success_hits_expected_path():
    seen_paths = []

    def handler(request: httpx.Request) -> httpx.Response:
        if request.url.path == "/sky/issuer/token":
            return _token_response()
        seen_paths.append((request.method, request.url.path))
        return httpx.Response(200, json={})

    api = ConcourseApi(BASE_URL, "admin", "hunter2", client=make_client(handler))
    api.land_worker("worker-elastic-1")
    assert ("PUT", "/api/v1/workers/worker-elastic-1/land") in seen_paths
