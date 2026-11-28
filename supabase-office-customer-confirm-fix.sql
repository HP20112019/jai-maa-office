-- Fix Office confirmation for customer-app orders.
-- Run after supabase-customer-commerce-migration.sql and
-- supabase-customer-commerce-safety.sql.
-- The order status update invokes the existing payment gate and stock trigger.

create or replace function public.office_confirm_customer_order(p_order_id uuid)
returns public.orders
language plpgsql
security definer
set search_path=public
as $$
declare
  me public.profiles;
  o public.orders;
  amt numeric;
begin
  select * into me
  from public.profiles
  where id=auth.uid() and active and role='office';

  if not found then
    raise exception 'not_allowed' using errcode='42501';
  end if;

  select * into o
  from public.orders
  where id=p_order_id
  for update;

  if not found then
    raise exception 'order_not_found';
  end if;

  if o.customer_user_id is null then
    raise exception 'not_customer_app_order';
  end if;

  if o.status not in ('sent','replied') then
    raise exception 'invalid_state';
  end if;

  if o.payment_method='cod' then
    if o.payment_status<>'cod_due' then
      raise exception 'invalid_cod_payment_state';
    end if;
  elsif o.payment_method='qr' then
    if o.payment_status<>'paid_verified' then
      raise exception 'qr_payment_requires_office_verification';
    end if;
  elsif o.payment_method='pay_later' then
    if o.payment_status<>'pay_later_approved' then
      raise exception 'pay_later_requires_office_approval';
    end if;
  else
    raise exception 'invalid_payment_method';
  end if;

  amt := case when o.status='replied'
              then coalesce(o.agreed_total,o.total)
              else o.total
         end;

  update public.orders
  set status='confirmed',
      final_total=amt,
      updated_at=now()
  where id=o.id
  returning * into o;

  insert into public.order_events(order_id,type,by_role,by_name,text,amount)
  values(o.id,'confirmed','office','Main office',
         'Office confirmed customer app order',amt);

  return o;
end;
$$;

revoke all on function public.office_confirm_customer_order(uuid) from public;
grant execute on function public.office_confirm_customer_order(uuid) to authenticated;
