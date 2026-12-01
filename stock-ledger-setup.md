# Stock ledger and order transaction history

## Office UI
- Product name, packing/unit and rate can be maintained.
- Stock balance is not directly editable.
- Office users can record stock inward with quantity, date/time, supplier, bill number and details.
- The history section shows stock movements and order transactions with date filters and CSV export.
- There is **no Opening Stock tab or opening-stock action** in the Office app.

## Initial stock baseline
Opening stock is an initial import from the private workbook, not a recurring Office operation. The opening-stock RPC is restricted to the trusted service-role importer; ordinary authenticated Office accounts cannot execute it. Do not commit stock quantities or rates to this public repository.

The workbook has 138 Stock rows and a separate Rate Catalog. Preserve item names, packing, numeric rates including zero, and blank rates. Do not silently normalize mixed stock quantities such as cartons, sacks, packs, tins, or blank counts into the numeric stock balance until their stock-unit meaning is confirmed.

## Database migration order
1. Back up and review the current Supabase schema.
2. Apply the existing stock ledger and customer/order stock migrations in the documented order.
3. Apply `supabase-order-stock-product-id-fix.sql` after `supabase-customers-stock-migration.sql`; it enriches order lines with product UUIDs and prevents same-name packing variants from being deducted incorrectly.
4. Apply `supabase-order-transaction-history.sql` after the stock ledger and product-ID migration. It secures opening stock access and records order-linked deductions and cancellation returns.
5. Test stock inward, order confirmation/deduction, cancellation/return, date filters, order history and CSV export on a test item before enabling production use.
6. Load the initial workbook quantities once through a trusted service-role importer, then verify every imported product and balance against the workbook.

## Important
The repository changes do not apply SQL to Supabase or write live stock balances. Existing stock movement rows created before order linkage remain unlinked; new order movements will include order number/customer through their order ID.
