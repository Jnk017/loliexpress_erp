"""Verify the accountant's draft, issuance and partial collection on Gate fixtures."""
import argparse
import functools
import hashlib
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import subprocess
import threading

from playwright.sync_api import sync_playwright

from test_b2b_download_web import GATE, load_env
from test_expense_web import open_menu_page

CUSTOMER = "001 QA client facture 035"
CUSTOMER_ID = "b14ee53b-c2b2-4beb-a829-99c887de0351"
PRODUCT = "001 QA article facture 035"
ORDER = "QA-FACTURE-035"
PAYMENT_CASES = {
    "cash": ("QA Caisse facture 035", "10"),
    "bank_transfer": ("QA Banque facture 035", "5"),
    "mobile_money": ("QA Mobile facture 035", "10"),
}


def verify(result, phases, payment_method, env_file, gate_fixture):
    env = load_env(env_file)
    target = env["SUPABASE_URL"]
    assert target in (GATE, "http://127.0.0.1:54321")
    assert "issued_pdf" not in phases or target != GATE or gate_fixture
    build = Path("build/web")
    assert target.encode() in (build / "main.dart.js").read_bytes()
    handler = functools.partial(SimpleHTTPRequestHandler, directory=build)
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server, sync_playwright() as p:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        browser = p.chromium.launch(executable_path="/usr/bin/chromium", args=["--no-sandbox"])
        result["phase"] = "login"
        page = open_menu_page(browser, build, server, env, "COMPTABLE", "/main-dashboard",
                              "Factures et encaissements", "/invoice-generation")
        page.set_default_timeout(25000)

        def label(text):
            return page.get_by_role("button", name=re.compile(re.escape(text))).or_(
                page.get_by_text(text, exact=True)).first

        def pick(text):
            page.get_by_text(text).or_(page.locator(f'[aria-label*="{text}"]')).first.click()

        def submit(button, rpc):
            with page.expect_response(lambda response: f"/rpc/{rpc}" in response.url) as completed:
                button.click()
            response = completed.value
            assert response.ok, f"{rpc} HTTP {response.status}"
            return response

        if "draft" in phases or "pdf" in phases:
            result["phase"] = "select_customer"
            label("Sélectionner un client").click()
            result["phase"] = "pick_customer"
            pick(CUSTOMER)
            result["phase"] = "select_product"
            label("Ajouter un produit").click()
            pick(PRODUCT)
            page.get_by_role("alertdialog").get_by_role("button", name="Confirmer").click()
        if "draft" in phases:
            result["phase"] = "draft"
            saved = submit(label("Brouillon"), "save_invoice_draft")
            assert saved.request.post_data_json["p_customer_id"] == CUSTOMER_ID
            assert saved.request.post_data_json["p_draft_id"] is None
            draft_id = saved.json()
            # Ensure Flutter has handled the response and rebound the draft ID.
            page.get_by_text("Brouillon enregistré avec succès").first.wait_for()
            updated = submit(label("Brouillon"), "save_invoice_draft")
            assert updated.request.post_data_json["p_draft_id"] == draft_id
            assert updated.json() == draft_id
            result.update(draft_http=saved.status, draft_update_http=updated.status, same_draft=True)

        if "pdf" in phases:
            result["phase"] = "draft_pdf"
            with page.expect_download() as completed:
                label("Générer PDF").click()
            download = completed.value
            assert download.failure() is None
            path = download.path()
            data = path.read_bytes()
            assert data.startswith(b"%PDF-")
            extracted = subprocess.check_output(["pdftotext", "-layout", str(path), "-"], text=True)
            assert "BROUILLON" in extracted
            assert CUSTOMER in extracted and PRODUCT in extracted
            rows = [line for line in extracted.splitlines() if PRODUCT in line]
            assert len(rows) == 1 and re.search(r"\b1\b.*25[,.]00.*25[,.]00", rows[0]), rows
            assert re.search(r"Total\s*:\s*25[,.]00 CDF", extracted, re.I)
            result.update(pdf_bytes=len(data), pdf_sha256=hashlib.sha256(data).hexdigest(),
                          draft_pdf_text_verified=True)

        if any(phase in phases for phase in ("issue", "issued_pdf", "payment")):
            page.mouse.move(700, 500)
            page.mouse.wheel(0, 820)

        if "issue" in phases or "issued_pdf" in phases:
            result["phase"] = "issue"
            label("Émettre depuis une commande").click()
            pick(ORDER)
            issued = submit(page.get_by_role("alertdialog").get_by_role("button", name="Émettre la facture"),
                            "issue_order_invoice")
            result["issue_http"] = issued.status
            result["invoice_number"] = issued.json()["invoice_number"]
            issued_dialog = page.get_by_role("alertdialog")
            if "issued_pdf" in phases:
                result["phase"] = "issued_pdf"
                with page.expect_download() as downloaded, page.expect_response(
                    lambda response: "/rest/v1/invoice_lines?" in response.url
                ) as lines:
                    issued_dialog.get_by_role("button", name="PDF", exact=True).click()
                response = lines.value
                assert response.ok
                row, = response.json()
                assert row["original_qty"] == 2
                assert float(row["net_unit_price"]) == 20
                assert float(row["net_line_total"]) == 40
                download = downloaded.value
                assert download.failure() is None
                path = download.path()
                data = path.read_bytes()
                assert data.startswith(b"%PDF-")
                extracted = subprocess.check_output(["pdftotext", "-layout", str(path), "-"], text=True)
                assert result["invoice_number"] in extracted and CUSTOMER in extracted
                assert "BROUILLON" not in extracted
                product_row, = [line for line in extracted.splitlines() if PRODUCT in line]
                assert re.search(r"\b2\b.*20[,.]00.*40[,.]00", product_row), product_row
                assert re.search(r"Total\s*:\s*40[,.]00 CDF", extracted, re.I)
                result.update(invoice_lines_http=response.status, pdf_bytes=len(data),
                              pdf_sha256=hashlib.sha256(data).hexdigest(), issued_pdf_text_verified=True)
            else:
                issued_dialog.get_by_role("button", name="Fermer").click()

        if "payment" in phases:
            result["phase"] = "payment"
            label("Encaisser une facture").click()
            pick(result["invoice_number"])
            account, amount = PAYMENT_CASES[payment_method]
            pick(account)
            dialog = page.get_by_role("alertdialog")
            dialog.get_by_role("textbox", name=re.compile("Montant")).click()
            for digit in amount:
                page.keyboard.press(digit)
            field = page.locator("input:focus")
            if field.input_value() != amount:
                field.fill(amount)
            dialog.get_by_role("textbox", name="Référence du paiement").click()
            page.keyboard.type(f"qa-facture-035-{payment_method}")
            paid = submit(dialog.get_by_role("button", name="Enregistrer le paiement"), "receive_invoice_payment")
            assert paid.request.post_data_json["p_method"] == payment_method
            result.update(payment_http=paid.status, payment_method=payment_method)

        result["passed"] = True


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--evidence", type=Path, required=True)
    parser.add_argument("--phases", nargs="+", choices=("draft", "pdf", "issue", "issued_pdf", "payment"),
                        default=["draft", "issue", "payment"])
    parser.add_argument("--env-file", default=".env.test")
    parser.add_argument("--gate-fixture", action="store_true",
                        help="Use the explicitly authorised synthetic fixture on Gate")
    parser.add_argument("--invoice-number")
    parser.add_argument("--payment-method", choices=PAYMENT_CASES, default="cash")
    args = parser.parse_args()
    if "payment" in args.phases and not {"issue", "issued_pdf"}.intersection(args.phases) and not args.invoice_number:
        parser.error("--invoice-number is required when only resuming payment")
    result = {"passed": False, "sha": subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()}
    if args.invoice_number:
        result["invoice_number"] = args.invoice_number
    try:
        verify(result, args.phases, args.payment_method, args.env_file, args.gate_fixture)
    except Exception as error:
        result["error_kind"] = type(error).__name__
        if result.get("phase") != "login" and str(error):
            result["diagnostic"] = str(error).splitlines()[0]
    args.evidence.write_text(json.dumps(result, indent=2) + "\n")
    raise SystemExit(not result["passed"])
