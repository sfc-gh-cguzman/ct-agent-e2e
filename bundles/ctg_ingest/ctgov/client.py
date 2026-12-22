"""ClinicalTrials.gov v2 API client. Standard library only (urllib), so the Code Bundle
needs no package installs and no PyPI egress."""

from __future__ import annotations

import json
import logging
import random
import time
import urllib.error
import urllib.parse
import urllib.request
from collections.abc import Iterator
from dataclasses import dataclass

log = logging.getLogger(__name__)

BASE_URL = "https://clinicaltrials.gov/api/v2"
USER_AGENT = "snowflake-ctg-ingest/1.0 (+https://www.snowflake.com)"
RETRYABLE_STATUS = {429, 500, 502, 503, 504}


class CtgovError(RuntimeError):
    pass


@dataclass
class Page:
    number: int
    studies: list[dict]
    total_count: int | None
    next_token: str | None


class CtgovClient:
    def __init__(
        self,
        base_url: str = BASE_URL,
        timeout_s: float = 120.0,
        max_retries: int = 8,
        backoff_base_s: float = 2.0,
        backoff_max_s: float = 120.0,
        opener=None,
        sleep=time.sleep,
    ):
        self.base_url = base_url.rstrip("/")
        self.timeout_s = timeout_s
        self.max_retries = max_retries
        self.backoff_base_s = backoff_base_s
        self.backoff_max_s = backoff_max_s
        self._open = opener or urllib.request.urlopen
        self._sleep = sleep
        self.requests_made = 0
        self.retries = 0

    # -- low level ---------------------------------------------------------------

    def get_json(self, path: str, params: dict | None = None):
        url = f"{self.base_url}{path}"
        if params:
            url += "?" + urllib.parse.urlencode({k: v for k, v in params.items() if v is not None})
        req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT, "Accept": "application/json"})
        attempt = 0
        while True:
            attempt += 1
            self.requests_made += 1
            try:
                with self._open(req, timeout=self.timeout_s) as resp:
                    return json.loads(resp.read())
            except urllib.error.HTTPError as e:
                if e.code not in RETRYABLE_STATUS or attempt > self.max_retries:
                    body = e.read()[:500] if hasattr(e, "read") else b""
                    raise CtgovError(f"GET {url} -> HTTP {e.code}: {body!r}") from e
                delay = self._retry_after(e) or self._backoff(attempt)
                log.warning("HTTP %s on %s (attempt %s), sleeping %.1fs", e.code, path, attempt, delay)
            except (urllib.error.URLError, TimeoutError, ConnectionError) as e:
                if attempt > self.max_retries:
                    raise CtgovError(f"GET {url} failed after {attempt} attempts: {e}") from e
                delay = self._backoff(attempt)
                log.warning("Network error on %s (attempt %s): %s; sleeping %.1fs", path, attempt, e, delay)
            except json.JSONDecodeError as e:
                # Truncated body. Treat as transient.
                if attempt > self.max_retries:
                    raise CtgovError(f"GET {url} returned invalid JSON: {e}") from e
                delay = self._backoff(attempt)
                log.warning("Invalid JSON on %s (attempt %s); sleeping %.1fs", path, attempt, delay)
            self.retries += 1
            self._sleep(delay)

    def _backoff(self, attempt: int) -> float:
        return min(self.backoff_max_s, self.backoff_base_s * 2 ** (attempt - 1)) * (0.5 + random.random() / 2)

    @staticmethod
    def _retry_after(err: urllib.error.HTTPError) -> float | None:
        value = err.headers.get("Retry-After") if err.headers else None
        try:
            return float(value) if value else None
        except ValueError:
            return None

    # -- endpoints ---------------------------------------------------------------

    def version(self) -> dict:
        """{'apiVersion': '2.0.5', 'dataTimestamp': '2026-10-09T09:00:05'}"""
        return self.get_json("/version")

    def metadata(self) -> list[dict]:
        return self.get_json("/studies/metadata")

    def enums(self) -> list[dict]:
        return self.get_json("/studies/enums")

    def total_studies(self) -> int:
        return int(self.get_json("/stats/size")["totalStudies"])

    def iter_study_pages(
        self,
        filter_advanced: str | None = None,
        fields: str | None = None,
        ids: list[str] | None = None,
        page_size: int = 1000,
    ) -> Iterator[Page]:
        """Cursor-paginate /studies. countTotal is requested on the first page only."""
        token = None
        number = 0
        while True:
            number += 1
            params = {
                "format": "json",
                "pageSize": page_size,
                "filter.advanced": filter_advanced,
                "filter.ids": ",".join(ids) if ids else None,
                "fields": fields,
                "countTotal": "true" if number == 1 else None,
                "pageToken": token,
            }
            body = self.get_json("/studies", params)
            token = body.get("nextPageToken")
            yield Page(number, body.get("studies", []), body.get("totalCount"), token)
            if not token:
                return


def last_update_filter(since: str, until: str = "MAX") -> str:
    return f"AREA[LastUpdatePostDate]RANGE[{since},{until}]"


def first_post_filter(start: str, end: str) -> str:
    return f"AREA[StudyFirstPostDate]RANGE[{start},{end}]"
