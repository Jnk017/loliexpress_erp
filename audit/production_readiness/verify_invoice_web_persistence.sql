-- Run against Gate while the synthetic Chromium fixtures still exist.
WITH summary AS (
  SELECT
    (SELECT count(*) FROM public.invoice_drafts WHERE customer_id='b14ee53b-c2b2-4beb-a829-99c887de0351') AS drafts,
    (SELECT count(*) FROM public.invoice_drafts d JOIN public.user_profiles u ON u.id=d.created_by
      WHERE d.customer_id=i.customer_id AND d.currency='CDF' AND u.role='comptable'
        AND d.payload->'items' @> '[{"productId":"b14ee53b-c2b2-4beb-a829-99c887de0352","quantity":1}]'::jsonb) AS matching_drafts,
    i.total_amount, i.amount_paid, i.payment_status, o.payment_status AS order_payment_status,
    i.currency,
    i.total_amount - i.amount_paid - i.item_amount_credited - i.delivery_fee_credited AS outstanding,
    (SELECT count(*) FROM public.invoice_lines WHERE invoice_id=i.id) AS invoice_lines,
    (SELECT jsonb_object_agg(t.payment_method,t.signed_amount)
      FROM public.payments p JOIN public.operational_treasury_postings t
      ON t.source_id=p.id AND t.source_type='customer_payment' WHERE p.invoice_id=i.id) AS receipts,
    (SELECT count(*) FROM public.payments WHERE invoice_id=i.id) AS payment_count,
    (SELECT current_balance FROM public.cash_registers WHERE id='b14ee53b-c2b2-4beb-a829-99c887de0354') AS cash_balance,
    (SELECT current_balance FROM public.bank_accounts WHERE id='b14ee53b-c2b2-4beb-a829-99c887de0355') AS bank_balance,
    (SELECT current_balance FROM public.bank_accounts WHERE id='b14ee53b-c2b2-4beb-a829-99c887de0356') AS mobile_balance,
    (SELECT count(*) FROM public.cash_movements WHERE cash_register_id='b14ee53b-c2b2-4beb-a829-99c887de0354' AND movement_type='in' AND amount=10) AS cash_credits,
    (SELECT count(*) FROM public.bank_transactions WHERE bank_account_id='b14ee53b-c2b2-4beb-a829-99c887de0355' AND transaction_type='credit' AND amount=5) AS bank_credits,
    (SELECT count(*) FROM public.bank_transactions WHERE bank_account_id='b14ee53b-c2b2-4beb-a829-99c887de0356' AND transaction_type='credit' AND amount=10) AS mobile_credits
  FROM public.invoices i JOIN public.sales_orders o ON o.id=i.order_id
  WHERE o.id='b14ee53b-c2b2-4beb-a829-99c887de0353'
)
SELECT *, drafts=1 AND matching_drafts=1 AND currency='CDF'
  AND total_amount=25 AND amount_paid=25 AND outstanding=0
  AND payment_status='paid' AND order_payment_status='paid' AND invoice_lines=0
  AND payment_count=3 AND receipts='{"cash":10,"bank_transfer":5,"mobile_money":10}'::jsonb
  AND cash_balance=110 AND bank_balance=55 AND mobile_balance=40
  AND cash_credits=1 AND bank_credits=1 AND mobile_credits=1 AS reconciled
FROM summary;
