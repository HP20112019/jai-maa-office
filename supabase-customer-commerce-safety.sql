-- Customer app access controls and catalogue RPC. Run after supabase-customer-commerce-migration.sql.
alter table public.customer_accounts add column if not exists approved boolean not null default false;
-- Customers may create their own pending account, but cannot self-approve or change approval.
drop policy if exists customer_accounts_update_self on public.customer_accounts;
drop policy if exists customer_accounts_insert_self on public.customer_accounts;
create policy customer_accounts_insert_self on public.customer_accounts for insert to authenticated
with check (user_id=auth.uid() and approved=false);
drop policy if exists customer_accounts_office_manage on public.customer_accounts;
create policy customer_accounts_office_manage on public.customer_accounts for all to authenticated
using (exists(select 1 from public.profiles p where p.id=auth.uid() and p.active and p.role='office'))
with check (exists(select 1 from public.profiles p where p.id=auth.uid() and p.active and p.role='office'));

create or replace function public.customer_catalogue()
returns table(id uuid,name text,unit text,rate numeric,stock numeric)
language plpgsql security definer set search_path=public as $$
begin
 if not exists(select 1 from public.customer_accounts a where a.user_id=auth.uid() and a.approved) then
  raise exception 'customer_account_pending_office_approval' using errcode='42501';
 end if;
 return query select p.id,p.name,p.unit,p.rate,p.stock from public.products p where p.catalogue_visible=true order by p.name;
end $$;
revoke all on function public.customer_catalogue() from public;
grant execute on function public.customer_catalogue() to authenticated;

create or replace function public.enforce_customer_account_approval()
returns trigger language plpgsql security definer set search_path=public as $$
begin
 if NEW.customer_user_id is not null and not exists(select 1 from public.customer_accounts a where a.user_id=NEW.customer_user_id and a.approved) then
  raise exception 'customer_account_requires_office_approval' using errcode='42501';
 end if;
 return NEW;
end $$;
drop trigger if exists customer_order_account_approval on public.orders;
create trigger customer_order_account_approval before insert on public.orders for each row execute function public.enforce_customer_account_approval();

create or replace function public.enforce_customer_payment_before_confirmation()
returns trigger language plpgsql security definer set search_path=public as $$
begin
 if NEW.customer_user_id is not null and NEW.status='confirmed' and OLD.status is distinct from NEW.status then
  if NEW.payment_method='qr' and NEW.payment_status<>'paid_verified' then raise exception 'qr_payment_requires_office_verification';
  elsif NEW.payment_method='pay_later' and NEW.payment_status<>'pay_later_approved' then raise exception 'pay_later_requires_office_approval';
  elsif NEW.payment_method='cod' and NEW.payment_status<>'cod_due' then raise exception 'invalid_cod_payment_state'; end if;
 end if;
 return NEW;
end $$;
drop trigger if exists customer_payment_confirmation_gate on public.orders;
create trigger customer_payment_confirmation_gate before update of status on public.orders for each row execute function public.enforce_customer_payment_before_confirmation();

drop policy if exists customer_read_own_order_events on public.order_events;
create policy customer_read_own_order_events on public.order_events for select to authenticated
using (exists(select 1 from public.orders o where o.id=order_events.order_id and o.customer_user_id=auth.uid()));
