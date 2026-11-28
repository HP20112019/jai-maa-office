-- Jai Maa Enterprises: customer ordering, payments, catalogue and driver dispatch
-- Run in Supabase SQL Editor AFTER supabase-customers-stock-migration.sql.
-- This migration adds customer-specific order fields and secure RPCs. It does not replace
-- the existing salesman submit_order/order_action functions.

alter table public.products
  add column if not exists catalogue_visible boolean not null default true;

alter table public.orders
  add column if not exists customer_user_id uuid,
  add column if not exists payment_method text,
  add column if not exists payment_status text not null default 'not_applicable',
  add column if not exists driver_id uuid,
  add column if not exists customer_payment_marked_at timestamptz,
  add column if not exists office_payment_confirmed_at timestamptz,
  add column if not exists pay_later_approved_at timestamptz;

do $$
begin
  if not exists (select 1 from pg_constraint where conname='orders_payment_method_check') then
    alter table public.orders add constraint orders_payment_method_check
      check (payment_method is null or payment_method in ('cod','qr','pay_later'));
  end if;
  if not exists (select 1 from pg_constraint where conname='orders_payment_status_check') then
    alter table public.orders add constraint orders_payment_status_check
      check (payment_status in ('not_applicable','cod_due','qr_pending','qr_customer_marked_paid','paid_verified','pay_later_pending_approval','pay_later_approved'));
  end if;
end $$;

