-- Fix order stock deduction to identify products by UUID, not name alone.
-- Run after supabase-customers-stock-migration.sql and stock-ledger-migration.sql.
-- New salesman orders include product_id in each item. Legacy items are matched by
-- name + unit only when that combination identifies exactly one product.

create or replace function public.resolve_order_item_product_id(p_item jsonb)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_id uuid;
  v_name text := nullif(trim(p_item->>'name'), '');
  v_unit text := nullif(trim(p_item->>'unit'), '');
  v_count integer;
begin
  if nullif(p_item->>'product_id', '') is not null then
    v_id := (p_item->>'product_id')::uuid;
    if not exists (select 1 from public.products where id = v_id) then
      raise exception 'product_not_found: %', v_name;
    end if;
    return v_id;
  end if;

  if v_name is null then
    raise exception 'product_not_found';
  end if;

  if v_unit is not null then
    select id into v_id
    from public.products
    where lower(name) = lower(v_name)
      and coalesce(trim(unit), '') = v_unit
    order by id
    limit 1;
  else
    select count(*) into v_count
    from public.products
    where lower(name) = lower(v_name);
    if v_count > 1 then
      raise exception 'ambiguous_legacy_product: %; new orders must include product_id', v_name;
    end if;
    select id into v_id
    from public.products
    where lower(name) = lower(v_name)
    order by id
    limit 1;
  end if;

  if v_id is null then
    raise exception 'product_not_found: %', v_name;
  end if;
  return v_id;
end;
$$;

revoke all on function public.resolve_order_item_product_id(jsonb) from public;
grant execute on function public.resolve_order_item_product_id(jsonb) to authenticated;

-- Normalize order line items with product UUIDs before the stock trigger runs.
-- This also repairs older submit_order RPC payloads that contain name/unit but no ID.
create or replace function public.attach_order_item_product_ids()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
 declare
  item jsonb;
  v_items jsonb := '[]'::jsonb;
  v_id uuid;
  v_name text;
  v_unit text;
  v_count integer;
begin
  if jsonb_typeof(coalesce(NEW.items,'[]'::jsonb)) <> 'array' then
    raise exception 'bad_item';
  end if;

  for item in select value from jsonb_array_elements(coalesce(NEW.items,'[]'::jsonb)) loop
    v_id := null;
    if nullif(item->>'product_id','') is not null then
      v_id := (item->>'product_id')::uuid;
      if not exists(select 1 from public.products where id=v_id) then
        raise exception 'product_not_found: %', item->>'name';
      end if;
    else
      v_name := nullif(trim(item->>'name'),'');
      v_unit := coalesce(trim(item->>'unit'),'');
      if v_name is null then raise exception 'bad_item'; end if;
      select count(*) into v_count
      from public.products
      where lower(name)=lower(v_name)
        and coalesce(trim(unit),'')=v_unit;
      if v_count=0 then raise exception 'product_not_found: %',v_name; end if;
      if v_count>1 then raise exception 'ambiguous_product: % / %',v_name,v_unit; end if;
      select id into v_id
      from public.products
      where lower(name)=lower(v_name)
        and coalesce(trim(unit),'')=v_unit
      limit 1;
    end if;
    v_items := v_items || jsonb_build_array(item || jsonb_build_object('product_id',v_id));
  end loop;

  NEW.items := v_items;
  return NEW;
end;
$$;

drop trigger if exists orders_attach_product_ids on public.orders;
create trigger orders_attach_product_ids
before insert or update of items on public.orders
for each row execute function public.attach_order_item_product_ids();

revoke all on function public.attach_order_item_product_ids() from public;

create or replace function public.apply_order_stock_change()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  item jsonb;
  qty numeric;
  v_product_id uuid;
  old_deducted boolean := false;
  new_deducted boolean := false;
  matched integer;
begin
  if TG_OP = 'DELETE' then
    if OLD.status in ('confirmed','dispatched') then
      for item in select value from jsonb_array_elements(coalesce(OLD.items,'[]'::jsonb)) loop
        qty := coalesce((item->>'qty')::numeric,0);
        if qty <= 0 then raise exception 'bad_item'; end if;
        v_product_id := public.resolve_order_item_product_id(item);
        update public.products set stock = stock + qty where id = v_product_id;
      end loop;
    end if;
    return OLD;
  end if;

  if TG_OP = 'UPDATE' then
    old_deducted := OLD.status in ('confirmed','dispatched');
  end if;
  new_deducted := NEW.status in ('confirmed','dispatched');

  if old_deducted = new_deducted then
    return NEW;
  end if;

  for item in select value from jsonb_array_elements(coalesce(NEW.items,'[]'::jsonb)) loop
    qty := coalesce((item->>'qty')::numeric,0);
    if qty <= 0 then raise exception 'bad_item'; end if;
    v_product_id := public.resolve_order_item_product_id(item);

    if new_deducted then
      update public.products
      set stock = stock - qty
      where id = v_product_id and stock >= qty;
      get diagnostics matched = row_count;
      if matched = 0 then
        raise exception 'insufficient_stock: %', trim(item->>'name');
      end if;
    else
      update public.products set stock = stock + qty where id = v_product_id;
    end if;
  end loop;

  return NEW;
end;
$$;

revoke all on function public.apply_order_stock_change() from public;
