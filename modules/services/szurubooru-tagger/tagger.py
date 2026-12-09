#!/usr/bin/env python3
"""szurubooru auto-tagger: vision-LLM tagging for a szurubooru image board.

Modes:
  serve       run the webhook server (point szurubooru's `webhooks` config at it)
  backfill    tag existing posts, paging through the API
              (extra args: --dry-run, --limit N)

Secrets (supplied via systemd LoadCredential, read from $CREDENTIALS_DIRECTORY;
falls back to /etc/nixos paths for manual testing as root):
  prompt  -- tagging prompt template. Must contain the placeholders
             {{VOCABULARY}}    existing tag names, one per line
             {{EXISTING_TAGS}} comma-separated tags already on the post
             and must instruct the model to answer with a JSON object:
             {"tags": ["name", ...], "safety": "safe"|"sketchy"|"unsafe"}
  token   -- szurubooru credentials for the dedicated tagger account,
             one line: <username>:<user-token>

Environment (set by the systemd unit):
  TAGGER_BASE_URL     szurubooru server base (e.g. http://127.0.0.1:8000).
                      NOTE: the server mounts its routes at the ROOT (the
                      /api prefix is only added by the client/proxy layer,
                      which strips it before forwarding), so this must be
                      the bare server address — no /api suffix.
  TAGGER_LLM_URL      OpenAI-compatible base (e.g. http://host:5001); the
                      client POSTs to <TAGGER_LLM_URL>/v1/chat/completions
  TAGGER_MODEL        model id (e.g. "GlisteningGem Dense")
  TAGGER_DATA_DIR     local szurubooru data directory (images are read from
                      disk, so no HTTP auth is needed for them)
  TAGGER_HOST/PORT    webhook listener bind (serve mode)
  TAGGER_DELAY        seconds to sleep between backfill items
  TAGGER_LLM_TIMEOUT  per-LLM-call timeout in seconds
  TAGGER_MAX_TOKENS   max completion tokens per LLM call (default 8192).
                      Keep this generous for reasoning models: their
                      chain-of-thought counts against the same budget,
                      and a small cap cuts them off mid-thought so the
                      actual answer (content) arrives empty.
  TAGGER_VOCAB_LIMIT  max tag names put into {{VOCABULARY}} (default 1000)
  TAGGER_VOCAB_TTL    seconds before the tag vocabulary is refetched from
                      the API (default 3600) — new tags created in the
                      meantime are picked up without a restart
  TAGGER_VOCAB_GROUPS comma-separated tag group names to restrict the
                      vocabulary to (default: empty = all groups). One
                      filtered query per group, results merged.
  TAGGER_VOCAB_DESCRIPTIONS   1/0: include each tag's most-used description
                      (HTML-stripped) in {{VOCABULARY}} as "name: description"
  TAGGER_VOCAB_DESCRIPTION_LIMIT  max chars per description (0 = no limit)
"""

import base64
import html
import io
import json
import os
import re
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def log(msg):
    print("[szuru-tagger] " + msg, file=sys.stderr, flush=True)


class Config:
    def __init__(self):
        e = os.environ
        self.base_url = e["TAGGER_BASE_URL"].rstrip("/")
        self.llm_url = e["TAGGER_LLM_URL"].rstrip("/")
        self.model = e["TAGGER_MODEL"]
        self.data_dir = e["TAGGER_DATA_DIR"]
        self.llm_timeout = int(e.get("TAGGER_LLM_TIMEOUT", "600"))
        self.max_tokens = int(e.get("TAGGER_MAX_TOKENS", "8192"))
        self.delay = float(e.get("TAGGER_DELAY", "5"))
        self.host = e.get("TAGGER_HOST", "127.0.0.1")
        self.port = int(e.get("TAGGER_PORT", "8917"))
        self.vocab_limit = int(e.get("TAGGER_VOCAB_LIMIT", "1000"))
        self.vocab_ttl = int(e.get("TAGGER_VOCAB_TTL", "3600"))
        # Optional tag-group filter: comma-separated group names; empty = all.
        self.vocab_groups = [
            g.strip() for g in e.get("TAGGER_VOCAB_GROUPS", "").split(",") if g.strip()
        ]
        self.vocab_descriptions = e.get("TAGGER_VOCAB_DESCRIPTIONS", "0") == "1"
        self.vocab_description_limit = int(
            e.get("TAGGER_VOCAB_DESCRIPTION_LIMIT", "0")
        )

        creds = os.environ.get("CREDENTIALS_DIRECTORY")
        if creds:
            with open(os.path.join(creds, "prompt")) as f:
                self.prompt = f.read()
            with open(os.path.join(creds, "token")) as f:
                self.token_line = f.read().strip()
        else:
            with open("/etc/nixos/szurubooru-tagger-prompt") as f:
                self.prompt = f.read()
            with open("/etc/nixos/szurubooru-tagger-token") as f:
                self.token_line = f.read().strip()

        if ":" not in self.token_line:
            raise SystemExit(
                "token file must contain one line: <username>:<user-token>"
            )
        self.szuru_user, self.szuru_token = self.token_line.split(":", 1)


