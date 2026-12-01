-- Jai Maa Enterprises: stock ledger foundation
-- Run in Supabase SQL Editor after reviewing. This does not import the workbook automatically.

alter table public.products alter column rate drop not null;

create table if not exists public.stock_movements (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id) on delete restrict,
  movement_type text not null check (movement_type in ('opening','inward','outward','return')),
  quantity numeric(14,3) not null check (quantity > 0),
  occurred_at timestamptz not null default now(),
  supplier text,
  bill_number text,
  bill_details text,
  order_id uuid,
  notes text,
  created_by uuid references auth.users(id),
  created_at timestamptz not null default now()
);

create index if not exists stock_movements_product_date_idx
  on public.stock_movements(product_id, occurred_at desc);
create index if not exists stock_movements_date_idx
  on public.stock_movements(occurred_at desc);

alter table public.stock_movements enable row level security;

drop policy if exists "Office can read stock movements" on public.stock_movements;
create policy "Office can read stock movements"
on public.stock_movements for select to authenticated
using (exists (
  select 1 from public.profiles p
  where p.id = auth.uid() and p.role = 'office' and p.active = true
));

-- Product name/unit/rate may be edited. This function never accepts stock quantity.
create or replace function public.stock_save_product(
  p_id uuid,
  p_name text,
  p_unit text,
  p_rate numeric
) returns public.products
language plpgsql security definer
set search_path = public
as $$
declare
  v_role text;
  v_row public.products;
begin
  select role into v_role from public.profiles
  where id = auth.uid() and active = true;
  if v_role <> 'office' then raise exception 'not_allowed'; end if;
  if nullif(trim(p_name), '') is null then raise exception 'name_required'; end if;
  if p_rate is not null and p_rate < 0 then raise exception 'bad_rate'; end if;

  if p_id is null then
    insert into public.products(name, unit, rate, stock)
    values(trim(p_name), nullif(trim(p_unit), ''), p_rate, 0)
    returning * into v_row;
  else
    update public.products
    set name = trim(p_name),
        unit = nullif(trim(p_unit), ''),
        rate = p_rate
    where id = p_id
    returning * into v_row;
    if not found then raise exception 'product_not_found'; end if;
  end if;
  return v_row;
end;
$$;

create or replace function public.stock_inward(
  p_product_id uuid,
  p_quantity numeric,
  p_occurred_at timestamptz,
  p_supplier text,
  p_bill_number text,
  p_bill_details text,
  p_notes text default null
) returns public.stock_movements
language plpgsql security definer
set search_path = public
as $$
declare
  v_role text;
  v_product public.products;
  v_movement public.stock_movements;
begin
  select role into v_role from public.profiles
  where id = auth.uid() and active = true;
  if v_role <> 'office' then raise exception 'not_allowed'; end if;
  if p_quantity is null or p_quantity <= 0 then raise exception 'bad_quantity'; end if;

  select * into v_product from public.products
  where id = p_product_id for update;
  if not found then raise exception 'product_not_found'; end if;

  update public.products
  set stock = coalesce(stock, 0) + p_quantity
  where id = p_product_id;

  insert into public.stock_movements(
    product_id, movement_type, quantity, occurred_at,
    supplier, bill_number, bill_details, notes, created_by
  ) values (
    p_product_id, 'inward', p_quantity, coalesce(p_occurred_at, now()),
    nullif(trim(p_supplier), ''), nullif(trim(p_bill_number), ''),
    nullif(trim(p_bill_details), ''), nullif(trim(p_notes), ''), auth.uid()
  ) returning * into v_movement;

  return v_movement;
end;
$$;

revoke all on function public.stock_save_product(uuid,text,text,numeric) from public;
revoke all on function public.stock_inward(uuid,numeric,timestamptz,text,text,text,text) from public;
grant execute on function public.stock_save_product(uuid,text,text,numeric) to authenticated;
grant execute on function public.stock_inward(uuid,numeric,timestamptz,text,text,text,text) to authenticated;
grant select on public.stock_movements to authenticated;


-- One-time opening stock set-up. Call only after the product is created/imported.
-- It refuses to overwrite a non-zero balance or an existing movement history.
create or replace function public.stock_set_opening(
  p_product_id uuid,
  p_quantity numeric,
  p_occurred_at timestamptz default now(),
  p_notes text default 'Opening stock import'
) returns public.stock_movements
language plpgsql security definer
set search_path = public
as $$
declare
  v_role text;
  v_product public.products;
  v_movement public.stock_movements;
begin
  select role into v_role from public.profiles
  where id = auth.uid() and active = true;
  if coalesce(auth.role(),'') <> 'service_role' and session_user not in ('postgres','supabase_admin') and v_role <> 'office' then raise exception 'not_allowed'; end if;
  if p_quantity is null or p_quantity < 0 then raise exception 'bad_quantity'; end if;
  select * into v_product from public.products where id=p_product_id for update;
  if not found then raise exception 'product_not_found'; end if;
  if coalesce(v_product.stock,0) <> 0 or exists (
    select 1 from public.stock_movements where product_id=p_product_id
  ) then raise exception 'opening_stock_already_set'; end if;
  if p_quantity=0 then return null; end if;
  update public.products set stock=p_quantity where id=p_product_id;
  insert into public.stock_movements(product_id,movement_type,quantity,occurred_at,notes,created_by)
  values(p_product_id,'opening',p_quantity,coalesce(p_occurred_at,now()),p_notes,auth.uid())
  returning * into v_movement;
  return v_movement;
end;
$$;
-- Capture stock decrements made by the existing order-confirmation workflow as outward
-- movements. This keeps the existing order_action RPC compatible and preserves audit rows.
create or replace function public.stock_log_decrease()
returns trigger language plpgsql security definer set search_path=public
as $$
begin
  if coalesce(new.stock,0) < coalesce(old.stock,0) then
    insert into public.stock_movements(product_id,movement_type,quantity,occurred_at,created_by,notes)
    values(new.id,'outward',coalesce(old.stock,0)-coalesce(new.stock,0),now(),auth.uid(),'Stock reduced by order workflow');
  end if;
  return new;
end;
$$;
drop trigger if exists products_stock_decrease_ledger on public.products;
create trigger products_stock_decrease_ledger
after update of stock on public.products
for each row execute function public.stock_log_decrease();

revoke all on function public.stock_set_opening(uuid,numeric,timestamptz,text) from public;
revoke all on function public.stock_log_decrease() from public;
revoke all on function public.stock_set_opening(uuid,numeric,timestamptz,text) from authenticated, anon, public;
grant execute on function public.stock_set_opening(uuid,numeric,timestamptz,text) to service_role;


-- Prevent browser/API clients from directly overwriting stock balances.
-- Stock changes remain possible inside the SECURITY DEFINER stock RPCs and the existing
-- trusted order_action RPC (provided it is SECURITY DEFINER, as in the current setup).
create or replace function public.stock_guard_direct_balance_edit()
returns trigger language plpgsql
as $$
begin
  if new.stock is distinct from old.stock
     and current_user in ('authenticated','anon') then
    raise exception 'stock_balance_managed_by_ledger';
  end if;
  return new;
end;
$$;

drop trigger if exists products_stock_balance_guard on public.products;
create trigger products_stock_balance_guard
before update of stock on public.products
for each row execute function public.stock_guard_direct_balance_edit();

revoke all on function public.stock_guard_direct_balance_edit() from public;
