# Stock ledger setup — review before enabling

This branch adds the first stock-ledger UI and SQL migration for Jai Maa Enterprises.

## Included
- Office-only Stock Ledger page (stock.html).
- Product name, packing/unit and rate editing; the UI does not offer a stock-balance field.
- Stock inward entry with quantity, date/time, supplier/maker, bill number and bill details.
- Stock movement history and a separate order transaction history, both with date-range CSV export.
- SQL RPCs for product detail updates and inward stock. Opening stock is not editable from the Office UI.
- Order stock deductions and cancellation returns recorded against the originating order ID.
- A database guard intended to reject direct stock balance changes from authenticated browser/API clients.

## Important: not yet live
This PR does not run SQL against the production Supabase project, import the Excel workbook, or change the live apps. Merge and database migration require review and deliberate action.

## Workbook handling
Keep the uploaded workbook private; do not commit inventory quantities or rates into this public GitHub Pages repository.

The source workbook has 138 Stock rows and a separate Rate Catalog. Preserve:
- numeric rate 0 as 0;
- blank rate as blank/null;
- original item names and packing;
- duplicate names with different packing as distinct variants.

The current products schema appears to identify products by name and stores a single unit field. Before importing all rows, the schema should be extended to model packing/variant separately and the existing name uniqueness/upsert behavior reviewed. Some stock quantities are text (quantity plus carton/sack/tin wording); these must be reviewed rather than silently converted.

## Deployment sequence
1. Review the stock migrations against the current production schema and take a backup.
2. Confirm order_action is SECURITY DEFINER so the direct-edit guard does not break the existing order confirmation flow.
3. Apply the original stock and customer/order stock migrations in their documented order.
4. Apply `supabase-order-stock-product-id-fix.sql` after `supabase-customers-stock-migration.sql`; it attaches product UUIDs to order lines and avoids stock deductions matching a different same-name packing variant.
5. Test with a non-production/test item: opening stock, inward stock, confirmed order deduction, cancellation/restock, date filtering and CSV.
6. Resolve product variants and mixed-format quantities, then import opening stock from the private workbook through a controlled importer.
7. Verify RLS and roles for office/salesman/customer before deploying.

The Office Operations page only changes customer-catalogue visibility. Stock quantity changes must go through the Stock Ledger.

## Known limitation in this first draft
Outward movements are captured when the existing order workflow decreases products.stock; the trigger currently does not attach the originating order ID. A later refinement should populate order_id directly from the order-action transaction context for complete transaction reporting.
