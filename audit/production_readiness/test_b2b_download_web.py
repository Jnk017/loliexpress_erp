"""Verify two pre-provisioned delivery attachment fixtures through Flutter Web."""
import argparse
import base64
import functools
import hashlib
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import subprocess
import threading
from urllib.parse import urlsplit
from urllib.request import Request, urlopen

from playwright.sync_api import sync_playwright

GATE = "https://muzbwqxvamcbfiuehxro.supabase.co"
BUCKET = "/storage/v1/object/erp-documents"
PNG = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMBAAZ/jC0AAAAASUVORK5CYII=")


def load_env(path):
    return dict(line.split("=", 1) for line in Path(path).read_text().splitlines()
                if "=" in line and not line.startswith("#"))


def fixture_path(tag):
    return f"gate-qa-doc-033/{tag}.png"


def fixture_bytes(tag):
    return PNG + tag.encode("ascii")


def storage_fixtures(operation):
    env = load_env("cloud.env")
    assert env["CLOUD_SUPABASE_URL"] == GATE
    key = env["CLOUD_SUPABASE_SERVICE_ROLE_KEY"]
    headers = {"Authorization": "Bearer " + key, "apikey": key, "Content-Type": "application/json"}
    for tag in "AB":
        if operation == "upload":
            request = Request(GATE + BUCKET + "/" + fixture_path(tag), fixture_bytes(tag),
                              {**headers, "Content-Type": "image/png", "x-upsert": "true"}, method="POST")
        else:
            request = Request(GATE + BUCKET, json.dumps({"prefixes": [fixture_path(tag)]}).encode(),
                              headers, method="DELETE")
        with urlopen(request, timeout=20) as response:
            assert response.status in (200, 201)


def verify_downloads():
    accounts = load_env(".env.test")
    assert accounts["SUPABASE_URL"] == GATE
    build = Path("build/web")
    assert GATE.encode() in (build / "main.dart.js").read_bytes()
    handler = functools.partial(SimpleHTTPRequestHandler, directory=build)
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server, sync_playwright() as p:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        browser = p.chromium.launch(executable_path="/usr/bin/chromium", args=["--no-sandbox"])
        results = []
        for tag, other in (("A", "B"), ("B", "A")):
            result = {"account": tag, "passed": False, "phase": "login"}
            context = browser.new_context(ignore_https_errors=True, accept_downloads=True,
                                          service_workers="block", viewport={"width": 920, "height": 950})
            context.route("https://www.gstatic.com/flutter-canvaskit/**", lambda route: route.fulfill(
                path=str(build / "canvaskit/chromium" / urlsplit(route.request.url).path.rsplit("/", 1)[-1])))
            page = context.new_page()
            page.set_default_timeout(25000)
            try:
                page.goto(f"http://127.0.0.1:{server.server_port}/")
                page.locator("flt-semantics-placeholder").evaluate("(element) => element.click()")
                page.get_by_role("textbox").first.click()
                page.keyboard.type(accounts[f"CLIENT_{tag}_EMAIL"])
                page.get_by_role("textbox").nth(1).click()
                password = accounts[f"CLIENT_{tag}_PASSWORD"]
                page.keyboard.type(password)
                field = page.locator('input[type=password]:focus')
                if field.input_value() != password:
                    field.fill(password)
                page.get_by_role("button", name="Se connecter").click()
                page.wait_for_url("**/#/customer-portal")
                result["phase"] = "documents"
                with page.expect_response(lambda response: "/rest/v1/document_attachments" in response.url) as metadata:
                    page.get_by_role("tab", name=re.compile("Documents")).click()
                response = metadata.value
                assert response.ok
                filenames = {entry["file_name"] for entry in response.json()}
                own_name = f"qa-doc-033-{tag}.png"
                assert own_name in filenames and f"qa-doc-033-{other}.png" not in filenames
                result["metadata_http"] = response.status
                result["foreign_metadata_hidden"] = True
                result["phase"] = "download"
                page.get_by_text(own_name, exact=True).or_(page.locator(f'[aria-label*="{own_name}"]')).first.wait_for()
                button = page.get_by_role("button", name=re.compile(r"Télécharger$"))
                assert button.count() == 1, "The fixture must be the only downloadable document"
                with page.expect_download() as downloaded, page.expect_response(
                    lambda response: urlsplit(response.url).path.endswith("/" + fixture_path(tag))
                    and "/storage/v1/" in response.url
                ) as fetched:
                    button.click()
                download = downloaded.value
                assert fetched.value.ok and download.failure() is None
                assert download.suggested_filename == own_name
                data = download.path().read_bytes()
                assert data == fixture_bytes(tag)
                result.update(passed=True, storage_http=fetched.value.status, sha256=hashlib.sha256(data).hexdigest())
            except Exception as error:
                result["error_kind"] = type(error).__name__
                if not isinstance(error, AssertionError) and result["phase"] != "login":
                    result["diagnostic"] = str(error).splitlines()[0]
            finally:
                context.close()
                results.append(result)
        return results


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=("upload", "verify", "cleanup"))
    parser.add_argument("--evidence", type=Path)
    args = parser.parse_args()
    if args.operation != "verify":
        storage_fixtures(args.operation)
    else:
        if args.evidence is None:
            parser.error("--evidence is required for verification")
        results = verify_downloads()
        evidence = {"sha": subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip(),
                    "environment": "Gate", "results": results}
        args.evidence.write_text(json.dumps(evidence, indent=2) + "\n")
        raise SystemExit(not all(result["passed"] for result in results))
