# Legacy inventory unknown-cost reconciliation

> **Status note:** This document contains historical findings. Verify the
> current database state before applying any migration.

This is a design and operator workflow for STAGING review. It does not apply
changes and must not convert an unknown cost to zero.

## Detection

After the additive migration, identify affected balances with:

```sql
SELECT
  b.product_id,
  p.part,
  p.description,
  b.qty,
  b.avg_cost,
  b.cost_status
FROM public.inventory_condition_balances AS b
JOIN public.products AS p ON p.id = b.product_id
WHERE b.condition = 'legacy_unclassified'
  AND b.qty > 0
  AND b.cost_status IN ('unknown', 'mixed')
ORDER BY p.part, b.product_id;
```

Reconcile against the preserved `inventory` row and the complete
`stock_movements` history. Do not infer a cost from the product selling price,
repair expense, current catalog price, or an unknown historical zero.

## Allowed outcomes

### A. Keep valuation unknown

This is the default when historical evidence is insufficient.

- Preserve the quantity unchanged.
- Preserve `avg_cost` as `NULL` in the condition balance.
- Preserve `cost_status = 'unknown'` or `mixed`.
- Permit reporting and controlled issue behavior only as separately approved.
- Keep new legacy receipts blocked until a verified basis is established.

### B. Establish a verified basis from evidence

Only an owner or explicitly authorized inventory administrator may do this.
Evidence must be retained, such as a supplier invoice, receiving record, or
audited opening-balance document.

The operation must:

1. Lock the product's legacy balance.
2. Confirm the quantity has not changed since review.
3. Record the evidence reference, prior status, new verified unit cost,
   actor, and timestamp in an append-only reconciliation record.
4. Update only the legacy condition valuation fields:
   - `avg_cost = verified value`
   - `cost_status = 'verified'`
5. Leave `inventory.qty`, all historical `stock_movements`, and quantities
   unchanged.
6. Make subsequent verified receipts use normal weighted-average costing.

The reconciliation must not create a fake receipt, issue, adjustment, or
historical movement. A valuation-only event needs its own audit table because
`inventory_condition_movements.delta` is intentionally nonzero.

## Recommended additive implementation

Before deploying into an environment containing affected stock, add an
admin-only, approved-account RPC backed by an append-only table such as:

```text
inventory_cost_reconciliations
  id
  product_id
  condition
  previous_avg_cost
  previous_cost_status
  reconciled_avg_cost
  evidence_reference
  notes
  actor
  created_at
```

Required safeguards:

- `condition = 'legacy_unclassified'`.
- Positive, finite verified cost.
- Owner/admin role and approved account.
- `SECURITY DEFINER`, `SET search_path = ''`, postgres ownership.
- Row lock on the condition balance.
- Recheck of the expected prior status/value.
- No quantity change.
- No direct table grants.
- Idempotency key or a uniqueness rule for the same evidence event.
- Immutable reconciliation records.

Do not add this workflow by weakening the existing receipt block or by
changing unknown values to `0.00`.

## Approval decision

The current migration can proceed only when one of these is explicitly
approved:

1. STAGING contains no affected legacy balances, as currently reported; or
2. The reconciliation RPC/table is added and reviewed; or
3. The database owner accepts that affected legacy receipts remain blocked
   until a later approved reconciliation release.