class HttpError(Exception):
    def __init__(self, status, body):
        self.status = status
        self.body = body.decode("utf-8", "replace")[:500]
        super().__init__("HTTP %s: %s" % (status, self.body))


def http(method, url, headers=None, data=None, timeout=60):
    req = urllib.request.Request(
        url, data=data, headers=headers or {}, method=method
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return resp.read()
    except urllib.error.HTTPError as e:
        raise HttpError(e.code, e.read()) from None


def first_tag_name(t):
    """Tag entries may be plain names or objects, depending on the API
    serialization option; normalize to the first name."""
    if isinstance(t, str):
        return t
    names = t.get("names") or []
    if names:
        n = names[0]
        return n["name"] if isinstance(n, dict) else n
    return t.get("first") or ""


def strip_html(s):
    """szurubooru descriptions are HTML; reduce to plain text for the prompt."""
    s = re.sub(r"<[^>]+>", " ", s or "")
    s = html.unescape(s)
    return re.sub(r"\s+", " ", s).strip()


class Szuru:
    def __init__(self, cfg):
        self.cfg = cfg
        self._vocabulary = None
        self._vocab_at = 0.0

    def _headers(self):
        # szurubooru "token" auth: Authorization: Token base64(user:token)
        raw = base64.b64encode(
            ("%s:%s" % (self.cfg.szuru_user, self.cfg.szuru_token)).encode()
        ).decode()
        return {"Authorization": "Token " + raw, "Accept": "application/json"}

    def _request(self, method, path, params=None):
        url = self.cfg.base_url + path
        if params:
            url += "?" + urllib.parse.urlencode(params)
        body = http(method, url, self._headers(), timeout=120)
        return json.loads(body)

    def get(self, path, params=None):
        return self._request("GET", path, params)

    def put(self, path, params=None):
        return self._request("PUT", path, params)

    def _collect_tags(self, extra_params):
        """Page through /tags/ with the given query params; return the
        list of raw tag objects."""
        tags = []
        offset = 0
        while True:
            params = {"count": 1000, "offset": offset}
            params.update(extra_params)
            data = self.get("/tags/", params)
            results = data.get("results", [])
            tags.extend(results)
            offset += len(results)
            if offset >= data.get("total", 0) or not results:
                break
        return tags

    def vocabulary(self):
        """Tag vocabulary, most-used-first. Fetched live from the API and
        cached for TAGGER_VOCAB_TTL seconds, so tags created by the user
        between refreshes are picked up automatically (the webhook service
        runs persistently and must not pin a stale list).

        With TAGGER_VOCAB_GROUPS set, one filtered query per group is run
        and the results merged (a tag present in several groups is kept
        once, with its highest usage count). Entries are plain names, or
        "name: description" when TAGGER_VOCAB_DESCRIPTIONS=1."""
        now = time.time()
        if self._vocabulary is not None and now - self._vocab_at < self.cfg.vocab_ttl:
            return self._vocabulary
        if self.cfg.vocab_groups:
            tags = []
            for group in self.cfg.vocab_groups:
                # szurubooru calls tag groups "categories" in the API; the
                # search filter is "category" (unknown params are silently
                # ignored, so a wrong name returns the UNfiltered list).
                tags.extend(self._collect_tags({"category": group}))
        else:
            tags = self._collect_tags({})
        by_name = {}
        by_desc = {}
        for t in tags:
            usages = t.get("usages", 0)
            # One description per tag (HTML), if set.
            desc = t.get("description") or ""
            for n in t.get("names", []):
                name = (n["name"] if isinstance(n, dict) else n).lower()
                if not name:
                    continue
                if usages > by_name.get(name, 0):
                    by_name[name] = usages
                    if desc:
                        plain = strip_html(desc)
                        limit = self.cfg.vocab_description_limit
                        if limit and len(plain) > limit:
                            plain = plain[: limit - 1].rstrip() + "…"
                        by_desc[name] = plain
                    elif name in by_desc:
                        del by_desc[name]
        ranked = sorted(by_name.items(), key=lambda kv: (-kv[1], kv[0]))
        entries = []
        for name, _ in ranked[: self.cfg.vocab_limit]:
            if self.cfg.vocab_descriptions and name in by_desc:
                entries.append("%s: %s" % (name, by_desc[name]))
            else:
                entries.append(name)
        self._vocabulary = entries
        self._vocab_at = now
        scope = " (group(s): %s)" % ", ".join(self.cfg.vocab_groups) if self.cfg.vocab_groups else ""
        log(
            "vocabulary refreshed: %d tags total, %d in prompt%s"
            % (len(by_name), len(entries), scope)
        )
        return self._vocabulary

    def _load_image(self, content_url):
        """Map the post's contentUrl back onto the local data dir."""
        m = re.search(r"/data/(.+)$", content_url or "")
        if not m:
            return None, None
        path = os.path.join(self.cfg.data_dir, m.group(1))
        if not os.path.isfile(path):
            return None, None
        with open(path, "rb") as f:
            data = f.read()
        ext = os.path.splitext(path)[1].lower()
        mime = {
            ".jpg": "image/jpeg",
            ".jpeg": "image/jpeg",
            ".png": "image/png",
            ".webp": "image/webp",
            ".gif": "image/gif",
        }.get(ext)
        if mime is None:
            return None, None  # videos etc.: not tagged for now
        return _resize(data), mime

    def tag_post(self, post_id, dry_run=False, wait=False):
        # szurubooru dispatches the "created" webhook INSIDE the upload
        # request, before the transaction is committed, so the new post is
        # not visible via the API for a short moment. In webhook mode,
        # retry briefly on 404; in backfill mode a 404 means the post was
        # really deleted, so fail fast.
        post = None
        attempts = 10 if wait else 1
        for attempt in range(attempts):
            try:
                post = self.get("/post/%s/" % post_id)
                break
            except HttpError as e:
                if e.status != 404 or attempt + 1 >= attempts:
                    raise
                time.sleep(2)
        existing = [
            n for n in (first_tag_name(t) for t in post.get("tags", [])) if n
        ]
        image, mime = self._load_image(post.get("contentUrl"))
        if image is None:
            log(
                "post %s: no usable local image for %r, skipping"
                % (post_id, post.get("contentUrl"))
            )
            return False

        prompt = (
            self.cfg.prompt.replace(
                "{{VOCABULARY}}", "\n".join(self.vocabulary()) or "(none yet)"
            )
            .replace(
                "{{EXISTING_TAGS}}", ", ".join(existing) or "(none yet)"
            )
        )
        suggested, safety = call_llm(self.cfg, prompt, image, mime)
        merged = list(dict.fromkeys(existing + suggested))
        safety_ok = safety in ("safe", "sketchy", "unsafe")
        safety_changed = safety_ok and safety != post.get("safety")
        if merged == existing and not safety_changed:
            log("post %s: no changes" % post_id)
            return False
        if dry_run:
            log(
                "post %s [dry-run]: tags=%s safety=%s"
                % (post_id, merged, safety if safety_ok else post.get("safety"))
            )
            return True
        params = {"tags": ",".join(merged), "version": post["version"]}
        if safety_changed:
            params["safety"] = safety
        self.put("/post/%s/" % post_id, params)
        log(
            "post %s: tagged %s (safety: %s -> %s)"
            % (
                post_id,
                merged,
                post.get("safety"),
                params.get("safety", post.get("safety")),
            )
        )
        return True


def _resize(data, max_dim=1280):
    """Downscale large images before base64-ing them for the LLM. Pillow is
    optional; without it the original bytes are passed through."""
    try:
        from PIL import Image
    except ImportError:
        return data
    try:
        img = Image.open(io.BytesIO(data))
        if max(img.size) > max_dim:
            img.thumbnail((max_dim, max_dim))
        if img.mode not in ("RGB", "L"):
            img = img.convert("RGB")
        buf = io.BytesIO()
        img.save(buf, format="JPEG", quality=85)
        return buf.getvalue()
    except Exception:
        return data


def call_llm(cfg, prompt, image, mime):
    payload = {
        "model": cfg.model,
        "messages": [
            {
                "role": "user",
                "content": [
                    {"type": "text", "text": prompt},
                    {
                        "type": "image_url",
                        "image_url": {
                            "url": "data:%s;base64,%s"
                            % (mime, base64.b64encode(image).decode())
                        },
                    },
                ],
            }
        ],
        "temperature": 0.2,
        "max_tokens": cfg.max_tokens,
    }
    body = http(
        "POST",
        cfg.llm_url + "/v1/chat/completions",
        {"Content-Type": "application/json"},
        json.dumps(payload).encode(),
        timeout=cfg.llm_timeout,
    )
    message = json.loads(body)["choices"][0]["message"]
    content = message.get("content")
    if not content:
        # Reasoning models (e.g. Qwen3, DeepSeek-R1) may put everything in
        # a chain-of-thought field and leave `content` empty, either
        # because the answer got buried after long reasoning or the cap
        # cut the call short. Fall back to the reasoning text so the JSON
        # extractor can still find the object.
        for key in ("reasoning_content", "reasoning"):
            alt = message.get(key)
            if alt:
                log(
                    "LLM returned empty content; using %r fallback (%d chars)"
                    % (key, len(alt))
                )
                content = alt
                break
    if not content:
        log("LLM response had no content or reasoning: %r" % message)
        return [], None
    return parse_llm_json(content)


def parse_llm_json(content):
    """Tolerant extraction of {"tags": [...], "safety": ...} from the model
    reply: strips code fences, takes the outermost JSON object."""
    tags, safety = [], None
    m = re.search(r"```(?:json)?\s*(.*?)```", content, re.S)
    if m:
        content = m.group(1)
    start, end = content.find("{"), content.rfind("}")
    if start == -1 or end <= start:
        log("no JSON object in LLM response: %r" % content[:200])
        return tags, safety
    try:
        obj = json.loads(content[start : end + 1])
    except json.JSONDecodeError as e:
        log("failed to parse LLM JSON (%s): %r" % (e, content[:200]))
        return tags, safety
    raw = obj.get("tags", [])
    if isinstance(raw, list):
        tags = [str(t).strip().lower() for t in raw if str(t).strip()]
    s = obj.get("safety")
    if s in ("safe", "sketchy", "unsafe"):
        safety = s
    return tags, safety


class WebhookHandler(BaseHTTPRequestHandler):
    cfg = None  # set by serve()
    szuru = None
    lock = None

    def do_POST(self):
        if self.path.rstrip("/") != "/webhook":
            self.send_response(404)
            self.end_headers()
            return
        try:
            length = int(self.headers.get("Content-Length", 0))
            snap = json.loads(self.rfile.read(length))
        except Exception:
            snap = {}
        # Always 200 fast: szurubooru fires webhooks from its request
        # handling, so never block or fail it on our side.
        self.send_response(200)
        self.end_headers()
        # szurubooru snapshot payload: {"operation": "created"|"modified"|
        # "deleted"|"merged", "type": "post"|"tag"|..., "id": <pk as str>,
        # "user": ..., "data": ..., "time": ...}. We only want new posts
        # (tag-creation snapshots for the same upload are ignored).
        if snap.get("type") != "post" or snap.get("operation") != "created":
            log(
                "ignoring snapshot: type=%r operation=%r"
                % (snap.get("type"), snap.get("operation"))
            )
            return
        post_id = snap.get("id")

        def work():
            with self.lock:
                try:
                    # wait=True: the post may not be committed yet when the
                    # snapshot arrives (see tag_post).
                    self.szuru.tag_post(post_id, wait=True)
                except Exception as e:
                    log("post %s: %s" % (post_id, e))

        threading.Thread(target=work, daemon=True).start()

    def log_message(self, *args):
        pass  # silence per-request stderr noise; we log our own


def serve(cfg, szuru):
    WebhookHandler.cfg = cfg
    WebhookHandler.szuru = szuru
    WebhookHandler.lock = threading.Lock()
    server = ThreadingHTTPServer((cfg.host, cfg.port), WebhookHandler)
    log("webhook listening on http://%s:%s/webhook" % (cfg.host, cfg.port))
    server.serve_forever()


def backfill(cfg, szuru, args):
    dry_run = "--dry-run" in args
    limit = None
    if "--limit" in args:
        limit = int(args[args.index("--limit") + 1])
    offset = 0
    tagged = 0
    while True:
        page = szuru.get("/posts/", {"count": 100, "offset": offset})
        results = page.get("results", [])
        if not results:
            break
        for post in results:
            if limit is not None and tagged >= limit:
                return
            pid = post["id"]
            try:
                if szuru.tag_post(pid, dry_run=dry_run):
                    tagged += 1
            except Exception as e:
                log("post %s: %s" % (pid, e))
            if cfg.delay > 0:
                time.sleep(cfg.delay)
        offset += len(results)
        if offset >= page.get("total", 0):
            break
    log("backfill complete: %d posts changed" % tagged)


def main():
    cfg = Config()
    szuru = Szuru(cfg)
    if len(sys.argv) > 1 and sys.argv[1] == "backfill":
        backfill(cfg, szuru, sys.argv[2:])
    else:
        serve(cfg, szuru)


if __name__ == "__main__":
    main()
