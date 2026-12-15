"""Verify a transfer and physical count through Flutter Web on Gate."""
import argparse
import functools
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import threading

from playwright.sync_api import sync_playwright

from test_b2b_download_web import GATE, load_env
from test_expense_web import open_menu_page


def verify(evidence):
    env = load_env(".env.test")
    assert env["SUPABASE_URL"] == GATE
    build = Path("build/web")
    assert GATE.encode() in (build / "main.dart.js").read_bytes()
    handler = functools.partial(SimpleHTTPRequestHandler, directory=build)
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server, sync_playwright() as p:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        browser = p.chromium.launch(executable_path="/usr/bin/chromium", args=["--no-sandbox"])
        evidence["phase"] = "login"
        page = open_menu_page(browser, build, server, env, "ADMIN", "/admin-dashboard", "Stock", "/inventory-management")
        for action, warehouse, quantity, rpc in (
            ("Transfert de Stock", "QA origine 1340", "3", "transfer_stock"),
            ("Inventaire Physique", "QA destination 1340", "2", "record_physical_stock_count"),
        ):
            evidence["phase"] = action
            page.get_by_role("button", name=re.compile(r"Actions$")).click()
            page.get_by_role("button", name=re.compile(re.escape(action), re.I)).or_(
                page.get_by_text(action, exact=True)).first.click()
            dialog = page.get_by_role("alertdialog")

            def select(label, option):
                trigger = dialog.get_by_role("button", name=label, exact=True)
                if trigger.count():
                    trigger.click()
                else:
                    dialog.get_by_text(label, exact=True).click()
                page.get_by_role("menu").get_by_role("menuitem", name=re.compile(re.escape(option))).click()

            select("Article et entrepôt", "QA article 1340 · " + warehouse)
            if rpc == "transfer_stock":
                select("Entrepôt de destination", "QA destination 1340")
            dialog.get_by_role("textbox", name=re.compile("Quantité")).click()
            page.keyboard.press(quantity)
            field = page.locator("input:focus")
            if field.input_value() != quantity:
                field.fill(quantity)
            dialog.get_by_role("textbox", name="Motif").click()
            page.keyboard.type("QA Web 1340")
            with page.expect_response(lambda response: "/rpc/" + rpc in response.url) as rpc_result:
                dialog.get_by_role("button", name="Enregistrer").click()
            response = rpc_result.value
            evidence[rpc + "_http"] = response.status
            assert response.ok
        evidence["passed"] = True


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--evidence", type=Path, required=True)
    args = parser.parse_args()
    evidence = {"passed": False}
    try:
        verify(evidence)
    except Exception as error:
        evidence["error_kind"] = type(error).__name__
        if evidence.get("phase") != "login":
            evidence["diagnostic"] = str(error).splitlines()[0] if str(error) else ""
    args.evidence.write_text(json.dumps(evidence, indent=2) + "\n")
    raise SystemExit(not evidence["passed"])
