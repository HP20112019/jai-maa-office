-- Order-linked stock transaction history and opening-stock access lock-down.
-- Apply after stock-ledger-migration.sql and supabase-order-stock-product-id-fix.sql.
-- Opening balances are loaded by a controlled initial import, never from the Office UI.

begin;

alter table public.stock_movements
  drop constraint if exists stock_movements_movement_type_check;
alter table public.stock_movements
  add constraint stock_movements_movement_type_check
  check (movement_type in ('opening','inward','outward','return'));

-- Do not allow ordinary Office accounts to call the one-time opening-stock RPC.
-- Only the trusted service-role importer can initialize opening balances.
create or replace function public.stock_set_opening(
  p_product_id uuid,
  p_quantity numeric,
  p_occurred_at timestamptz default now(),
  p_notes text default 'Opening stock import'
) returns public.stock_movements
language plpgsql security definer set search_path=public as $$
declare
  v_product public.products;
  v_movement public.stock_movements;
begin
  if coalesce(auth.role(),'') <> 'service_role' and session_user not in ('postgres','supabase_admin') then
    raise exception 'initial_stock_import_only';
  end if;
  if p_quantity is null or p_quantity < 0 then raise exception 'bad_quantity'; end if;
  select * into v_product from public.products where id=p_product_id for update;
  if not found then raise exception 'product_not_found'; end if;
  if coalesce(v_product.stock,0) <> 0 or exists(
    select 1 from public.stock_movements where product_id=p_product_id
  ) then raise exception 'opening_stock_already_set'; end if;
  if p_quantity=0 then return null; end if;
  update public.products set stock=p_quantity where id=p_product_id;
  insert into public.stock_movements(product_id,movement_type,quantity,occurred_at,notes,created_by)
  values(p_product_id,'opening',p_quantity,coalesce(p_occurred_at,now()),p_notes,null)
  returning * into v_movement;
  return v_movement;
end;
$$;
revoke all on function public.stock_set_opening(uuid,numeric,timestamptz,text) from public, anon, authenticated;
grant execute on function public.stock_set_opening(uuid,numeric,timestamptz,text) to service_role;

-- The existing products-stock trigger calls this function. Tag stock changes
-- performed inside order stock processing with their order ID, so every outward
-- deduction and cancellation return is traceable to the source order.
create or replace function public.stock_log_decrease()
returns trigger language plpgsql security definer set search_path=public
as $$
declare
  v_order_id uuid := nullif(current_setting('app.jme_order_id',true),'')::uuid;
begin
  if coalesce(new.stock,0) < coalesce(old.stock,0) then
    insert into public.stock_movements(product_id,movement_type,quantity,occurred_at,order_id,created_by,notes)
    values(new.id,'outward',coalesce(old.stock,0)-coalesce(new.stock,0),now(),v_order_id,auth.uid(),
      case when v_order_id is null then 'Stock reduced by trusted workflow' else 'Stock deducted for order' end);
  elsif coalesce(new.stock,0) > coalesce(old.stock,0) and v_order_id is not null then
    insert into public.stock_movements(product_id,movement_type,quantity,occurred_at,order_id,created_by,notes)
    values(new.id,'return',coalesce(new.stock,0)-coalesce(old.stock,0),now(),v_order_id,auth.uid(),
      'Stock returned after order cancellation');
  end if;
  return new;
end;
$$;
revoke all on function public.stock_log_decrease() from public;

-- Replace order stock handler while preserving its existing trigger.
create or replace function public.apply_order_stock_change()
returns trigger language plpgsql security definer set search_path=public
as $$
declare
  item jsonb;
  qty numeric;
  v_product_id uuid;
  old_deducted boolean := false;
  new_deducted boolean := false;
  matched integer;
begin
  if TG_OP='DELETE' then
    if OLD.status in ('confirmed','dispatched') then
      perform set_config('app.jme_order_id',OLD.id::text,true);
      for item in select value from jsonb_array_elements(coalesce(OLD.items,'[]'::jsonb)) loop
        qty:=coalesce((item->>'qty')::numeric,0);
        if qty<=0 then raise exception 'bad_item'; end if;
        v_product_id:=public.resolve_order_item_product_id(item);
        update public.products set stock=stock+qty where id=v_product_id;
      end loop;
      perform set_config('app.jme_order_id','',true);
    end if;
    return OLD;
  end if;

  if TG_OP='UPDATE' then old_deducted:=OLD.status in ('confirmed','dispatched'); end if;
  new_deducted:=NEW.status in ('confirmed','dispatched');
  if old_deducted=new_deducted then return NEW; end if;

  perform set_config('app.jme_order_id',NEW.id::text,true);
  for item in select value from jsonb_array_elements(coalesce(NEW.items,'[]'::jsonb)) loop
    qty:=coalesce((item->>'qty')::numeric,0);
    if qty<=0 then raise exception 'bad_item'; end if;
    v_product_id:=public.resolve_order_item_product_id(item);
    if new_deducted then
      update public.products set stock=stock-qty
      where id=v_product_id and stock>=qty;
      get diagnostics matched=row_count;
      if matched=0 then raise exception 'insufficient_stock: %',trim(item->>'name'); end if;
    else
      update public.products set stock=stock+qty where id=v_product_id;
    end if;
  end loop;
  perform set_config('app.jme_order_id','',true);
  return NEW;
end;
$$;
revoke all on function public.apply_order_stock_change() from public;

commit;
