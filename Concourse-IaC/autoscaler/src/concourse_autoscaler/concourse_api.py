"""httpx-based client for the bits of the Concourse API the autoscaler needs.

The constructor accepts an optional pre-built ``httpx.Client`` so tests can
inject one backed by ``httpx.MockTransport`` — no real network calls, no
extra mocking libraries.
"""

from __future__ import annotations

import logging
from dataclasses import dataclass

import httpx

logger = logging.getLogger(__name__)

# The `fly` CLI's well-known, publicly documented OAuth client id/secret used
# for the local-auth password grant. Not a secret in the usual sense — it's
# baked into the open-source `fly` binary itself.
FLY_CLIENT_ID = "fly"
FLY_CLIENT_SECRET = "Zmx5"
TOKEN_SCOPE = "openid profile email federated:id groups"

_SNIPPET_LEN = 200
_DEFAULT_TIMEOUT = 10.0


class AutoscalerError(Exception):
    """Raised when the Concourse API can't be reached or returns an error."""


@dataclass(frozen=True)
class BuildCounts:
    pending: int
    started: int


@dataclass(frozen=True)
class Worker:
    name: str
    state: str


class ConcourseApi:
    def __init__(
        self,
        base_url: str,
        username: str,
        password: str,
        client: httpx.Client | None = None,
    ) -> None:
        self._base_url = base_url.rstrip("/")
        self._username = username
        self._password = password
        self._client = client if client is not None else httpx.Client(timeout=_DEFAULT_TIMEOUT)
        self._owns_client = client is None
        self._token: str | None = None

    def close(self) -> None:
        if self._owns_client:
            self._client.close()

    def __enter__(self) -> "ConcourseApi":
        return self

    def __exit__(self, *exc_info: object) -> None:
        self.close()

    # -- internals --------------------------------------------------------

    def _url(self, path: str) -> str:
        return f"{self._base_url}{path}"

    @staticmethod
    def _snippet(response: httpx.Response) -> str:
        text = response.text or ""
        return text[:_SNIPPET_LEN]

    def _fetch_token(self) -> str:
        try:
            response = self._client.post(
                self._url("/sky/issuer/token"),
                auth=(FLY_CLIENT_ID, FLY_CLIENT_SECRET),
                data={
                    "grant_type": "password",
                    "username": self._username,
                    "password": self._password,
                    "scope": TOKEN_SCOPE,
                },
            )
        except httpx.HTTPError as exc:
            raise AutoscalerError(
                f"failed to reach Concourse token endpoint {self._url('/sky/issuer/token')}: {exc}"
            ) from exc

        if response.status_code != 200:
            raise AutoscalerError(
                f"Concourse authentication failed ({response.status_code}): "
                f"{self._snippet(response)}"
            )

        try:
            payload = response.json()
            token = payload["access_token"]
        except (ValueError, KeyError, TypeError) as exc:
            raise AutoscalerError(
                f"Concourse token response missing access_token: {self._snippet(response)}"
            ) from exc

        return token

    def _auth_headers(self) -> dict[str, str]:
        if self._token is None:
            self._token = self._fetch_token()
        return {"Authorization": f"Bearer {self._token}"}

    def _request(
        self, method: str, path: str, *, params: dict | None = None
    ) -> httpx.Response:
        headers = self._auth_headers()
        try:
            response = self._client.request(
                method, self._url(path), headers=headers, params=params
            )
        except httpx.HTTPError as exc:
            raise AutoscalerError(f"{method} {path} failed: {exc}") from exc

        if response.status_code >= 400:
            raise AutoscalerError(
                f"{method} {path} failed ({response.status_code}): {self._snippet(response)}"
            )
        return response

    # -- public API ---------------------------------------------------------

    def get_builds(self) -> BuildCounts:
        """Return counts of pending/started builds from the last 100 builds."""
        response = self._request("GET", "/api/v1/builds", params={"limit": 100})
        builds = response.json()
        pending = sum(1 for build in builds if build.get("status") == "pending")
        started = sum(1 for build in builds if build.get("status") == "started")
        return BuildCounts(pending=pending, started=started)

    def get_workers(self) -> list[Worker]:
        response = self._request("GET", "/api/v1/workers")
        workers = response.json()
        return [
            Worker(name=w.get("name", ""), state=w.get("state", "")) for w in workers
        ]

    def land_worker(self, name: str) -> None:
        """Best-effort: land a worker, logging (not raising) on failure."""
        self._best_effort("PUT", f"/api/v1/workers/{name}/land", action="land")

    def prune_worker(self, name: str) -> None:
        """Best-effort: prune a worker, logging (not raising) on failure."""
        self._best_effort("PUT", f"/api/v1/workers/{name}/prune", action="prune")

    def _best_effort(self, method: str, path: str, *, action: str) -> None:
        try:
            self._request(method, path)
        except AutoscalerError as exc:
            logger.warning("%s failed for %s (continuing): %s", action, path, exc)
