"""Submit, approve and pay a synthetic expense from the Flutter Web dashboard."""
import argparse
import functools
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import threading
from urllib.parse import urlsplit

from playwright.sync_api import sync_playwright

from test_b2b_download_web import GATE, load_env

MARKER = "QA expense 7e33"
CASH = "QA dépenses 7e33"


def open_menu_page(browser, build, server, env, role, home, menu, target):
    context = browser.new_context(ignore_https_errors=True, service_workers="block",
                                  viewport={"width": 920, "height": 950})
    context.route("https://www.gstatic.com/flutter-canvaskit/**", lambda route: route.fulfill(
        path=str(build / "canvaskit/chromium" / urlsplit(route.request.url).path.rsplit("/", 1)[-1])))
    page = context.new_page()
    page.set_default_timeout(20000)
    page.goto(f"http://127.0.0.1:{server.server_port}/")
    page.locator("flt-semantics-placeholder").evaluate("(element) => element.click()")
    page.get_by_role("textbox").first.click()
    page.keyboard.type(env[f"{role}_EMAIL"])
    page.get_by_role("textbox").nth(1).click()
    password = env[f"{role}_PASSWORD"]
    page.keyboard.type(password)
    field = page.locator('input[type=password]:focus')
    if field.input_value() != password:
        field.fill(password)
    page.get_by_role("button", name="Se connecter").click()
    page.wait_for_url("**/#" + home)
    page.get_by_role("button", name=re.compile(re.escape(menu) + r"$")).or_(
        page.get_by_text(menu, exact=True)).last.click()
    page.wait_for_url("**/#" + target)
    return page


def run(result, resume_payment):
    env = load_env(".env.test")
    assert env["SUPABASE_URL"] == GATE
    build = Path("build/web")
    assert GATE.encode() in (build / "main.dart.js").read_bytes()
    handler = functools.partial(SimpleHTTPRequestHandler, directory=build)
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server, sync_playwright() as p:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        browser = p.chromium.launch(executable_path="/usr/bin/chromium", args=["--no-sandbox"])

        if not resume_payment:
            result["phase"] = "admin_login"
            admin = open_menu_page(browser, build, server, env, "ADMIN", "/admin-dashboard", "Dépenses", "/expenses")
            result["phase"] = "create"
            admin.get_by_role("button", name=re.compile("Nouvelle dépense", re.I)).click()
            for label, value in (("Catégorie", "QA"), ("Description", MARKER), ("Montant", "15")):
                admin.get_by_role("textbox", name=re.compile(label)).click()
                if label == "Montant":
                    admin.keyboard.press("1")
                    admin.keyboard.press("5")
                else:
                    admin.keyboard.type(value)
                field = admin.locator("input:focus, textarea:focus")
                if field.input_value() != value:
                    field.fill(value)
                assert field.input_value() == value, f"Unexpected input for {label}"
            with admin.expect_response(lambda response: "/rest/v1/expenses" in response.url
                                       and response.request.method == "POST") as created:
                admin.get_by_role("button", name=re.compile(r"Soumettre la Demande$", re.I)).click()
            assert created.value.ok
            result["create_http"] = created.value.status

            result["phase"] = "approve"
            admin.get_by_role("tab", name=re.compile("En Attente", re.I)).click()
            admin.get_by_text(MARKER).or_(admin.locator(f'[aria-label*="{MARKER}"]')).first.wait_for()
            approve = admin.get_by_role("button", name=re.compile(r"Approuver$"))
            assert approve.count() == 1
            with admin.expect_response(lambda response: "/rest/v1/expenses" in response.url
                                       and response.request.method == "PATCH") as approved:
                approve.click()
            assert approved.value.ok
            result["approve_http"] = approved.value.status

        result["phase"] = "accountant_login"
        accountant = open_menu_page(browser, build, server, env, "COMPTABLE", "/main-dashboard", "Dépenses", "/expenses")
        result["phase"] = "pay"
        accountant.get_by_role("tab", name=re.compile("À Payer", re.I)).click()
        accountant.get_by_text(MARKER).or_(accountant.locator(f'[aria-label*="{MARKER}"]')).first.wait_for()
        pay = accountant.get_by_role("button", name=re.compile(r"Marquer Payé$", re.I))
        assert pay.count() == 1
        pay.click()
        with accountant.expect_response(lambda response: "/rpc/pay_expense_from_account" in response.url) as paid:
            accountant.get_by_text(re.compile(re.escape(CASH))).first.click()
        assert paid.value.ok
        result["pay_http"] = paid.value.status
        result["passed"] = True


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--evidence", required=True, type=Path)
    parser.add_argument("--resume-payment", action="store_true")
    args = parser.parse_args()
    evidence = {"passed": False}
    try:
        run(evidence, args.resume_payment)
    except Exception as error:
        evidence.update(error_kind=type(error).__name__)
        if evidence.get("phase") not in ("admin_login", "accountant_login"):
            evidence["diagnostic"] = str(error).splitlines()[0] if str(error) else ""
    args.evidence.write_text(json.dumps(evidence, indent=2) + "\n")
    raise SystemExit(not evidence["passed"])