create table if not exists public.customer_accounts (
  user_id uuid primary key references auth.users(id) on delete cascade,
  name text not null,
  phone text not null,
  address text not null default '',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.customer_accounts enable row level security;
drop policy if exists "customer_accounts_read_self" on public.customer_accounts;
create policy "customer_accounts_read_self" on public.customer_accounts
  for select to authenticated using (user_id=auth.uid());
drop policy if exists "customer_accounts_insert_self" on public.customer_accounts;
create policy "customer_accounts_insert_self" on public.customer_accounts
  for insert to authenticated with check (user_id=auth.uid());
drop policy if exists "customer_accounts_update_self" on public.customer_accounts;
create policy "customer_accounts_update_self" on public.customer_accounts
  for update to authenticated using (user_id=auth.uid()) with check (user_id=auth.uid());

create table if not exists public.drivers (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  phone text not null,
  active boolean not null default true,
  created_at timestamptz not null default now()
);
alter table public.drivers enable row level security;
drop policy if exists "drivers_office_manage" on public.drivers;
create policy "drivers_office_manage" on public.drivers
  for all to authenticated
  using (exists(select 1 from public.profiles p where p.id=auth.uid() and p.active and p.role='office'))
  with check (exists(select 1 from public.profiles p where p.id=auth.uid() and p.active and p.role='office'));
drop policy if exists "drivers_customer_assigned_read" on public.drivers;
create policy "drivers_customer_assigned_read" on public.drivers
  for select to authenticated
  using (exists(select 1 from public.orders o where o.driver_id=drivers.id and o.customer_user_id=auth.uid() and o.status='dispatched'));

create table if not exists public.payment_settings (
  id integer primary key default 1 check (id=1),
  account_holder text not null default '',
  bank_name text not null default '',
  account_number text not null default '',
  ifsc text not null default '',
  branch text not null default '',
  upi_id text not null default '',
  qr_image_url text not null default '',
  updated_at timestamptz not null default now()
);
insert into public.payment_settings(id) values(1) on conflict(id) do nothing;
alter table public.payment_settings enable row level security;
drop policy if exists "payment_settings_customer_read" on public.payment_settings;
create policy "payment_settings_customer_read" on public.payment_settings
  for select to authenticated using (true);
drop policy if exists "payment_settings_office_manage" on public.payment_settings;
create policy "payment_settings_office_manage" on public.payment_settings
  for all to authenticated
  using (exists(select 1 from public.profiles p where p.id=auth.uid() and p.active and p.role='office'))
  with check (exists(select 1 from public.profiles p where p.id=auth.uid() and p.active and p.role='office'));

-- Customer can read their own orders only; existing office/salesman policies remain in place.
drop policy if exists "customer_read_own_orders" on public.orders;
create policy "customer_read_own_orders" on public.orders
  for select to authenticated using (customer_user_id=auth.uid());

create or replace function public.place_customer_order(
  p_items jsonb,
  p_payment_method text,
  p_notes text default null,
  p_delivery_date date default null
)
returns public.orders
language plpgsql
security definer
set search_path=public
as $$
declare
  acct public.customer_accounts;
  office public.profiles;
  o public.orders;
  it jsonb;
  prod public.products;
  qty numeric;
  sub numeric:=0;
  clean jsonb:='[]'::jsonb;
  pay_status text;
  cnt int:=0;
begin
  select * into acct from public.customer_accounts where user_id=auth.uid();
  if not found then raise exception 'customer_profile_required' using errcode='42501'; end if;
  if p_payment_method not in ('cod','qr','pay_later') then raise exception 'invalid_payment_method'; end if;
  if jsonb_typeof(coalesce(p_items,'[]'::jsonb))<>'array' then raise exception 'bad_item'; end if;
  select * into office from public.profiles where role='office' and active order by created_at limit 1;
  if not found then raise exception 'office_profile_missing'; end if;

  for it in select value from jsonb_array_elements(coalesce(p_items,'[]'::jsonb)) loop
    qty:=(it->>'qty')::numeric;
    if qty is null or qty<=0 then raise exception 'bad_item'; end if;
    select * into prod from public.products
      where id=(it->>'product_id')::uuid and catalogue_visible=true
      for share;
    if not found then raise exception 'product_unavailable'; end if;
    if coalesce(prod.stock,0)<=0 then raise exception 'out_of_stock: %',prod.name; end if;
    if qty>prod.stock then raise exception 'insufficient_stock: %',prod.name; end if;
    sub:=sub+qty*prod.rate;
    clean:=clean||jsonb_build_array(jsonb_build_object('name',prod.name,'qty',qty,'unit',coalesce(prod.unit,''),'rate',prod.rate));
    cnt:=cnt+1;
  end loop;
  if cnt=0 then raise exception 'no_items'; end if;
  pay_status:=case p_payment_method
    when 'cod' then 'cod_due'
    when 'qr' then 'qr_pending'
    else 'pay_later_pending_approval'
  end;

  insert into public.orders(
    client_id,order_no,salesman_id,salesman_name,customer_name,customer_phone,customer_place,
    items,subtotal,discount,total,notes,status,delivery_date,customer_user_id,payment_method,payment_status
  ) values (
    gen_random_uuid(),
    'ORD-'||to_char(now() at time zone 'Asia/Kolkata','YYMMDD')||'-'||lpad(nextval('public.order_no_seq')::text,4,'0'),
    office.id,'Customer App',acct.name,acct.phone,nullif(trim(acct.address),''),
    clean,sub,0,sub,nullif(trim(coalesce(p_notes,'')),''),'sent',p_delivery_date,
    auth.uid(),p_payment_method,pay_status
  ) returning * into o;

  insert into public.order_events(order_id,type,by_role,by_name,text,amount)
  values(o.id,'sent','customer',acct.name,'Customer app order submitted · payment: '||p_payment_method,o.total);
  return o;
end;
$$;
revoke all on function public.place_customer_order(jsonb,text,text,date) from public;
grant execute on function public.place_customer_order(jsonb,text,text,date) to authenticated;

create or replace function public.customer_mark_qr_paid(p_order_id uuid)
returns public.orders
language plpgsql
security definer
set search_path=public
as $$
declare o public.orders;
begin
  update public.orders
    set payment_status='qr_customer_marked_paid',customer_payment_marked_at=now(),updated_at=now()
    where id=p_order_id and customer_user_id=auth.uid() and payment_method='qr'
      and payment_status='qr_pending' and status not in ('cancelled')
    returning * into o;
  if not found then raise exception 'order_not_available'; end if;
  insert into public.order_events(order_id,type,by_role,by_name,text,amount)
  values(o.id,'customer_payment_marked','customer',o.customer_name,'Customer marked QR payment complete; awaiting Office verification',o.total);
  return o;
end;
$$;
revoke all on function public.customer_mark_qr_paid(uuid) from public;
grant execute on function public.customer_mark_qr_paid(uuid) to authenticated;

create or replace function public.office_confirm_order_payment(p_order_id uuid,p_approve_pay_later boolean default false)
returns public.orders
language plpgsql
security definer
set search_path=public
as $$
declare me public.profiles; o public.orders;
begin
  select * into me from public.profiles where id=auth.uid() and active and role='office';
  if not found then raise exception 'not_allowed' using errcode='42501'; end if;
  select * into o from public.orders where id=p_order_id for update;
  if not found then raise exception 'order_not_found'; end if;
  if o.payment_method='qr' and o.payment_status='qr_customer_marked_paid' then
    update public.orders set payment_status='paid_verified',office_payment_confirmed_at=now(),updated_at=now()
      where id=o.id returning * into o;
  elsif o.payment_method='pay_later' and o.payment_status='pay_later_pending_approval' and p_approve_pay_later then
    update public.orders set payment_status='pay_later_approved',pay_later_approved_at=now(),updated_at=now()
      where id=o.id returning * into o;
  else
    raise exception 'payment_state_not_eligible';
  end if;
  insert into public.order_events(order_id,type,by_role,by_name,text,amount)
  values(o.id,'payment_verified','office','Main office','Office confirmed payment method: '||o.payment_method,o.total);
  return o;
end;
$$;
revoke all on function public.office_confirm_order_payment(uuid,boolean) from public;
grant execute on function public.office_confirm_order_payment(uuid,boolean) to authenticated;

create or replace function public.office_assign_driver(p_order_id uuid,p_driver_id uuid)
returns public.orders
language plpgsql
security definer
set search_path=public
as $$
declare me public.profiles; o public.orders; d public.drivers;
begin
  select * into me from public.profiles where id=auth.uid() and active and role='office';
  if not found then raise exception 'not_allowed' using errcode='42501'; end if;
  select * into d from public.drivers where id=p_driver_id and active;
  if not found then raise exception 'driver_not_available'; end if;
  select * into o from public.orders where id=p_order_id for update;
  if not found then raise exception 'order_not_found'; end if;
  if o.status<>'confirmed' then raise exception 'order_must_be_confirmed_first'; end if;
  update public.orders set driver_id=d.id,updated_at=now() where id=o.id returning * into o;
  insert into public.order_events(order_id,type,by_role,by_name,text)
  values(o.id,'driver_assigned','office','Main office','Driver assigned: '||d.name);
  return o;
end;
$$;
revoke all on function public.office_assign_driver(uuid,uuid) from public;
grant execute on function public.office_assign_driver(uuid,uuid) to authenticated;

-- Driver phone is visible to a customer only after Office has dispatched and assigned the order.
